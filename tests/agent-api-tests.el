;;; -*- lexical-binding: t; -*-
;;; agent-api-tests.el --- Scoped Emacs tools against synthetic sessions
(require 'ert)
(require 'cl-lib)
(require 'json)
(require 'flymake)
(require 'xref)
(require 'init-agent-center)
(require 'rata-agent-api nil t)

(defmacro rata-test-api--with-context (&rest body)
  "Run BODY with fixture context, buffers and isolated registries."
  (declare (indent 0) (debug t))
  `(let* ((root (file-name-as-directory (make-temp-file "rata-api-root-" t)))
          (outside (file-name-as-directory (make-temp-file "rata-api-outside-" t)))
          (lead (generate-new-buffer " *api-lead*"))
          (source (generate-new-buffer "api-source"))
          (foreign (generate-new-buffer "api-foreign"))
          (internal (generate-new-buffer " *api-internal*"))
          (rata-agent-center--registry (make-hash-table :test #'eq))
          (rata-agent-center--state-changes nil)
          (rata-agent-api--instances (make-hash-table :test #'equal))
          (context (list :id "fixture-context" :buffer lead :client 'fixture-client
                         :root root :active t :session-id "fixture-session")))
     (unwind-protect
         (progn
           (with-current-buffer lead
             (setq-local major-mode 'agent-shell-mode default-directory root
                         agent-shell--state (copy-tree '((:client . fixture-client) (:session (:id . "fixture-session")))))
             (rata-agent-center--add-entry lead :project root :state 'ready))
           (with-current-buffer source
             (setq-local default-directory root buffer-file-name (expand-file-name "a.el" root))
             (insert "one\ntwo\nthree\n"))
           (with-current-buffer foreign
             (setq-local default-directory outside buffer-file-name (expand-file-name "outside.el" outside)))
           (with-current-buffer internal
             (setq-local default-directory root buffer-file-name (expand-file-name "internal.el" root)))
           (puthash "fixture-context" context rata-agent-api--instances)
           ,@body)
       (dolist (buffer (list lead source foreign internal))
         (when (buffer-live-p buffer)
           (with-current-buffer buffer (set-buffer-modified-p nil))
           (kill-buffer buffer)))
       (delete-directory root t)
       (delete-directory outside t))))

(ert-deftest rata-test-agent-api-allowlist ()
  (should (equal rata-agent-api-tool-allowlist
                 '("diagnostics" "xref_definitions" "xref_references" "buffers_project" "buffer_tail"
                   "agents_list" "agent_read" "agent_wait" "agent_spawn" "agent_send")))
  (rata-test-api--with-context
    (let ((tools (rata-agent-api--tool-specs context)))
      (should (equal (mapcar (lambda (spec) (plist-get (cdr spec) :id)) tools)
                     '("diagnostics" "xref_definitions" "xref_references" "buffers_project" "buffer_tail"
                       "agents_list" "agent_read" "agent_wait" "agent_spawn" "agent_send")))
      (dolist (tool (seq-take tools 8)) (should (plist-get (cdr tool) :read-only)))
      (dolist (tool (seq-drop tools 8)) (should-not (plist-get (cdr tool) :read-only))))))

(ert-deftest rata-test-agent-api-project-buffers-and-tail ()
  (rata-test-api--with-context
    (let* ((data (rata-agent-api-buffers-project context))
           (buffers (alist-get 'buffers data))
           (tail (rata-agent-api-buffer-tail context (buffer-name source) 2)))
      (should (= (length buffers) 1))
      (should (equal (alist-get 'name (aref buffers 0)) (buffer-name source)))
      (should (equal (alist-get 'text tail) "two\nthree\n")))
    (should-error (rata-agent-api-buffer-tail context (buffer-name foreign) 2) :type 'user-error)
    (should-error (rata-agent-api-buffer-tail context (buffer-name internal) 2) :type 'user-error)
    (with-current-buffer source
      (setq buffer-file-name (expand-file-name ".agent-shell/transcripts/other.md" root)))
    (should-error (rata-agent-api-buffer-tail context (buffer-name source) 2) :type 'user-error)))

(ert-deftest rata-test-agent-api-tail-bounds-and-staleness ()
  (rata-test-api--with-context
    (with-current-buffer source (erase-buffer) (insert (make-string 40000 ?x)))
    (let ((data (rata-agent-api-buffer-tail context (buffer-name source) 9999)))
      (should (<= (length (alist-get 'text data)) 20000))
      (should (eq (alist-get 'truncated data) t)))
    (should-error (rata-agent-api-buffer-tail context (buffer-name source) -1) :type 'user-error)
    (with-current-buffer lead
      (setq agent-shell--state '((:client . replacement-client) (:session (:id . "replacement")))))
    (should-error (rata-agent-api-buffers-project context) :type 'user-error)))

(ert-deftest rata-test-agent-api-managed-shell-refused ()
  (rata-test-api--with-context
    (rata-agent-center--put lead :loop-owned t)
    (should-error (rata-agent-api-buffers-project context) :type 'user-error)))

(ert-deftest rata-test-agent-api-diagnostics-fixture ()
  (rata-test-api--with-context
    (with-current-buffer source
      (setq-local flymake-mode t)
      (let ((diagnostic (flymake-make-diagnostic source 1 3 :error "Fixture error")))
        (cl-letf (((symbol-function 'flymake-diagnostics) (lambda (&rest _) (list diagnostic))))
          (let* ((data (rata-agent-api-diagnostics context "a.el" "file"))
                 (rows (alist-get 'diagnostics data)))
            (should (= (length rows) 1))
            (should (equal (alist-get 'message (aref rows 0)) "Fixture error"))
            (should (equal (alist-get 'file (aref rows 0)) "a.el"))))))
    (should-error (rata-agent-api-diagnostics context (expand-file-name "outside.el" outside) "file") :type 'user-error)))

(ert-deftest rata-test-agent-api-xref-does-not-visit-files ()
  (rata-test-api--with-context
    (let ((items (list (xref-make "Inside" (xref-make-file-location (expand-file-name "a.el" root) 3 1))
                       (xref-make "Outside" (xref-make-file-location (expand-file-name "outside.el" outside) 7 1)))))
      (cl-letf (((symbol-function 'xref-find-backend) (lambda () 'fixture))
                ((symbol-function 'xref-backend-definitions) (lambda (&rest _) items))
                ((symbol-function 'xref-backend-references) (lambda (&rest _) items))
                ((symbol-function 'find-file-noselect) (lambda (&rest _) (ert-fail "Visited an xref file"))))
        (dolist (function '(rata-agent-api-xref-definitions rata-agent-api-xref-references))
          (let ((rows (alist-get 'locations (funcall function context "fixture" "a.el"))))
            (should (= (length rows) 1))
            (should (equal (alist-get 'file (aref rows 0)) "a.el"))
            (should (= (alist-get 'line (aref rows 0)) 3))))))))

(ert-deftest rata-test-agent-api-batch-never-creates-socket ()
  (cl-letf (((symbol-function 'rata-agent-api--server-socket) (lambda () nil))
            ((symbol-function 'make-network-process) (lambda (&rest _) (ert-fail "Created socket in batch"))))
    (let ((noninteractive t) (rata-agent-api--server-process nil))
      (should-not (rata-agent-api--ensure-local-server)))))

(ert-deftest rata-test-agent-api-existing-local-socket-is-reused ()
  (cl-letf (((symbol-function 'rata-agent-api--server-socket) (lambda () "/fixture/existing"))
            ((symbol-function 'make-network-process) (lambda (&rest _) (ert-fail "Replaced existing server"))))
    (should (equal (rata-agent-api--ensure-local-server) "/fixture/existing"))))

(ert-deftest rata-test-agent-api-thin-entry-load ()
  (let* ((emacs (expand-file-name invocation-name invocation-directory))
         (lisp (file-name-directory (locate-library "init-agent-center"))))
    (should (zerop (call-process emacs nil nil nil "-Q" "--batch" "-L" lisp
                                "--eval" "(require 'init-agent-api)"
                                "--eval" "(kill-emacs (if (or (featurep 'rata-agent-api) (featurep 'rata-emacs-mcp) (featurep 'agent-shell)) 2 0))")))))

(ert-deftest rata-test-agent-api-session-id-replacement-refused ()
  (rata-test-api--with-context
    (setf (plist-get context :session-id) nil)
    (rata-agent-api-buffers-project context)
    (should (equal (plist-get context :session-id) "fixture-session"))
    (with-current-buffer lead
      (setf (alist-get :session agent-shell--state) nil))
    (should-error (rata-agent-api-buffers-project context) :type 'user-error)))

(ert-deftest rata-test-agent-api-narrowing-is-preserved ()
  (rata-test-api--with-context
    (with-current-buffer source
      (setq-local flymake-mode t)
      (let ((diagnostic (flymake-make-diagnostic source 1 3 :error "Before narrowing")))
        (narrow-to-region 5 (point-max))
        (cl-letf (((symbol-function 'flymake-diagnostics) (lambda (&rest _) (list diagnostic))))
          (should (= (length (alist-get 'diagnostics (rata-agent-api-diagnostics context "a.el" "file"))) 1)))
        (should (= (point-min) 5))
        (rata-agent-api-buffer-tail context (buffer-name source) 2)
        (should (= (point-min) 5))))))

(ert-deftest rata-test-agent-api-nested-repo-and-symlink-refused ()
  (rata-test-api--with-context
    (let* ((nested (expand-file-name "nested" root))
           (link (expand-file-name "link.el" root)))
      (make-directory (expand-file-name ".git" root))
      (make-directory (expand-file-name "nested/.git" root) t)
      (with-current-buffer source (setq buffer-file-name (expand-file-name "a.el" nested)))
      (should-error (rata-agent-api-buffer-tail context (buffer-name source)) :type 'user-error)
      (make-symbolic-link (expand-file-name "outside.el" outside) link)
      (with-current-buffer source (setq buffer-file-name link))
      (should-error (rata-agent-api-buffer-tail context (buffer-name source)) :type 'user-error))))

(ert-deftest rata-test-agent-api-missing-transport-is-graceful ()
  (let ((rata-agent-api--warnings (make-hash-table :test #'equal)) warnings)
    (cl-letf (((symbol-function 'file-readable-p) (lambda (&rest _) nil))
              ((symbol-function 'rata-agent-api--ensure-local-server) (lambda () (ert-fail "Created socket")))
              ((symbol-function 'display-warning) (lambda (_ text &rest _) (push text warnings))))
      (dotimes (_ 2) (should-not (rata-agent-api--transport-info)))
      (should (= (length warnings) 1))
      (should (string-match-p "files are missing" (car warnings))))))

(ert-deftest rata-test-agent-api-provider-scopes-and-retires ()
  (require 'rata-emacs-mcp (expand-file-name "rata-emacs-mcp.el" rata-agent-api--package-directory))
  (rata-test-api--with-context
    (rata-agent-api--retire context)
    (let ((noninteractive nil)
          (rata-emacs-mcp--servers (make-hash-table :test #'equal)))
      (cl-letf (((symbol-function 'rata-agent-api--transport-info)
                 (lambda () (list :socket "/fixture/socket with spaces"
                                  :library (expand-file-name "rata-emacs-mcp.el" rata-agent-api--package-directory)
                                  :script "/fixture/stdio.py" :client "/fixture/emacsclient" :python "/fixture/python3")))
                ((symbol-function 'rata-agent-api--project-root) (lambda () root)))
        (with-current-buffer lead
          (let* ((entry (car (rata-agent-api--mcp-provider)))
                 (old rata-agent-api--instance)
                 (tools (gethash (plist-get old :id) rata-emacs-mcp--servers))
                 (reader (car (nth 3 tools))))
            (should (= (length tools) 10))
            (should (cl-every (lambda (tool) (functionp (car tool))) tools))
            (should (equal (plist-get entry :command) "/fixture/python3"))
            (should (equal (seq-take (plist-get entry :args) 2) '("-I" "/fixture/stdio.py")))
            (should (member "--socket=/fixture/socket with spaces" (plist-get entry :args)))
            (should (member "--emacsclient=/fixture/emacsclient" (plist-get entry :args)))
            (should (member (concat "--server-id=" (plist-get old :id)) (plist-get entry :args)))
            (should (string-match-p "api-source" (funcall reader)))
            (rata-agent-api--mcp-provider)
            (should-not (plist-get old :active))
            (should-not (gethash (plist-get old :id) rata-emacs-mcp--servers))
            (should-error (funcall reader) :type 'user-error)
            (should (= (hash-table-count rata-emacs-mcp--servers) 1))
            (rata-agent-api--retire-current)
            (should (= (hash-table-count rata-emacs-mcp--servers) 0))
            (should (= (hash-table-count rata-agent-api--instances) 0))))))))

(ert-deftest rata-test-agent-api-managed-provider-never-loads-transport ()
  (rata-test-api--with-context
    (let ((noninteractive nil))
      (rata-agent-center--put lead :loop-owned t)
      (with-current-buffer lead
        (cl-letf (((symbol-function 'rata-agent-api--transport-info)
                   (lambda () (ert-fail "Loop asked for MCP transport"))))
          (should-not (rata-agent-api--mcp-provider)))))))

(defun rata-test-api--helper-buffer (root name client)
  "Synthetic ACP shell, without starting an adapter."
  (let ((buffer (generate-new-buffer name)))
    (with-current-buffer buffer
      (setq-local major-mode 'agent-shell-mode default-directory root
                  agent-shell--state (list (cons :client client)
                                           (cons :session (list (cons :id (concat name "-session"))))))
      (insert "first\nsecond\nlast\n")
      (rata-agent-center--add-entry buffer :project root :state 'starting))
    buffer))

(defmacro rata-test-api--with-helpers (&rest body)
  (declare (indent 0) (debug t))
  `(rata-test-api--with-context
     (let* ((rata-agent-api--children (make-hash-table :test #'equal))
            (child (rata-test-api--helper-buffer root "api-own-helper" 'own-client))
            (other-lead (rata-test-api--helper-buffer root "api-other-lead" 'other-lead-client))
            (other-child (rata-test-api--helper-buffer root "api-other-helper" 'other-client))
            (other-context (list :id "other-context" :buffer other-lead :client 'other-lead-client
                                 :root root :active t :session-id "api-other-lead-session")))
       (unwind-protect
           (progn
             (puthash "other-context" other-context rata-agent-api--instances)
             (let ((own (rata-agent-api--register-child context child))
                   (other (rata-agent-api--register-child other-context other-child)))
               ,@body))
         (dolist (buffer (list child other-child other-lead))
           (when (buffer-live-p buffer)
             (with-current-buffer buffer (set-buffer-modified-p nil))
             (kill-buffer buffer)))))))

(ert-deftest rata-test-agent-api-helper-list-and-read-scoped ()
  (rata-test-api--with-helpers
    (let ((rows (alist-get 'agents (rata-agent-api-agents-list context))))
      (should (= (length rows) 1))
      (should (equal (alist-get 'id (aref rows 0)) (plist-get own :id))))
    (should (equal (alist-get 'text (rata-agent-api-agent-read context (plist-get own :id) 2))
                   "second\nlast\n"))
    (should-error (rata-agent-api-agent-read context (plist-get other :id) 2) :type 'user-error)
    (should-error (rata-agent-api-agent-wait context (plist-get other :id) '("done") 0) :type 'user-error)))

(ert-deftest rata-test-agent-api-helper-wait-event-and-timeout ()
  (rata-test-api--with-helpers
    (let ((timer (run-at-time 0.01 nil (lambda () (rata-agent-center--put child :state 'done)))))
      (unwind-protect
          (let ((result (rata-agent-api-agent-wait context (plist-get own :id) ["done"] 1)))
            (should (eq (alist-get 'timed_out result) :json-false))
            (should (equal (alist-get 'state (alist-get 'agent result)) "done")))
        (cancel-timer timer)))
    (cl-letf (((symbol-function 'accept-process-output) (lambda (&rest _) (ert-fail "Zero timeout waited"))))
      (should (eq (alist-get 'timed_out (rata-agent-api-agent-wait context (plist-get own :id) '("working") 0)) t)))
    (should-error (rata-agent-api-agent-wait context (plist-get own :id) '("invented") 1) :type 'user-error)))

(ert-deftest rata-test-agent-api-helper-restart-and-name-reuse-refused ()
  (rata-test-api--with-helpers
    (with-current-buffer child
      (setf (alist-get :client agent-shell--state) 'replacement-client))
    (should-error (rata-agent-api-agent-read context (plist-get own :id)) :type 'user-error)
    (should (= (length (alist-get 'agents (rata-agent-api-agents-list context))) 0))
    (let ((name (buffer-name child)))
      (kill-buffer child)
      (setq child (rata-test-api--helper-buffer root name 'new-client))
      (should-error (rata-agent-api-agent-read context (plist-get own :id)) :type 'user-error))))

(ert-deftest rata-test-agent-api-new-endpoint-same-lead-retains-ownership ()
  (rata-test-api--with-helpers
    (let ((replacement (copy-sequence context)))
      (setf (plist-get replacement :id) "replacement-endpoint")
      (puthash "replacement-endpoint" replacement rata-agent-api--instances)
      (should (= (length (alist-get 'agents (rata-agent-api-agents-list replacement))) 1))
      (with-current-buffer lead
        (setf (alist-get :session agent-shell--state) '((:id . "different-session"))))
      (setf (plist-get replacement :session-id) "different-session")
      (should (= (length (alist-get 'agents (rata-agent-api-agents-list replacement))) 0)))))

(ert-deftest rata-test-agent-api-helper-wait-caps-timeout ()
  (rata-test-api--with-helpers
    (let ((first t))
      (cl-letf (((symbol-function 'float-time)
                 (lambda (&rest _) (if first (progn (setq first nil) 100) 131)))
                ((symbol-function 'accept-process-output) (lambda (&rest _) (ert-fail "Timeout exceeded 30 seconds"))))
        (should (eq (alist-get 'timed_out
                               (rata-agent-api-agent-wait context (plist-get own :id) '("done") 999)) t))))))

(ert-deftest rata-test-agent-api-helper-wait-refuses-replacement ()
  (rata-test-api--with-helpers
    (let ((timer (run-at-time 0.01 nil
                              (lambda () (with-current-buffer child
                                           (setf (alist-get :client agent-shell--state) 'replacement-client))))))
      (unwind-protect
          (should-error (rata-agent-api-agent-wait context (plist-get own :id) '("done") 1) :type 'user-error)
        (cancel-timer timer)))))

(ert-deftest rata-test-agent-api-send-and-delivery-scope ()
  (rata-test-api--with-helpers
    (let (delivered resumed)
      (cl-letf (((symbol-function 'rata-agent-center--schedule-render) #'ignore)
                ((symbol-function 'require) (lambda (&rest _) t))
                ((symbol-function 'shell-maker-busy) (lambda () nil))
                ((symbol-function 'agent-shell--prompt-input) (lambda () nil))
                ((symbol-function 'agent-shell--prompt-queue-enqueue)
                 (lambda (&rest args) (push (list (current-buffer) (plist-get args :prompt)) delivered)))
                ((symbol-function 'agent-shell-prompt-queue-resume) (lambda () (cl-incf resumed))))
        (setq resumed 0)
        (should-error (rata-agent-api-agent-send context (plist-get other :id) "private") :type 'user-error)
        (rata-agent-api-agent-send context (plist-get own :id) "first")
        (rata-agent-api--drain-messages)
        (should-not delivered)
        (rata-agent-center--put child :state 'ready)
        (rata-agent-api--drain-messages)
        (rata-agent-api--drain-messages)
        (should (equal delivered (list (list child "first"))))
        (should (= resumed 1))
        (rata-agent-api-agent-send context (plist-get own :id) "stale")
        (with-current-buffer lead (setf (alist-get :client agent-shell--state) 'replacement))
        (rata-agent-api--drain-messages)
        (should (= resumed 1))
        (should-not (plist-get (gethash (plist-get own :id) rata-agent-api--children) :pending))))))

(ert-deftest rata-test-agent-api-delivery-waits-for-legacy-draft ()
  (rata-test-api--with-helpers
    (let ((draft "operator draft") delivered)
      (cl-letf (((symbol-function 'rata-agent-center--schedule-render) #'ignore)
                ((symbol-function 'require) (lambda (&rest _) t))
                ((symbol-function 'shell-maker-busy) (lambda () nil))
                ((symbol-function 'agent-shell--prompt-input) (lambda () draft))
                ((symbol-function 'agent-shell--prompt-queue-enqueue) (lambda (&rest _) (setq delivered t)))
                ((symbol-function 'agent-shell-prompt-queue-resume) #'ignore))
        (with-current-buffer child (setq-local agent-shell-persistent-prompt-enabled nil))
        (rata-agent-center--put child :state 'ready)
        (rata-agent-api-agent-send context (plist-get own :id) "message")
        (rata-agent-api--drain-messages)
        (should-not delivered)
        (setq draft nil)
        (rata-agent-api--drain-messages)
        (should delivered)))))

(ert-deftest rata-test-agent-api-spawn-confirmation-cap-and-reservation ()
  (rata-test-api--with-helpers
    (let ((rata-agent-api-max-children 2) (rata-agent-api-spawn-confirm t)
          (rata-agent-api--reservations nil) spawned confirmed fresh)
      (unwind-protect
          (cl-letf (((symbol-function 'rata-agent-api--spawn-base) (lambda (&rest _) "agent/lead"))
                    ((symbol-function 'rata-agent-api--fresh-config) (lambda (_) 'fresh-config))
                    ((symbol-function 'rata-agent-center--schedule-render) #'ignore)
                    ((symbol-function 'yes-or-no-p)
                     (lambda (_)
                       (cl-incf confirmed)
                       ;; Reservation consumes the last slot even before a shell exists.
                       (should-error (rata-agent-api-agent-spawn context "reentrant" "text") :type 'user-error)
                       t))
                    ((symbol-function 'rata-agent-api--start-helper)
                     (lambda (directory config)
                       (setq spawned (list directory config)
                             fresh (rata-test-api--helper-buffer directory "api-spawned" 'fresh-client)))))
            (setq confirmed 0)
            (let* ((result (rata-agent-api-agent-spawn context "task" "instructions"))
                   (id (alist-get 'id (alist-get 'agent result))))
              (should (= confirmed 1))
              (should (equal spawned (list root 'fresh-config)))
              (should (equal (plist-get (gethash id rata-agent-api--children) :pending) '("instructions")))
              (should-error (rata-agent-api-agent-spawn context "over cap" "text") :type 'user-error)
              (should (= confirmed 1))))
        (when (buffer-live-p fresh) (kill-buffer fresh))))))

(ert-deftest rata-test-agent-api-declined-spawn-does-not-create ()
  (rata-test-api--with-helpers
    (let ((rata-agent-api-spawn-confirm t) (rata-agent-api-max-children 3))
      (cl-letf (((symbol-function 'rata-agent-api--spawn-base) (lambda (&rest _) "main"))
                ((symbol-function 'rata-agent-api--fresh-config) (lambda (_) 'fresh))
                ((symbol-function 'yes-or-no-p) (lambda (_) nil))
                ((symbol-function 'rata-agent-api--start-helper) (lambda (&rest _) (ert-fail "Declined start"))))
        (should-error (rata-agent-api-agent-spawn context "task" "text") :type 'user-error)
        (should (= (rata-agent-api--child-count context) 1))))))

(ert-deftest rata-test-agent-api-helper-config-does-not-copy-permissions ()
  (rata-test-api--with-context
    (let ((normal (list (cons :identifier 'fixture) (cons :session-meta '((permission . "unsafe")))
                        (cons :default-session-mode-id (lambda () "acceptEdits"))
                        (cons :default-config-options (lambda () '((mode . "unsafe")))))))
      (with-current-buffer lead
        (setq-local agent-shell--state
                    (cons '(:agent-config (:identifier . fixture))
                          (buffer-local-value 'agent-shell--state lead))))
      (cl-letf (((symbol-function 'require) (lambda (&rest _) t))
                ((symbol-function 'agent-shell--resolved-agent-configs) (lambda () (list normal))))
        (let ((config (rata-agent-api--fresh-config context)))
          (should-not (funcall (map-elt config :default-session-mode-id)))
          (should-not (funcall (map-elt config :default-config-options)))
          (should-not (map-elt config :session-meta))
          (should (equal (funcall (map-elt normal :default-session-mode-id)) "acceptEdits")))))))

(ert-deftest rata-test-agent-api-worktree-lead-base-and-dirty-refusal ()
  (rata-test-api--with-context
    (require 'init-agent-worktree)
    (let ((process-environment (cons "GIT_CONFIG_GLOBAL=/dev/null" process-environment))
          (rata-agent-api--children (make-hash-table :test #'equal))
          (rata-agent-api-spawn-confirm nil) (rata-agent-worktree-base 'default)
          helper helper-dir)
      (rata-agent-worktree--git! root "init" "-q" "-b" "main")
      (rata-agent-worktree--git! root "-c" "user.name=Fixture" "-c" "user.email=fixture@example.invalid"
                                 "commit" "--allow-empty" "-qm" "fixture")
      (rata-agent-worktree--git! root "switch" "-qc" "agent/lead")
      ;; Fixture source content is not a real unsaved file in this scenario.
      (with-current-buffer source (set-buffer-modified-p nil))
      (unwind-protect
          (cl-letf (((symbol-function 'rata-agent-api--fresh-config) (lambda (_) 'fresh))
                    ((symbol-function 'rata-agent-center--schedule-render) #'ignore)
                    ((symbol-function 'rata-agent-api--start-helper)
                     (lambda (directory _)
                       (setq helper-dir directory helper (rata-test-api--helper-buffer directory "api-git-helper" 'new)))))
            (rata-agent-api-agent-spawn context "fixture" "instructions" t)
            (let ((branch (rata-agent-worktree--current-base helper-dir)))
              (should (equal (rata-agent-worktree--base helper-dir branch) "agent/lead"))
              (should (equal (rata-agent-worktree--git! helper-dir "rev-parse" "HEAD")
                             (rata-agent-worktree--git! root "rev-parse" "HEAD"))))
            (with-temp-file (expand-file-name "dirty" root) (insert "fixture"))
            (should-error (rata-agent-api-agent-spawn context "dirty" "text" t) :type 'user-error)
            (rata-agent-worktree--git! root "checkout" "--detach" "-q")
            (should-error (rata-agent-api-agent-spawn context "detached" "text") :type 'user-error))
        (when (buffer-live-p helper) (kill-buffer helper))))))

(ert-deftest rata-test-agent-api-panel-helper-family-urgency-and-actions ()
  (rata-test-api--with-helpers
    (rata-agent-center--put lead :layout "work" :title "lead" :state 'ready
                            :session-client 'fixture-client :session-id "fixture-session")
    (rata-agent-center--put child :layout "work" :title "child" :state 'needs-input)
    (rata-agent-center--put other-lead :layout "work" :state 'error)
    (let* ((entries (list (rata-agent-center--entry other-lead)
                          (rata-agent-center--entry child) (rata-agent-center--entry lead)))
           (groups (rata-agent-center--groups entries (float-time)))
           (rows (cdar groups)))
      ;; Child urgency lifts the whole family, retaining the lead first.
      (should (equal (mapcar #'car rows) (list lead child other-lead)))
      (should (string-prefix-p "  ↳ " (aref (cadr (cadr rows)) 2)))
      (should (string-match-p "input" (aref (cadr (cadr rows)) 0)))
      (should (eq (plist-get (rata-agent-center--most-urgent) :buffer) child))
      (with-temp-buffer
        (rata-agent-center-mode)
        (setq tabulated-list-groups groups)
        (tabulated-list-print)
        (goto-char (point-min))
        (rata-agent-center-next-attention-row)
        (should (eq (tabulated-list-get-id) child))
        (let (target)
          (cl-letf (((symbol-function 'rata-agent-center--respond-permission)
                     (lambda (buffer _action) (setq target buffer))))
            (rata-agent-center-allow)
            (should (eq target child)))))
      (should-not (cdar (rata-agent-center--groups entries (float-time) '("work")))))))

(ert-deftest rata-test-agent-api-panel-parent-restart-and-layout-boundary ()
  (rata-test-api--with-helpers
    (rata-agent-center--put lead :layout "work" :state 'ready
                            :session-client 'fixture-client :session-id "fixture-session")
    (rata-agent-center--put child :layout "home" :state 'needs-input)
    (let ((entries (list (rata-agent-center--entry lead) (rata-agent-center--entry child))))
      (should-not (rata-agent-center--helper-parent (cadr entries) entries))
      (should (= (length (rata-agent-center--groups entries (float-time))) 2)))
    (rata-agent-center--put child :layout "work")
    (rata-agent-center--put lead :session-client 'replacement)
    (let* ((entries (list (rata-agent-center--entry lead) (rata-agent-center--entry child)))
           (rows (rata-agent-center--hierarchy-rows entries (float-time))))
      (should-not (rata-agent-center--helper-parent (cadr entries) entries))
      (should (eq (caar rows) child))
      (should-not (string-prefix-p "  ↳ " (aref (cadar rows) 2))))))

(ert-deftest rata-test-agent-api-panel-nested-helpers-and-cycles ()
  (rata-test-api--with-helpers
    (let ((grandchild (rata-test-api--helper-buffer root "api-grandchild" 'grandchild-client)))
      (unwind-protect
          (progn
            (rata-agent-center--put lead :state 'ready :session-client 'fixture-client :session-id "fixture-session")
            (rata-agent-center--put child :state 'working :session-client 'own-client :session-id "api-own-helper-session")
            (rata-agent-center--put grandchild :state 'needs-input :helper-id "grandchild"
                                    :lead-buffer child :lead-client 'own-client :lead-session "api-own-helper-session")
            (let* ((entries (mapcar #'rata-agent-center--entry (list grandchild child lead)))
                   (rows (rata-agent-center--hierarchy-rows entries (float-time))))
              (should (equal (mapcar #'car rows) (list lead child grandchild)))
              (should (string-prefix-p "    ↳ " (aref (cadr (nth 2 rows)) 2))))
            ;; Corrupt/stale ancestry must never lose rows or recurse forever.
            (rata-agent-center--put lead :helper-id "cycle" :lead-buffer child
                                    :lead-client 'own-client :lead-session "api-own-helper-session")
            (let* ((entries (mapcar #'rata-agent-center--entry (list grandchild child lead)))
                   (rows (rata-agent-center--hierarchy-rows entries (float-time))))
              (should (= (length rows) 3))
              (should (= (length (delete-dups (mapcar #'car rows))) 3))))
        (kill-buffer grandchild)))))

(provide 'agent-api-tests)
