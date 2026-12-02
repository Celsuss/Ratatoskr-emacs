;;; k8s-tests.el --- Cluster-free package tests -*- lexical-binding: t; -*-
(require 'ert)
(require 'k8s)
(defconst k8s-test--fake
  (expand-file-name "fake-kubectl" (file-name-directory (or load-file-name buffer-file-name))))

(defun k8s-test--wait (predicate)
  "Wait at most three seconds for PREDICATE."
  (let ((deadline (+ (float-time) 3)))
    (while (and (not (funcall predicate)) (< (float-time) deadline))
      (accept-process-output nil 0.02))
    (should (funcall predicate))))

(defmacro k8s-test--view (&rest body)
  "Run BODY in an isolated fixture dashboard."
  (declare (indent 0))
  `(let ((k8s-executable k8s-test--fake)
         (process-environment (copy-sequence process-environment)))
     (setenv "K8S_TEST_MODE" "ok")
     (with-temp-buffer
       (k8s-mode)
       (setq k8s--context "fixture-context" k8s--ready t k8s--types '("pods"))
       ,@body)))

(ert-deftest k8s-test-query-scope ()
  (k8s-test--view
    (should (equal (k8s--query-args "pods")
                   '("--context=fixture-context" "get" "pods" "-o" "json" "--all-namespaces")))
    (setq k8s--namespace "workloads")
    (should (equal (k8s--query-args "pods")
                   '("--context=fixture-context" "--namespace=workloads" "get" "pods" "-o" "json")))))

(ert-deftest k8s-test-empty-is-success ()
  (k8s-test--view
    (setenv "K8S_TEST_MODE" "empty")
    (k8s-refresh)
    (k8s-test--wait (lambda () (null k8s--pending)))
    (should-not k8s--errors)
    (should (string-match-p "No resources found" (buffer-string)))))

(ert-deftest k8s-test-errors-preserve-data ()
  (k8s-test--view
    (k8s-refresh)
    (k8s-test--wait (lambda () (null k8s--pending)))
    (should (= 1 (length (alist-get "pods" k8s--data nil nil #'equal))))
    (dolist (mode '("denied" "malformed"))
      (setenv "K8S_TEST_MODE" mode)
      (k8s-refresh)
      (k8s-test--wait (lambda () (null k8s--pending)))
      (should k8s--errors)
      (should (string-match-p "demo" (buffer-string))))))

(ert-deftest k8s-test-switch-invalidates-old-results ()
  (k8s-test--view
    (setenv "K8S_TEST_MODE" "slow")
    (k8s-refresh)
    (let ((old (car k8s--processes)))
      (setenv "K8S_TEST_MODE" "empty")
      (setq k8s--context "other-context")
      (k8s--reset-view)
      (k8s-test--wait (lambda () (null k8s--pending)))
      (should-not (process-live-p old))
      (should-not (alist-get "pods" k8s--data nil nil #'equal))
      (should-not k8s--errors))))

(ert-deftest k8s-test-timeout-and-kill ()
  (k8s-test--view
    (setenv "K8S_TEST_MODE" "slow")
    (let ((k8s-request-timeout 0.05))
      (k8s-refresh)
      (k8s-test--wait (lambda () (null k8s--pending)))
      (should (string-match-p "timed out" (buffer-string))))
    (let (called process)
      (setq process (k8s--run '("logs") (lambda (&rest _) (setq called t)) t))
      (k8s--cancel)
      (accept-process-output nil 0.05)
      (should-not (process-live-p process))
      (should-not called))))

(ert-deftest k8s-test-render-target-and-scoped-operation ()
  (k8s-test--view
    (k8s-refresh)
    (k8s-test--wait (lambda () (null k8s--pending)))
    (goto-char (point-min))
    (should-error (k8s--target) :type 'user-error)
    (search-forward "demo")
    (should (equal (k8s--target-args (k8s--target))
                   '("--context=fixture-context" "--namespace=workloads" "pod/demo")))
    (let (called)
      (cl-letf (((symbol-function 'yes-or-no-p) (lambda (&rest _) nil))
                ((symbol-function 'k8s--output) (lambda (&rest _) (setq called t))))
        (k8s-delete)
        (should-not called))
      (cl-letf (((symbol-function 'yes-or-no-p) (lambda (&rest _) t))
                ((symbol-function 'k8s--output) (lambda (_ args &rest _) (setq called args))))
        (k8s-delete)
        (should (equal called '("delete" "--context=fixture-context" "--namespace=workloads"
                               "pod/demo" "--wait=false")))))))

(ert-deftest k8s-test-group-qualified-crd-target ()
  (k8s-test--view
    (should (equal (k8s--target-args '((apiVersion . "example.org/v1") (kind . "Widget")
                                      (metadata (name . "demo") (namespace . "workloads"))))
                   '("--context=fixture-context" "--namespace=workloads" "widget.example.org/demo")))))

(ert-deftest k8s-test-namespace-selection ()
  (k8s-test--view
    (cl-letf (((symbol-function 'completing-read)
               (lambda (_ choices &rest _) (should (equal choices '("default" "workloads"))) "workloads")))
      (k8s-set-namespace)
      (k8s-test--wait (lambda () (equal k8s--namespace "workloads")))
      (k8s-test--wait (lambda () (null k8s--pending)))
      (should (string-match-p "Namespace: workloads" (buffer-string))))))

(ert-deftest k8s-test-missing-binary ()
  (let ((k8s-executable "/does-not-exist/kubectl"))
    (should-error (k8s) :type 'user-error)))

(ert-deftest k8s-test-resource-validation ()
  (k8s-test--view
    (should-error (k8s-set-resource "--raw=/") :type 'user-error)
    (should-error (k8s-scale -1) :type 'user-error)
    (should-error (k8s-port-forward "8080; touch file") :type 'user-error)))


(ert-deftest k8s-test-fold-and-cursor-survive-status-change ()
  (k8s-test--view
    (k8s-refresh)
    (k8s-test--wait (lambda () (null k8s--pending)))
    (goto-char (point-min))
    (search-forward "demo")
    (let ((identity (magit-section-ident (magit-current-section))))
      (setf (alist-get 'status (car (alist-get "pods" k8s--data nil nil #'equal)))
            '((phase . "Failed")))
      (k8s--render)
      (should (equal identity (magit-section-ident (magit-current-section)))))
    (goto-char (point-min))
    (search-forward "Pods (")
    (magit-section-toggle (magit-current-section))
    (should (oref (magit-current-section) hidden))
    (k8s--render)
    (should (oref (magit-current-section) hidden))))

(ert-deftest k8s-test-evil-bindings ()
  (skip-unless (featurep 'evil))
  (with-temp-buffer
    (k8s-mode)
    (evil-local-mode 1)
    (evil-normal-state)
    (dolist (binding k8s--keys)
      (ert-info ((format "Binding %s" (car binding)))
        (should (eq (key-binding (kbd (car binding))) (cdr binding)))))))

(ert-deftest k8s-test-startup-captures-context ()
  (let ((k8s-executable k8s-test--fake)
        (k8s-resource-types '("pods"))
        (process-environment (copy-sequence process-environment))
        view)
    (setenv "K8S_TEST_MODE" "empty")
    (save-window-excursion
      (unwind-protect
          (progn
            (k8s t)
            (setq view (current-buffer))
            (k8s-test--wait (lambda () (and k8s--ready (null k8s--pending))))
            (should (equal k8s--context "fixture-context"))
            (should-not k8s--namespace)
            (should (string-match-p "No resources found" (buffer-string))))
        (when view (kill-buffer view))))))

(ert-deftest k8s-test-stream-owner-kill-stops-process ()
  (let ((k8s-executable k8s-test--fake)
        (process-environment (copy-sequence process-environment))
        (owner (generate-new-buffer " *k8s test owner*")) process stdout stderr)
    (setenv "K8S_TEST_MODE" "slow")
    (unwind-protect
        (progn
          (with-current-buffer owner
            (k8s-output-mode)
            (setq process (k8s--run '("logs") #'ignore t)
                  stdout (process-buffer process)
                  stderr (process-buffer (get-buffer-process " *k8s stderr*"))))
          (kill-buffer owner)
          (k8s-test--wait (lambda () (not (process-live-p process))))
          (should-not (buffer-live-p stdout))
          (should-not (buffer-live-p stderr)))
      (when (buffer-live-p owner) (kill-buffer owner)))))

(ert-deftest k8s-test-context-selection-is-buffer-local ()
  (k8s-test--view
    (cl-letf (((symbol-function 'completing-read) (lambda (&rest _) "other-context")))
      (k8s-set-context)
      (k8s-test--wait (lambda () (equal k8s--context "other-context")))
      (k8s-test--wait (lambda () (null k8s--pending)))
      (should-not k8s--errors))))

(ert-deftest k8s-test-exec-uses-distinct-term-buffers ()
  (k8s-test--view
    (k8s-refresh)
    (k8s-test--wait (lambda () (null k8s--pending)))
    (goto-char (point-min))
    (search-forward "demo")
    (setenv "K8S_TEST_MODE" "slow")
    (let (buffers)
      (unwind-protect
          (cl-letf (((symbol-function 'yes-or-no-p) (lambda (&rest _) t))
                    ((symbol-function 'pop-to-buffer) (lambda (buffer &rest _) (push buffer buffers))))
            (k8s-exec "/bin/sh")
            (k8s-exec "/bin/sh")
            (should (= 2 (length buffers)))
            (should-not (eq (car buffers) (cadr buffers)))
            (dolist (buffer buffers)
              (should (process-live-p (get-buffer-process buffer)))
              (should (member "--namespace=workloads" (process-command (get-buffer-process buffer))))))
        (dolist (buffer buffers)
          (when (buffer-live-p buffer) (kill-buffer buffer)))))))

(ert-deftest k8s-test-pods-grouped-by-namespace ()
  (k8s-test--view
    (let ((pod (lambda (name namespace)
                 `((apiVersion . "v1") (kind . "Pod")
                   (metadata (name . ,name) (namespace . ,namespace))
                   (status (phase . "Running"))))))
      ;; Interleaved API results must become contiguous namespace groups.
      (setq k8s--data
            (list (cons "pods" (list (funcall pod "worker" "zeta")
                                     (funcall pod "api" "alpha")
                                     (funcall pod "scheduler" "zeta")))))
      (k8s--render)
      (font-lock-ensure)
      (goto-char (point-min))
      (search-forward "Namespace: alpha (1)")
      (should (eq (get-text-property (1- (point)) 'font-lock-face)
                  'k8s-namespace-heading))
      (should-error (k8s--target) :type 'user-error)
      (search-forward "api")
      (should (equal (oref (oref (magit-current-section) parent) value) "alpha"))
      (should (member "--namespace=alpha" (k8s--target-args (k8s--target))))
      (search-forward "Namespace: zeta (2)")
      (let ((namespace-section (magit-current-section)))
        (should (= 2 (length (oref namespace-section children))))
        (should (equal (mapcar (lambda (row) (k8s--field (oref row value) 'metadata 'name))
                               (oref namespace-section children))
                       '("worker" "scheduler")))
        (magit-section-toggle namespace-section)
        (k8s--render)
        (should (oref (magit-current-section) hidden))
        (should (equal (oref (magit-current-section) value) "zeta"))))))

(ert-deftest k8s-test-pod-health-colors-and-reasons ()
  (k8s-test--view
    (dolist (case
             '(("completed" k8s-pod-finished "Completed"
                ((phase . "Succeeded")
                 (containerStatuses ((ready . nil) (state (terminated (exitCode . 0)))))))
               ("failed" k8s-pod-error "Evicted" ((phase . "Failed") (reason . "Evicted")))
               ("crash" k8s-pod-error "CrashLoopBackOff"
                ((phase . "Running")
                 (containerStatuses ((ready . nil) (state (waiting (reason . "CrashLoopBackOff")))))))
               ("image" k8s-pod-error "ImagePullBackOff"
                ((phase . "Pending")
                 (containerStatuses ((state (waiting (reason . "ImagePullBackOff")))))))
               ("init" k8s-pod-error "Init:CrashLoopBackOff"
                ((phase . "Pending")
                 (initContainerStatuses ((state (waiting (reason . "CrashLoopBackOff")))))))
               ("oom" k8s-pod-error "OOMKilled"
                ((phase . "Running")
                 (containerStatuses ((state (terminated (exitCode . 137) (reason . "OOMKilled")))))))
               ("exit" k8s-pod-error "Exit 2"
                ((phase . "Running") (containerStatuses ((state (terminated (exitCode . 2)))))))
               ("pending" k8s-pod-warning "Pending" ((phase . "Pending")))
               ("unready" k8s-pod-warning "Not ready"
                ((phase . "Running") (conditions ((type . "Ready") (status . "False")))
                 (containerStatuses ((ready . nil)))))
               ("recovered" k8s-pod-ready "Running"
                ((phase . "Running") (conditions ((type . "Ready") (status . "True")))
                 (containerStatuses ((ready . t) (restartCount . 7)
                                     (lastState (terminated (exitCode . 137) (reason . "OOMKilled")))
                                     (state (running (startedAt . "fixture")))))))))
      (pcase-let* ((`(,name ,face ,label ,status) case)
                  (pod `((apiVersion . "v1") (kind . "Pod")
                         (metadata (name . ,name) (namespace . "workloads"))
                         (spec (containers ((name . "app")))))))
        (setf (alist-get 'status pod) status)
        (setq k8s--data (list (cons "pods" (list pod))))
        (k8s--render)
        (font-lock-ensure)
        (goto-char (point-min))
        (search-forward (concat "    " name))
        (ert-info ((format "Pod %s" name))
          (should-not (get-text-property (1- (point)) 'font-lock-face))
          (should-not (get-text-property (1- (point)) 'face))
          (search-forward label)
          (should (eq (get-text-property (1- (point)) 'font-lock-face) face))
          (unless (eq face 'k8s-pod-finished)
            (search-forward "ready")
            (should (eq (get-text-property (1- (point)) 'font-lock-face) face))
            (search-forward "restarts")
            (should-not (get-text-property (1- (point)) 'font-lock-face))
            (should-not (get-text-property (1- (point)) 'face)))
          (should (string-match-p (regexp-quote label) (k8s--status pod)))
          (when (equal name "completed")
            (should (equal (k8s--status pod) "Completed"))))))))

(ert-deftest k8s-test-terminating-pod-is-muted ()
  (let ((pod '((kind . "Pod") (metadata (deletionTimestamp . "fixture"))
               (status (phase . "Running")))))
    (should (equal (k8s--pod-health pod) '(k8s-pod-finished . "Terminating")))
    (should (equal (k8s--status pod) "Terminating"))))

(provide 'k8s-tests)
;;; k8s-tests.el ends here
