;;; k8s.el --- Inspect Kubernetes with Magit sections -*- lexical-binding: t; -*-

;; Version: 0.1.0
;; Package-Requires: ((emacs "29.1") (magit-section "4.0") (transient "0.7"))
;; Keywords: tools, processes
;; SPDX-License-Identifier: MIT
;; Copyright (c) 2026 Jens Lordén

;;; Commentary:
;; Run M-x k8s.  kubectl owns authentication; this package never reads tokens.
;; Queries are asynchronous and contexts/namespaces belong to each dashboard,
;; not to kubeconfig.  Evil is optional.  See README.md for keys and operations.

;;; Code:
(require 'cl-lib)
(require 'json)
(require 'subr-x)
(require 'magit-section)
(require 'transient)

(declare-function evil-define-key* "evil-core")
(declare-function evil-set-initial-state "evil-core")
(declare-function term-char-mode "term")
(declare-function term-mode "term")
(declare-function term-exec "term")

(defgroup k8s nil "Inspect Kubernetes clusters." :group 'tools :prefix "k8s-")
(defface k8s-namespace-heading
  '((t :inherit font-lock-type-face :weight bold))
  "Colored subheading for a namespace's pods."
  :group 'k8s)
(defface k8s-pod-error
  '((((class color) (background light)) :foreground "#a02020")
    (((class color)) :foreground "#fb4934")
    (t :weight bold))
  "Failed pod or container." :group 'k8s)
(defface k8s-pod-warning
  '((((class color) (background light)) :foreground "#8a5a00")
    (((class color)) :foreground "#fabd2f")
    (t :slant italic))
  "Pod starting, unavailable or not ready." :group 'k8s)
(defface k8s-pod-ready
  '((((class color) (background light)) :foreground "#427b00")
    (((class color)) :foreground "#b8bb26"))
  "Pod with a true Ready condition." :group 'k8s)
(defface k8s-pod-finished '((t :inherit shadow))
  "Successfully completed or normally terminating pod." :group 'k8s)
(defcustom k8s-executable "kubectl"
  "kubectl executable.  Authentication uses its normal configuration."
  :type 'string :group 'k8s)
(defcustom k8s-request-timeout 30
  "Seconds allowed for a finite query, including authentication."
  :type 'natnum :group 'k8s)
(defcustom k8s-resource-types
  '("pods" "deployments" "statefulsets" "daemonsets" "services" "ingresses"
    "configmaps" "jobs" "cronjobs" "events" "nodes")
  "Resource groups displayed by a new dashboard.
Secrets are deliberately absent; use `k8s-set-resource' to request them."
  :type '(repeat string) :group 'k8s)

(defvar-local k8s--context nil)
(defvar-local k8s--namespace nil "Nil means all namespaces.")
(defvar-local k8s--types nil)
(defvar-local k8s--data nil "Alist from resource type to last successful items.")
(defvar-local k8s--errors nil)
(defvar-local k8s--pending nil)
(defvar-local k8s--generation 0)
(defvar-local k8s--processes nil)
(defvar-local k8s--ready nil)
(defvar-local k8s--notice nil)

(defclass k8s-resource (magit-section) ())
(cl-defmethod magit-section-ident-value ((section k8s-resource))
  "Keep cursor identity stable when an object's status changes."
  (let ((item (oref section value)))
    (list (alist-get 'apiVersion item) (alist-get 'kind item)
          (k8s--field item 'metadata 'namespace)
          (k8s--field item 'metadata 'name))))

(defun k8s--field (object &rest keys)
  "Read nested KEYS from JSON alist OBJECT."
  (dolist (key keys object) (setq object (alist-get key object))))

(defun k8s--cancel ()
  "Invalidate callbacks and stop processes owned by this buffer."
  (cl-incf k8s--generation)
  (dolist (process k8s--processes)
    (when (process-live-p process) (delete-process process)))
  (setq k8s--processes nil))

(defun k8s--run (args callback &optional streaming)
  "Run kubectl ARGS, call CALLBACK with (SUCCESS OUTPUT).
No shell is involved.  CALLBACK executes in the owning buffer only if its
query generation is still current.  STREAMING disables the finite timeout.
The owner killing its buffer stops the child, including port forwards."
  (unless (executable-find k8s-executable)
    (user-error "Cannot find %s; install kubectl or set k8s-executable" k8s-executable))
  (let* ((owner (current-buffer))
         (generation k8s--generation)
         (output (generate-new-buffer " *k8s stdout*"))
         (stderr (generate-new-buffer " *k8s stderr*"))
         timer process expired)
    (condition-case err
        (progn
          (setq process
                (make-process
                 :name "k8s-kubectl" :buffer output :stderr stderr
                 :command (cons k8s-executable args) :connection-type 'pipe
                 :coding 'utf-8-unix :noquery t
                 :filter (when streaming
                           (lambda (_proc text)
                             (when (buffer-live-p owner)
                               (with-current-buffer owner
                                 (let ((inhibit-read-only t))
                                   (save-excursion (goto-char (point-max)) (insert text)))))))
                 :sentinel
                 (lambda (proc _event)
                   (when (memq (process-status proc) '(exit signal))
                     (when timer (cancel-timer timer))
                     (let* ((success (and (not expired) (eq (process-status proc) 'exit)
                                         (zerop (process-exit-status proc))))
                           (text (concat
                                  (with-current-buffer output (buffer-string))
                                  (unless success (with-current-buffer stderr (buffer-string))))))
                       (unwind-protect
                           (when (buffer-live-p owner)
                             (with-current-buffer owner
                               (setq k8s--processes (delq proc k8s--processes))
                               (when (= generation k8s--generation)
                                 (condition-case failure
                                     (funcall callback success
                                              (if expired "kubectl timed out" text))
                                   (error (message "k8s callback: %s"
                                                   (error-message-string failure)))))))
                         (kill-buffer output)
                         (kill-buffer stderr)))))))
          (push process k8s--processes)
          (unless streaming
            (setq timer (run-at-time
                         k8s-request-timeout nil
                         (lambda ()
                           (when (process-live-p process)
                             (setq expired t)
                             (delete-process process))))))
          process)
      (error
       (kill-buffer output) (kill-buffer stderr)
       (signal (car err) (cdr err))))))

(defun k8s--scope (&optional namespace)
  "Return flags pinning the current context and NAMESPACE."
  (unless k8s--context (user-error "Select a Kubernetes context first"))
  (append (list (concat "--context=" k8s--context))
          (when namespace (list (concat "--namespace=" namespace)))))

(defun k8s--query-args (type)
  "Build a scoped list query for TYPE."
  (append (k8s--scope k8s--namespace)
          (list "get" type "-o" "json")
          (unless k8s--namespace '("--all-namespaces"))))

(defun k8s--container-failure (container)
  "Return CONTAINER's current failure reason, ignoring historical restarts."
  (let* ((waiting (k8s--field container 'state 'waiting 'reason))
         (terminated (k8s--field container 'state 'terminated))
         (exit-code (alist-get 'exitCode terminated))
         (reason (alist-get 'reason terminated)))
    (cond
     ((member waiting '("CrashLoopBackOff" "ImagePullBackOff" "ErrImagePull"
                        "CreateContainerConfigError" "CreateContainerError"
                        "RunContainerError" "InvalidImageName")) waiting)
     ((or (and (numberp exit-code) (/= exit-code 0))
          (member reason '("OOMKilled" "Error" "ContainerCannotRun" "StartError")))
      (or reason (format "Exit %s" exit-code))))))

(defun k8s--pod-health (item)
  "Return (FACE . LABEL) for pod ITEM using phase, current states and readiness.
Successful completion wins over readiness.  A past failed attempt does not
make a recovered pod unhealthy; only current container states are examined."
  (let* ((status (alist-get 'status item))
         (phase (alist-get 'phase status))
         (containers (alist-get 'containerStatuses status))
         (init-failure (cl-some #'k8s--container-failure
                                (alist-get 'initContainerStatuses status)))
         (failure (cl-some #'k8s--container-failure containers))
         (ready (cl-find "Ready" (alist-get 'conditions status)
                         :key (lambda (c) (alist-get 'type c)) :test #'equal)))
    (cond
     ((equal phase "Succeeded") '(k8s-pod-finished . "Completed"))
     ((equal phase "Failed") (cons 'k8s-pod-error (or (alist-get 'reason status) "Failed")))
     ((k8s--field item 'metadata 'deletionTimestamp) '(k8s-pod-finished . "Terminating"))
     (init-failure (cons 'k8s-pod-error (concat "Init:" init-failure)))
     (failure (cons 'k8s-pod-error failure))
     ((and (equal phase "Running") (equal (alist-get 'status ready) "True"))
      '(k8s-pod-ready . "Running"))
     (t (cons 'k8s-pod-warning
              (if (equal phase "Running") "Not ready" (or phase "Unknown")))))))

(defun k8s--status (item)
  "Return a short status summary for ITEM."
  (let* ((status (alist-get 'status item))
         (containers (alist-get 'containerStatuses status))
         (desired (k8s--field item 'spec 'replicas)))
    (cond
     ((equal (alist-get 'kind item) "Pod")
      (let* ((health (k8s--pod-health item))
             (count (max (length containers) (length (k8s--field item 'spec 'containers))))
             (face (car health))
             (label (cdr health))
             (summary (if (eq face 'k8s-pod-finished) label
                        (format "%s  %d/%d ready" label
                                (cl-count-if (lambda (c) (eq (alist-get 'ready c) t)) containers)
                                count))))
        (concat (propertize summary 'face face 'font-lock-face face)
                (unless (eq face 'k8s-pod-finished)
                  (format "  %d restarts"
                          (apply #'+ (mapcar (lambda (c) (or (alist-get 'restartCount c) 0))
                                            containers)))))))
     (containers
      (format "%s  %d/%d ready  %d restarts"
              (or (alist-get 'phase status) "Unknown")
              (cl-count-if (lambda (c) (eq (alist-get 'ready c) t)) containers)
              (length containers)
              (apply #'+ (mapcar (lambda (c) (or (alist-get 'restartCount c) 0)) containers))))
     ((alist-get 'phase status))
     (desired (format "%s/%s ready" (or (alist-get 'readyReplicas status) 0) desired))
     ((alist-get 'desiredNumberScheduled status)
      (format "%s/%s ready" (or (alist-get 'numberReady status) 0)
              (alist-get 'desiredNumberScheduled status)))
     ((alist-get 'conditions status)
      (mapconcat (lambda (c) (format "%s=%s" (alist-get 'type c) (alist-get 'status c)))
                 (alist-get 'conditions status) " "))
     ((k8s--field item 'spec 'clusterIP))
     ((alist-get 'reason item))
     (t ""))))

(defun k8s--insert-resource (item &optional grouped)
  "Insert a resource row for ITEM, indented below its namespace if GROUPED."
  (magit-insert-section (k8s-resource item)
    (insert (if grouped
                (format "    %-42s %s\n"
                        (k8s--field item 'metadata 'name) (k8s--status item))
              (format "  %-24s %-42s %s\n"
                      (or (k8s--field item 'metadata 'namespace) "<cluster>")
                      (k8s--field item 'metadata 'name) (k8s--status item))))))

(defun k8s--insert-pods (items)
  "Insert ITEMS beneath sorted, independently foldable namespace headings."
  (let (groups)
    (dolist (item items)
      (push item (alist-get (or (k8s--field item 'metadata 'namespace) "<unknown>")
                           groups nil nil #'equal)))
    (dolist (group (sort groups (lambda (a b) (string-lessp (car a) (car b)))))
      (let ((namespace (car group))
            (pods (nreverse (cdr group))))
        (magit-insert-section (k8s-namespace namespace)
          (magit-insert-heading
            (propertize (format "  Namespace: %s (%d)" namespace (length pods))
                        'face 'k8s-namespace-heading
                        'font-lock-face 'k8s-namespace-heading))
          (dolist (pod pods) (k8s--insert-resource pod t)))))))

(defun k8s--render ()
  "Render cached results without changing their resource identities."
  (let ((inhibit-read-only t)
        (position (point))
        (section (magit-current-section)))
    (remove-overlays)
    (erase-buffer)
    (magit-insert-section (k8s-root)
      (magit-insert-heading (format "Kubernetes: %s" (or k8s--context "loading context…")))
      (insert (format "Namespace: %s\n" (or k8s--namespace "all namespaces")))
      (insert "? actions   c context   n namespace   A all namespaces   g r refresh\n\n")
      (when k8s--notice (insert (propertize (concat k8s--notice "\n\n") 'face 'error)))
      (when k8s--ready
        (dolist (type k8s--types)
          (let ((items (alist-get type k8s--data nil nil #'equal))
                (error-text (alist-get type k8s--errors nil nil #'equal)))
            (magit-insert-section (k8s-group type)
              (magit-insert-heading
                (format "%s (%d)%s" (capitalize type) (length items)
                        (if (member type k8s--pending) "  loading…" "")))
              (when error-text
                (insert (propertize (concat "  " error-text "\n") 'face 'error)))
              (if items
                  (if (cl-every (lambda (item) (equal (alist-get 'kind item) "Pod")) items)
                      (k8s--insert-pods items)
                    (dolist (item items) (k8s--insert-resource item)))
                (insert (if (member type k8s--pending) "  Waiting for kubectl…\n"
                          "  No resources found.\n")))
              (insert "\n"))))))
    (goto-char (min position (point-max)))
    (when section
      (when-let* ((found (magit-get-section (magit-section-ident section))))
        (goto-char (oref found start))))))

;;;###autoload
(defun k8s-refresh ()
  "Refresh each resource group asynchronously, retaining successful results."
  (interactive)
  (unless k8s--ready (user-error "Context is still loading; reopen with M-x k8s"))
  (k8s--cancel)
  (setq k8s--pending (copy-sequence k8s--types) k8s--errors nil k8s--notice nil)
  (k8s--render)
  (dolist (type k8s--types)
    (condition-case err
        (k8s--run
         (k8s--query-args type)
         (lambda (ok text)
           (setq k8s--pending (delete type k8s--pending))
           (condition-case err
               (if ok
                   (let* ((json (json-parse-string text :object-type 'alist :array-type 'list
                                                  :false-object nil :null-object nil))
                          (items (assq 'items json)))
                     (unless items (error "kubectl returned no items field"))
                     (setf (alist-get type k8s--data nil nil #'equal) (cdr items)))
                 (error "%s" (string-trim text)))
             (error (setf (alist-get type k8s--errors nil nil #'equal)
                          (error-message-string err))))
           (k8s--render)))
      (error
       (setq k8s--pending (delete type k8s--pending))
       (setf (alist-get type k8s--errors nil nil #'equal) (error-message-string err))
       (k8s--render)))))

(defun k8s--reset-view ()
  "Discard resources from the previous scope and refresh."
  (setq k8s--data nil k8s--errors nil)
  (k8s-refresh))

(defun k8s--select (args prompt callback)
  "Read kubectl choices from ARGS using PROMPT, then invoke CALLBACK."
  (k8s--run args
            (lambda (ok text)
              (if (not ok) (user-error "%s" (string-trim text))
                (let ((choices (split-string text "\n" t "[ \t]+")))
                  (unless choices (user-error "No choices returned by kubectl"))
                  (funcall callback (completing-read prompt choices nil t)))))))

;;;###autoload
(defun k8s-set-context ()
  "Select a context for this dashboard without modifying kubeconfig."
  (interactive)
  (k8s--select '("config" "get-contexts" "-o" "name") "Context: "
               (lambda (context)
                 (setq k8s--context context k8s--ready t)
                 (k8s--reset-view))))

;;;###autoload
(defun k8s-set-namespace ()
  "Select a namespace for this dashboard."
  (interactive)
  (k8s--select (append (k8s--scope) '("get" "namespaces" "-o" "custom-columns=:metadata.name" "--no-headers"))
               "Namespace: "
               (lambda (namespace)
                 (setq k8s--namespace namespace)
                 (k8s--reset-view))))

(defun k8s-all-namespaces ()
  "Show all namespaces in this dashboard."
  (interactive)
  (setq k8s--namespace nil)
  (k8s--reset-view))

(defun k8s-set-resource (resource)
  "Inspect RESOURCE, including custom resource types supported by kubectl."
  (interactive (list (completing-read "Resource type (CRDs accepted): "
                                     k8s-resource-types nil nil)))
  (unless (string-match-p "\\`[a-zA-Z0-9][a-zA-Z0-9./-]*\\'" resource)
    (user-error "Enter a Kubernetes resource type"))
  (setq k8s--types (list resource))
  (k8s--reset-view))

(defun k8s-overview ()
  "Return to the configured overview resource groups."
  (interactive)
  (setq k8s--types (copy-sequence k8s-resource-types))
  (k8s--reset-view))

(defun k8s--target ()
  "Return the Kubernetes object under point, refusing section headers."
  (let ((section (magit-current-section)))
    (unless (and section (eq (oref section type) 'k8s-resource))
      (user-error "Move to a resource row first"))
    (oref section value)))

(defun k8s--target-args (item)
  "Return explicit context, namespace and resource arguments for ITEM."
  (append (k8s--scope (k8s--field item 'metadata 'namespace))
          (list (concat (downcase (alist-get 'kind item))
                        (let ((version (alist-get 'apiVersion item)))
                          (when (and version (string-match "\\`\\([^/]+\\)/" version))
                            (concat "." (match-string 1 version))))
                        "/" (k8s--field item 'metadata 'name)))))

(defun k8s--output (title args &optional streaming refresh)
  "Show a separate buffer running ARGS, titled TITLE.
STREAMING keeps running until interrupted.  REFRESH updates the originating
view after success; mutation commands are never automatically retried."
  (let ((source (current-buffer))
        (context k8s--context)
        (buffer (generate-new-buffer (format "*k8s %s*" title))))
    (with-current-buffer buffer
      (k8s-output-mode)
      (setq k8s--context context)
      (let ((inhibit-read-only t))
        (insert (format "%s\nContext: %s\n$ %s\n\n" title context
                        (mapconcat #'shell-quote-argument (cons k8s-executable args) " "))))
      (condition-case err
          (k8s--run args
                    (lambda (ok text)
                      (let ((inhibit-read-only t))
                        (save-excursion
                          (goto-char (point-max))
                          (insert text (if ok "\n[finished]\n" "\n[failed]\n"))))
                      (when (and ok refresh (buffer-live-p source))
                        (with-current-buffer source (k8s-refresh))))
                    streaming)
        (error (let ((inhibit-read-only t))
                 (insert (error-message-string err))))))
    (display-buffer buffer)))

(defun k8s-describe ()
  "Describe the resource at point."
  (interactive)
  (k8s--output "describe" (cons "describe" (k8s--target-args (k8s--target)))))

(defun k8s-yaml ()
  "Show the resource at point as YAML."
  (interactive)
  (k8s--output "yaml" (append '("get") (k8s--target-args (k8s--target)) '("-o" "yaml"))))

(defun k8s--pod ()
  "Return a pod at point or signal a user error."
  (let ((item (k8s--target)))
    (unless (equal (alist-get 'kind item) "Pod") (user-error "Select a pod first"))
    item))

(defun k8s--container (pod)
  "Select a container from POD, including init containers."
  (let ((names (mapcar (lambda (item) (alist-get 'name item))
                       (append (k8s--field pod 'spec 'containers)
                               (k8s--field pod 'spec 'initContainers)))))
    (if (= (length names) 1) (car names)
      (completing-read "Container: " names nil t))))

;;;###autoload
(defun k8s-logs (&optional follow)
  "Show pod logs; with prefix FOLLOW, stream until `k8s-stop'."
  (interactive "P")
  (let ((pod (k8s--pod)))
    (k8s--output "logs" (append '("logs") (k8s--target-args pod)
                               (list "-c" (k8s--container pod) "--tail=500")
                               (when follow '("--follow"))) follow)))

(defun k8s-follow-logs ()
  "Follow logs for the pod at point."
  (interactive)
  (k8s-logs t))

;;;###autoload
(defun k8s-port-forward (ports)
  "Forward PORTS on localhost to the selected pod or service."
  (interactive (list (read-string "Ports (LOCAL:REMOTE or REMOTE): ")))
  (unless (string-match-p "\\`[0-9]+\\(?::[0-9]+\\)?\\'" ports)
    (user-error "Enter one numeric port or LOCAL:REMOTE pair"))
  (let ((item (k8s--target)))
    (unless (member (alist-get 'kind item) '("Pod" "Service"))
      (user-error "Select a pod or service"))
    (k8s--output "port-forward" (append '("port-forward") (k8s--target-args item)
                                       (list "--address=127.0.0.1" ports)) t)))

(defun k8s-exec (command)
  "Execute COMMAND interactively in the selected pod using term."
  (interactive (list (read-string "Container command: " "/bin/sh")))
  (require 'term)
  (let* ((pod (k8s--pod))
         (args (append '("exec" "-it") (k8s--target-args pod)
                       (list "-c" (k8s--container pod) "--")
                       (split-string-and-unquote command))))
    (unless (yes-or-no-p (format "Execute in %s on %s? "
                                (k8s--field pod 'metadata 'name) k8s--context))
      (user-error "Cancelled"))
    (unless (executable-find k8s-executable) (user-error "kubectl is missing"))
    (let ((buffer (generate-new-buffer "*k8s exec*")))
      (with-current-buffer buffer
        (term-mode)
        (term-exec buffer "k8s exec" k8s-executable nil args)
        (term-char-mode)
        (setq-local kill-buffer-query-functions nil)
        (add-hook 'kill-buffer-hook
                  (lambda () (when-let* ((proc (get-buffer-process (current-buffer))))
                               (delete-process proc))) nil t))
      (pop-to-buffer buffer))))

(defun k8s--mutate (verb args)
  "Confirm and run mutation VERB with ARGS in the selected context."
  (when (yes-or-no-p (format "%s on context %s, namespace %s?\n%s "
                            verb k8s--context (or k8s--namespace "all / resource namespace")
                            (mapconcat #'identity args " ")))
    (k8s--output verb args nil t)))

(defun k8s-delete ()
  "Confirm deletion of the resource at point."
  (interactive)
  (k8s--mutate "Delete" (append '("delete") (k8s--target-args (k8s--target))
                                '("--wait=false"))))

(defun k8s--workload (kinds)
  "Return target if its kind belongs to KINDS."
  (let ((item (k8s--target)))
    (unless (member (alist-get 'kind item) kinds)
      (user-error "Select one of: %s" (string-join kinds ", ")))
    item))

(defun k8s-scale (replicas)
  "Scale the selected workload to REPLICAS after confirmation."
  (interactive (list (read-number "Replicas: " 1)))
  (unless (and (integerp replicas) (>= replicas 0)) (user-error "Replicas must be a nonnegative integer"))
  (k8s--mutate "Scale" (append '("scale")
                               (k8s--target-args (k8s--workload '("Deployment" "StatefulSet" "ReplicaSet" "ReplicationController")))
                               (list (format "--replicas=%d" replicas)))))

(defun k8s-restart ()
  "Confirm a rollout restart of the selected workload."
  (interactive)
  (k8s--mutate "Restart" (append '("rollout" "restart")
                                 (k8s--target-args (k8s--workload '("Deployment" "StatefulSet" "DaemonSet"))))))

(defun k8s-apply-file (file)
  "Confirm applying manifest FILE to this context.
In all-namespace view, manifests supply their own namespaces."
  (interactive "fApply manifest: ")
  (when (file-remote-p file) (user-error "Use a local manifest"))
  (k8s--mutate "Apply" (append (k8s--scope k8s--namespace)
                               (list "apply" "-f" (expand-file-name file)))))

(defun k8s-stop ()
  "Stop processes owned by the current k8s buffer."
  (interactive)
  (k8s--cancel)
  (let ((inhibit-read-only t))
    (goto-char (point-max)) (insert "\n[stopped]\n")))

(transient-define-prefix k8s-dispatch ()
  "Kubernetes actions."
  [["Inspect" ("RET" "Describe" k8s-describe) ("y" "YAML" k8s-yaml)
    ("l" "Logs" k8s-logs) ("L" "Follow logs" k8s-follow-logs)]
   ["Scope" ("c" "Context" k8s-set-context) ("n" "Namespace" k8s-set-namespace)
    ("A" "All namespaces" k8s-all-namespaces) ("r" "Resource type / CRD" k8s-set-resource)
    ("o" "Overview" k8s-overview) ("g" "Refresh" k8s-refresh)]
   ["Operate (confirm)" ("D" "Delete" k8s-delete) ("s" "Scale" k8s-scale)
    ("R" "Restart" k8s-restart) ("a" "Apply file" k8s-apply-file)
    ("x" "Exec" k8s-exec)]
   ["Connect" ("p" "Port forward (localhost)" k8s-port-forward)]])

(defconst k8s--keys
  '(("?" . k8s-dispatch) ("g r" . k8s-refresh) ("c" . k8s-set-context)
    ("n" . k8s-set-namespace) ("A" . k8s-all-namespaces) ("r" . k8s-set-resource)
    ("o" . k8s-overview) ("RET" . k8s-describe) ("y" . k8s-yaml)
    ("l" . k8s-logs) ("L" . k8s-follow-logs) ("p" . k8s-port-forward)
    ("x" . k8s-exec) ("D" . k8s-delete) ("=" . k8s-scale)
    ("R" . k8s-restart) ("a" . k8s-apply-file) ("q" . quit-window)
    ("TAB" . magit-section-toggle) ("[[" . magit-section-backward)
    ("]]" . magit-section-forward))
  "Bindings shared by ordinary and Evil normal-state maps.")

(defvar k8s-mode-map
  (let ((map (make-sparse-keymap)))
    (set-keymap-parent map magit-section-mode-map)
    (dolist (binding k8s--keys) (define-key map (kbd (car binding)) (cdr binding)))
    map))
(defvar k8s-output-mode-map
  (let ((map (make-sparse-keymap)))
    (define-key map (kbd "K") #'k8s-stop)
    map))

(define-derived-mode k8s-mode magit-section-mode "Kubernetes"
  "Inspect Kubernetes resources with foldable sections."
  (add-hook 'kill-buffer-hook #'k8s--cancel nil t))
(define-derived-mode k8s-output-mode special-mode "K8s output"
  "kubectl output; K interrupts and killing the buffer stops its child."
  (add-hook 'kill-buffer-hook #'k8s--cancel nil t))

(with-eval-after-load 'evil
  (evil-set-initial-state 'k8s-mode 'normal)
  (evil-set-initial-state 'k8s-output-mode 'normal)
  (dolist (binding k8s--keys)
    (evil-define-key* 'normal k8s-mode-map (kbd (car binding)) (cdr binding)))
  (evil-define-key* 'normal k8s-output-mode-map (kbd "K") #'k8s-stop
                    (kbd "q") #'quit-window))

;;;###autoload
(defun k8s (&optional new)
  "Open the Kubernetes dashboard.  With prefix NEW, create another dashboard.
Initial view spans all namespaces; the context is captured from kubeconfig.
Neither context selection nor namespace selection modifies kubeconfig."
  (interactive "P")
  (unless (executable-find k8s-executable)
    (user-error "Cannot find %s; install kubectl or set k8s-executable" k8s-executable))
  (let ((buffer (if new (generate-new-buffer "*k8s*") (get-buffer-create "*k8s*"))))
    (pop-to-buffer buffer)
    (unless (derived-mode-p 'k8s-mode)
      (k8s-mode)
      (setq k8s--types (copy-sequence k8s-resource-types)))
    (if k8s--ready (k8s-refresh)
      (k8s--cancel)
      (k8s--render)
      (k8s--run '("config" "current-context")
                (lambda (ok text)
                  (if (and ok (not (string-empty-p (string-trim text))))
                      (progn (setq k8s--context (string-trim text) k8s--ready t)
                             (k8s-refresh))
                    (setq k8s--notice (concat "Cannot determine context: " (string-trim text)
                                             "\nPress c to choose a context."))
                    (k8s--render)))))))

(provide 'k8s)
;;; k8s.el ends here
