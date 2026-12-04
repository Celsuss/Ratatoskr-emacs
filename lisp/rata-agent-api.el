;;; -*- lexical-binding: t; -*-
;;; rata-agent-api.el --- Scoped tools for an interactive lead session
(require 'cl-lib)
(require 'json)
(require 'map)
(require 'subr-x)
(require 'init-agent-api)
(require 'init-agent-center)

(declare-function project-current "project")
(declare-function project-root "project")
(declare-function projectile-project-root "projectile")
(declare-function flymake-diagnostics "flymake")
(declare-function flymake-diagnostic-beg "flymake")
(declare-function flymake-diagnostic-type "flymake")
(declare-function flymake-diagnostic-text "flymake")
(declare-function flycheck-error-line "flycheck")
(declare-function flycheck-error-column "flycheck")
(declare-function flycheck-error-level "flycheck")
(declare-function flycheck-error-message "flycheck")
(declare-function flycheck-error-filename "flycheck")
(declare-function xref-find-backend "xref")
(declare-function xref-backend-definitions "xref")
(declare-function xref-backend-references "xref")
(declare-function xref-item-location "xref")
(declare-function xref-item-summary "xref")
(declare-function xref-file-location-p "xref")
(declare-function xref-file-location-file "xref")
(declare-function xref-file-location-line "xref")
(declare-function xref-file-location-column "xref")
(declare-function xref-buffer-location-p "xref")
(declare-function xref-buffer-location-buffer "xref")
(declare-function xref-buffer-location-position "xref")
(declare-function rata-emacs-mcp-register-server "rata-emacs-mcp")
(declare-function rata-emacs-mcp-unregister-server "rata-emacs-mcp")
(declare-function server-ensure-safe-dir "server")
(declare-function server-process-filter "server")
(declare-function server-sentinel "server")
(declare-function agent-shell--resolved-agent-configs "agent-shell")
(declare-function agent-shell--start "agent-shell")
(declare-function agent-shell--prompt-input "agent-shell-prompt")
(declare-function agent-shell--prompt-queue-enqueue "agent-shell-prompt-queue")
(declare-function agent-shell-prompt-queue-resume "agent-shell-prompt-queue")
(declare-function shell-maker-busy "shell-maker")
(declare-function rata-agent-worktree-create "init-agent-worktree")
(declare-function rata-agent-worktree-branch-name "init-agent-worktree")
(declare-function rata-agent-worktree--current-base "init-agent-worktree")
(declare-function rata-agent-worktree--git! "init-agent-worktree")
(eval-when-compile
  (defvar flymake-mode)
  (defvar flycheck-mode)
  (defvar flycheck-current-errors)
  (defvar server-socket-dir)
  (defvar locale-coding-system))

(defconst rata-agent-api-tool-allowlist
  '("diagnostics" "xref_definitions" "xref_references" "buffers_project" "buffer_tail"
    "agents_list" "agent_read" "agent_wait" "agent_spawn" "agent_send")
  "Exact planned tool surface. Only implemented tools are registered.")
(defvar rata-agent-api--instances (make-hash-table :test #'equal)
  "Opaque server ID -> lead/client/project instance, never selected by tool args.")
(defvar rata-agent-api--warnings (make-hash-table :test #'equal))
(defvar-local rata-agent-api--instance nil)

(defun rata-agent-api--warn (problem)
  "Report unavailable transport PROBLEM once."
  (unless (gethash problem rata-agent-api--warnings)
    (puthash problem t rata-agent-api--warnings)
    (display-warning 'init-agent-api (concat "Emacs MCP unavailable: " problem) :warning)))

(defun rata-agent-api--validate (context)
  "Return CONTEXT's frozen root, refusing stale or managed ownership."
  (unless (and (plist-get context :active)
               (eq context (gethash (plist-get context :id) rata-agent-api--instances)))
    (user-error "This Emacs MCP session has ended"))
  (let ((lead (plist-get context :buffer)) (root (plist-get context :root)))
    (unless (buffer-live-p lead) (user-error "The lead shell was closed"))
    (with-current-buffer lead
      (rata-agent-center--require-interactive-shell lead)
      (let* ((state (rata-agent-center--shell-state lead))
             (client (map-elt state :client))
             (id (map-nested-elt state '(:session :id)))
             (recorded (plist-get context :session-id)))
        (unless (eq client (plist-get context :client)) (user-error "The lead client was replaced"))
        (when (and (listp client) (map-contains-key client :process)
                   (not (and (processp (map-elt client :process))
                             (process-live-p (map-elt client :process)))))
          (user-error "The lead client has stopped"))
        (when (and recorded (not (equal recorded id))) (user-error "The lead session changed"))
        ;; MCP may connect before session/new returns its first identity.
        (when (and (not recorded) (stringp id) (not (string-empty-p id)))
          (setf (plist-get context :session-id) id)))
      (unless (and (stringp root) (not (file-remote-p root)) (file-directory-p root)
                   (not (file-remote-p default-directory))
                   (file-directory-p default-directory)
                   (or (file-equal-p default-directory root)
                       (file-in-directory-p default-directory root)))
        (user-error "The lead left its project or its worktree was removed")))
    root))

(defun rata-agent-api--path (context file &optional quiet)
  "Canonical project FILE, or nil with QUIET; never read file contents.
Internal Git/agent state and nested repositories are outside this surface."
  (condition-case err
      (let* ((root (rata-agent-api--validate context))
             (path (and (stringp file) (not (file-remote-p file))
                        (file-truename (expand-file-name file root))))
             (relative (and path (file-relative-name path root)))
             (project-git (or (plist-get context :git-root) (locate-dominating-file root ".git")))
             (file-git (and path (locate-dominating-file path ".git"))))
        (unless (and path (file-in-directory-p path root)
                     (not (string-match-p "\\(?:\\`\\|/\\)\\(?:\\.git\\|\\.agent-shell\\)\\(?:/\\|\\'\\)" relative))
                     (not (string-match-p "\\`\\.authinfo\\(?:\\.gpg\\)?\\'" (file-name-nondirectory path)))
                     (equal (and project-git (file-truename project-git))
                            (and file-git (file-truename file-git))))
          (user-error "File is outside this tool's project or is internal state"))
        path)
    (error (unless quiet (signal (car err) (cdr err))))))

(defun rata-agent-api--file-buffer-p (context buffer)
  "Whether BUFFER is a visible project file, excluding agent and internal buffers."
  (and (buffer-live-p buffer)
       (not (string-match-p "\\`[ *]" (buffer-name buffer)))
       (with-current-buffer buffer
         (and buffer-file-name (not (derived-mode-p 'agent-shell-mode 'vterm-mode))
              (rata-agent-api--path context buffer-file-name t)))))

(defun rata-agent-api--buffers (context)
  "Eligible open file buffers in CONTEXT, never visiting a file."
  (rata-agent-api--validate context)
  (seq-filter (lambda (buffer) (rata-agent-api--file-buffer-p context buffer)) (buffer-list)))

(defun rata-agent-api-buffers-project (context)
  "Format eligible open file buffers in CONTEXT's project."
  (let ((root (rata-agent-api--validate context)))
    `((buffers . ,(vconcat
                   (mapcar (lambda (buffer)
                             `((name . ,(buffer-name buffer))
                               (file . ,(file-relative-name (buffer-file-name buffer) root))
                               (modified . ,(if (buffer-modified-p buffer) t :json-false))))
                           (seq-take (rata-agent-api--buffers context) 100)))))))

(defun rata-agent-api--line-count (value)
  "Positive VALUE, bounded to 200 lines; nil defaults to 40."
  (when (and (stringp value) (string-match-p "\\`[0-9]+\\'" value)) (setq value (string-to-number value)))
  (unless (or (null value) (and (integerp value) (> value 0))) (user-error "lines must be a positive integer"))
  (min (or value 40) 200))

(defun rata-agent-api--tail (buffer lines)
  "Bounded BUFFER tail after the caller has checked ownership."
  (let ((count (rata-agent-api--line-count lines)))
    (with-current-buffer buffer
      (save-excursion
        (save-restriction
          (widen)
          (goto-char (point-max))
          (forward-line (- (if (bolp) count (1- count))))
          (let ((start (max (point) (- (point-max) 20000))))
            `((text . ,(buffer-substring-no-properties start (point-max)))
              (truncated . ,(if (> start (point-min)) t :json-false)))))))))

(defun rata-agent-api-buffer-tail (context name &optional lines)
  "Format the tail of existing project buffer NAME in CONTEXT."
  (let* ((root (rata-agent-api--validate context))
         (buffer (and (stringp name) (get-buffer name))))
    (unless (rata-agent-api--file-buffer-p context buffer) (user-error "Choose an open project file buffer"))
    (append `((name . ,name) (file . ,(file-relative-name (buffer-file-name buffer) root)))
            (rata-agent-api--tail buffer lines))))

(defun rata-agent-api--selected-buffers (context file)
  "Project buffers in CONTEXT, or the already-open FILE only."
  (let ((buffers (rata-agent-api--buffers context)))
    (if (not file) buffers
      (let* ((path (rata-agent-api--path context file))
             (buffer (seq-find (lambda (buffer)
                                 (equal path (file-truename (buffer-file-name buffer)))) buffers)))
        (unless buffer (user-error "File is not open as an eligible project buffer"))
        (list buffer)))))

(defun rata-agent-api-diagnostics (context &optional file scope)
  "Format cached diagnostics for FILE or project SCOPE in CONTEXT.
Never runs checks."
  (unless (member scope '(nil "file" "project")) (user-error "scope must be file or project"))
  (let* ((root (rata-agent-api--validate context))
         (buffers (rata-agent-api--selected-buffers context file)) rows)
    (when (equal scope "project") (setq buffers (rata-agent-api--buffers context)))
    (when (and (equal scope "file") (not file)) (setq buffers (seq-take buffers 1)))
    (dolist (buffer buffers)
      (with-current-buffer buffer
        (save-restriction
          (widen)
        (let ((relative (file-relative-name buffer-file-name root)))
          (when (and (bound-and-true-p flymake-mode) (fboundp 'flymake-diagnostics))
            (dolist (diagnostic (flymake-diagnostics))
              (push `((file . ,relative) (line . ,(line-number-at-pos (flymake-diagnostic-beg diagnostic)))
                      (level . ,(format "%s" (flymake-diagnostic-type diagnostic)))
                      (message . ,(truncate-string-to-width (flymake-diagnostic-text diagnostic) 500))) rows)))
          (when (bound-and-true-p flycheck-mode)
            (dolist (diagnostic flycheck-current-errors)
              (when-let* ((path (rata-agent-api--path context (or (flycheck-error-filename diagnostic) buffer-file-name) t)))
                (push `((file . ,(file-relative-name path root)) (line . ,(or (flycheck-error-line diagnostic) 1))
                        (column . ,(or (flycheck-error-column diagnostic) 0))
                        (level . ,(format "%s" (flycheck-error-level diagnostic)))
                        (message . ,(truncate-string-to-width (or (flycheck-error-message diagnostic) "") 500))) rows))))))))
    (rata-agent-api--validate context)
    `((diagnostics . ,(vconcat (seq-take (nreverse rows) 100))))))

(defun rata-agent-api--xref (context symbol file references)
  "Format project xrefs for SYMBOL in FILE, choosing REFERENCES or definitions."
  (unless (and (stringp symbol) (not (string-blank-p symbol))) (user-error "symbol must be nonblank text"))
  (require 'xref)
  (let* ((root (rata-agent-api--validate context))
         (buffer (car (rata-agent-api--selected-buffers context file))) items rows)
    (unless buffer (user-error "Open a project source buffer for xref"))
    (with-current-buffer buffer
      (let ((default-directory root) (backend (xref-find-backend)))
        (unless backend (user-error "No xref backend for this buffer"))
        (setq items (funcall (if references #'xref-backend-references #'xref-backend-definitions) backend symbol))))
    (rata-agent-api--validate context)
    (dolist (item (seq-take items 100))
      (let* ((location (xref-item-location item))
             (filename (cond ((xref-file-location-p location) (xref-file-location-file location))
                             ((xref-buffer-location-p location)
                              (buffer-file-name (xref-buffer-location-buffer location)))))
             (path (and filename (rata-agent-api--path context filename t))))
        (when path
          (let ((line (if (xref-file-location-p location) (xref-file-location-line location)
                        (with-current-buffer (xref-buffer-location-buffer location)
                          (save-restriction
                            (widen)
                            (line-number-at-pos (xref-buffer-location-position location)))))))
            (push `((file . ,(file-relative-name path root)) (line . ,line)
                    (column . ,(if (xref-file-location-p location) (xref-file-location-column location) 0))
                    (summary . ,(truncate-string-to-width (xref-item-summary item) 300))) rows)))))
    `((locations . ,(vconcat (nreverse rows))))))

(defun rata-agent-api-xref-definitions (context symbol &optional file)
  "Project definitions for SYMBOL in CONTEXT, using open FILE when supplied."
  (rata-agent-api--xref context symbol file nil))
(defun rata-agent-api-xref-references (context symbol &optional file)
  "Project references for SYMBOL in CONTEXT, using open FILE when supplied."
  (rata-agent-api--xref context symbol file t))

(defun rata-agent-api--invoke (context function &rest arguments)
  "Call fixed tool FUNCTION with CONTEXT and ARGUMENTS, returning JSON text.
The owned endpoint translates tool errors into MCP error results."
  (json-encode (apply function context arguments)))

(defun rata-agent-api--read-tool-specs (context)
  "Read-only MCP closures bound to CONTEXT; no client-supplied owner selector."
  (list
   (list (lambda (&optional file scope)
           "Read cached project diagnostics.
MCP Parameters:
  file - optional project file, already open
  scope - file or project (default project)"
           (rata-agent-api--invoke context #'rata-agent-api-diagnostics file scope))
         :id "diagnostics" :description "Cached diagnostics in this project" :read-only t)
   (list (lambda (symbol &optional file)
           "Find project definitions without visiting files.
MCP Parameters:
  symbol - symbol to resolve
  file - optional open source file for backend context"
           (rata-agent-api--invoke context #'rata-agent-api-xref-definitions symbol file))
         :id "xref_definitions" :description "Project symbol definitions" :read-only t)
   (list (lambda (symbol &optional file)
           "Find project references without visiting files.
MCP Parameters:
  symbol - symbol to resolve
  file - optional open source file for backend context"
           (rata-agent-api--invoke context #'rata-agent-api-xref-references symbol file))
         :id "xref_references" :description "Project symbol references" :read-only t)
   (list (lambda () "List open project file buffers."
           (rata-agent-api--invoke context #'rata-agent-api-buffers-project))
         :id "buffers_project" :description "Open project file buffers" :read-only t)
   (list (lambda (name &optional lines)
           "Read a bounded tail of an existing project file buffer.
MCP Parameters:
  name - exact buffer name from buffers_project
  lines - positive line count, maximum 200 (default 40)"
           (rata-agent-api--invoke context #'rata-agent-api-buffer-tail name lines))
         :id "buffer_tail" :description "Tail of an open project file buffer" :read-only t
         :param-schemas '(("lines" (type . "integer") (minimum . 1) (maximum . 200))))))

(defun rata-agent-api--server-socket ()
  "This Emacs process's running local server socket, without connecting to it."
  (let ((process (and (boundp 'server-process) (symbol-value 'server-process))))
    (when (and (processp process) (process-live-p process)
               (not (and (boundp 'server-use-tcp) (symbol-value 'server-use-tcp))))
      (process-get process :server-file))))

(defconst rata-agent-api--package-directory
  (expand-file-name "../packages/rata-emacs-mcp/"
                    (file-name-directory (or load-file-name buffer-file-name)))
  "Owned transport location, independent of the current project.")

(defvar rata-agent-api--server-process nil
  "Local socket listener created for this Emacs process, never another server.")

(defun rata-agent-api--stop-local-server ()
  "Close only the MCP-owned listener when this Emacs exits."
  (when (processp rata-agent-api--server-process)
    (let ((socket (process-get rata-agent-api--server-process :server-file)))
      (when (process-live-p rata-agent-api--server-process)
        (delete-process rata-agent-api--server-process))
      ;; server-sentinel deliberately leaves daemon-provided sockets alone.
      ;; This one was created here, even when Emacs itself is a daemon.
      (when (and socket (file-exists-p socket)) (delete-file socket))))
  (setq rata-agent-api--server-process nil))

(defun rata-agent-api--ensure-local-server ()
  "Reuse this Emacs's local socket or create a unique listener at session time.
Never start a daemon, replace an existing server, or create sockets in batch.
Use Emacs's authenticated local-server protocol and private socket directory."
  (or (rata-agent-api--server-socket)
      (and (processp rata-agent-api--server-process)
           (process-live-p rata-agent-api--server-process)
           (process-get rata-agent-api--server-process :server-file))
      (unless noninteractive
        (require 'server)
        (let* ((name (format "rata-mcp-%s-%s" (emacs-pid)
                             (substring (secure-hash 'sha256 (format "%s:%s" (float-time) (random))) 0 12)))
               (socket (expand-file-name name server-socket-dir)))
          (server-ensure-safe-dir (file-name-directory socket))
          (setq rata-agent-api--server-process
                (with-file-modes #o700
                  (make-network-process
                   :name name :server t :noquery t :family 'local :service socket
                   :sentinel #'server-sentinel :filter #'server-process-filter
                   :coding (cons 'raw-text-unix locale-coding-system)
                   :plist (list :authenticated t :server-file socket))))
          (add-hook 'kill-emacs-hook #'rata-agent-api--stop-local-server)
          socket))))

(defun rata-agent-api--transport-info ()
  "Owned transport paths, or nil with one warning; never install software.
Only eligible interactive sessions call this; create a local socket after
checking all prerequisites. Configuration and batch loading stay inert."
  (let* ((library (expand-file-name "rata-emacs-mcp.el" rata-agent-api--package-directory))
         (script (expand-file-name "stdio.py" rata-agent-api--package-directory))
         (core (expand-file-name "../rata-mcp-core/rata_mcp_core.py" rata-agent-api--package-directory))
         (matching-client (expand-file-name "emacsclient" invocation-directory))
         (client (if (file-executable-p matching-client) matching-client (executable-find "emacsclient")))
         (python (executable-find "python3")))
    (cond
     ((not (and (file-readable-p library) (file-readable-p script) (file-readable-p core)))
      (rata-agent-api--warn "owned Emacs MCP package files are missing") nil)
     ((not (and client python)) (rata-agent-api--warn "python3 and emacsclient must be available") nil)
     (t
      (when-let* ((socket (rata-agent-api--ensure-local-server)))
        (list :socket socket :library library :script script :client client :python python))))))

(defun rata-agent-api--project-root ()
  "Recognized local project root for this shell, never a home-directory fallback."
  (when (file-remote-p default-directory) (user-error "Emacs MCP requires a local project"))
  (require 'project)
  (let ((root (or (when-let* ((project (project-current nil))) (project-root project))
                  (and (featurep 'projectile) (ignore-errors (projectile-project-root))))))
    (unless (and root (not (file-remote-p root)) (file-directory-p root))
      (user-error "Emacs MCP requires a recognized local project"))
    (file-name-as-directory (file-truename root))))

(defun rata-agent-api--retire (context)
  "Revoke CONTEXT first, then pair its library registration with teardown."
  (when (plist-get context :active)
    (setf (plist-get context :active) nil)
    (remhash (plist-get context :id) rata-agent-api--instances)
    (when (and (plist-get context :registered) (fboundp 'rata-emacs-mcp-unregister-server))
      (condition-case err
          (rata-emacs-mcp-unregister-server (plist-get context :id))
        (error (rata-agent-api--warn (concat "registration cleanup: " (error-message-string err))))))
    (when (buffer-live-p (plist-get context :buffer))
      (with-current-buffer (plist-get context :buffer)
        (when (eq rata-agent-api--instance context) (setq rata-agent-api--instance nil))))))

(defun rata-agent-api--retire-current ()
  "Revoke the current shell's instance on buffer closure."
  (when rata-agent-api--instance (rata-agent-api--retire rata-agent-api--instance)))

(defvar rata-agent-api--sequence 0)

(defun rata-agent-api--mcp-provider ()
  "Session-time registry entry bound to this interactive lead, or nil.
Called only during MCP configuration in a shell. Missing transport degrades
to no entry. Reuse/create a local socket here; never install or launch a model."
  (when (and (not noninteractive) rata-agent-api-enabled
             (derived-mode-p 'agent-shell-mode)
             (ignore-errors (rata-agent-center--require-interactive-shell (current-buffer))))
    (condition-case err
        (when-let* ((transport (rata-agent-api--transport-info)))
          (require 'rata-emacs-mcp (plist-get transport :library))
          (let* ((root (rata-agent-api--project-root))
                 (client (map-elt (rata-agent-center--shell-state (current-buffer)) :client))
                 (id (concat "rata-" (substring (secure-hash 'sha256
                                    (format "%s:%s:%s:%s" (emacs-pid) (float-time)
                                            (cl-incf rata-agent-api--sequence) (random))) 0 24)))
                 (context (list :id id :buffer (current-buffer) :client client :root root
                                :session-id nil :active t :registered nil
                                :git-root (locate-dominating-file root ".git"))))
            (unless client (user-error "Lead ACP client is not initialized"))
            ;; A fresh MCP configuration replaces the previous session scope.
            ;; Keep it across stdio reconnects until client/session replacement.
            (rata-agent-api--retire-current)
            (puthash id context rata-agent-api--instances)
            (condition-case registration-error
                (progn
                  (rata-emacs-mcp-register-server
                   :id id :name "Ratatoskr project tools" :version "1"
                   :instructions "Tools are scoped to this lead and project; no eval or buffer writes."
                   :tools (rata-agent-api--tool-specs context))
                  (setf (plist-get context :registered) t)
                  (setq rata-agent-api--instance context)
                  (add-hook 'kill-buffer-hook #'rata-agent-api--retire-current nil t)
                  (list (list :name "emacs" :command (plist-get transport :python)
                              :args (list "-I" (plist-get transport :script)
                                          (concat "--socket=" (plist-get transport :socket))
                                          (concat "--server-id=" id)
                                          (concat "--emacsclient=" (plist-get transport :client)))
                              :targets '(agent-shell))))
              (error (rata-agent-api--retire context)
                     (signal (car registration-error) (cdr registration-error))))))
      (error (rata-agent-api--warn (error-message-string err)) nil))))

(defvar rata-agent-api--children (make-hash-table :test #'equal)
  "Helper ID -> immutable lead/client/session/project ownership and live buffer.")
(defvar-local rata-agent-api--child-id nil)

(defun rata-agent-api--forget-current-child ()
  "Forget a closing helper without reassigning its ID to a reused buffer name."
  (when rata-agent-api--child-id
    (remhash rata-agent-api--child-id rata-agent-api--children)
    (setq rata-agent-api--child-id nil)))

(defun rata-agent-api--register-child (context child)
  "Record newly created CHILD for CONTEXT; never adopt an existing helper."
  (let ((root (rata-agent-api--validate context)))
    (unless (plist-get context :session-id) (user-error "Wait for the lead session identity before spawning"))
    (when (eq child (plist-get context :buffer)) (user-error "A lead cannot be its own helper"))
    (with-current-buffer child
      (rata-agent-center--require-interactive-shell child)
      (when rata-agent-api--child-id (user-error "Shell is already registered as a helper"))
      (let* ((state (rata-agent-center--shell-state child))
             (client (map-elt state :client))
             (id (concat "helper-" (substring (secure-hash 'sha256
                                      (format "%s:%s:%s" (float-time) (cl-incf rata-agent-api--sequence) (random))) 0 24)))
             (record (list :id id :buffer child :client client
                           :session-id (or (plist-get (rata-agent-center--entry child) :first-session-id)
                                           (map-nested-elt state '(:session :id)))
                           :directory (file-name-as-directory (file-truename default-directory))
                           :lead-buffer (plist-get context :buffer) :lead-client (plist-get context :client)
                           :lead-session (plist-get context :session-id) :lead-root root)))
        (unless client (user-error "Helper client is not initialized"))
        (puthash id record rata-agent-api--children)
        (setq rata-agent-api--child-id id)
        (add-hook 'kill-buffer-hook #'rata-agent-api--forget-current-child nil t)
        (rata-agent-center--put child :helper-id id :lead-buffer (plist-get context :buffer)
                                :lead-client (plist-get context :client) :lead-session (plist-get context :session-id))
        record))))

(defun rata-agent-api--child-owned-p (context record)
  "Whether RECORD belongs to this logical lead, independent of MCP reconnects."
  (and record (eq (plist-get record :lead-buffer) (plist-get context :buffer))
       (eq (plist-get record :lead-client) (plist-get context :client))
       (equal (plist-get record :lead-session) (plist-get context :session-id))
       (equal (plist-get record :lead-root) (plist-get context :root))))

(defun rata-agent-api--owned-child (context id &optional quiet)
  "Return owned helper ID in CONTEXT, refusing restarts and name reuse.
With QUIET omit unavailable own helpers, never reveal an unrelated shell."
  (condition-case err
      (progn
        (rata-agent-api--validate context)
        (let* ((record (and (stringp id) (gethash id rata-agent-api--children)))
               (buffer (plist-get record :buffer)))
          (unless (rata-agent-api--child-owned-p context record) (user-error "Helper is not owned by this lead"))
          (unless (buffer-live-p buffer) (user-error "Helper was closed"))
          (with-current-buffer buffer
            (rata-agent-center--require-interactive-shell buffer)
            (let* ((state (rata-agent-center--shell-state buffer))
                   (client (map-elt state :client))
                   (id (map-nested-elt state '(:session :id)))
                   (first (or (plist-get record :session-id)
                              (plist-get (rata-agent-center--entry buffer) :first-session-id) id)))
              (unless (eq client (plist-get record :client)) (user-error "Helper client was replaced"))
              (when (and first (not (equal first id))) (user-error "Helper session changed"))
              (when first (setf (plist-get record :session-id) first)))
            (unless (and (not (file-remote-p default-directory))
                         (or (file-equal-p default-directory (plist-get record :directory))
                             (file-in-directory-p default-directory (plist-get record :directory))))
              (user-error "Helper left its original project")))
          record))
    (error (unless quiet (signal (car err) (cdr err))))))

(defun rata-agent-api--child-row (record)
  "Format verified helper RECORD without reading any transcript file."
  (let* ((buffer (plist-get record :buffer)) (entry (rata-agent-center--entry buffer)))
    `((id . ,(plist-get record :id)) (name . ,(buffer-name buffer))
      (state . ,(symbol-name (or (plist-get entry :state) 'starting)))
      (title . ,(or (plist-get entry :title) "")) (directory . ,(plist-get record :directory)))))

(defun rata-agent-api-agents-list (context)
  "Format only CONTEXT's live, unchanged helpers."
  (rata-agent-api--validate context)
  (let (rows)
    (maphash (lambda (id record)
               (when (and (rata-agent-api--child-owned-p context record)
                          (rata-agent-api--owned-child context id t))
                 (push (rata-agent-api--child-row record) rows))) rata-agent-api--children)
    `((agents . ,(vconcat (nreverse rows))))))

(defun rata-agent-api-agent-read (context id &optional lines)
  "Bounded tail from owned helper ID in CONTEXT, never another session."
  (let ((record (rata-agent-api--owned-child context id)))
    (append (rata-agent-api--child-row record)
            (rata-agent-api--tail (plist-get record :buffer) lines))))

(defconst rata-agent-api--wait-states '("needs-input" "stalled" "error" "done" "working" "starting" "ready"))

(defun rata-agent-api-agent-wait (context id &optional states timeout_s)
  "Wait cooperatively for owned helper ID in STATES for at most 30 seconds.
Recheck lead and helper identities at every wakeup. No unbounded timer or
background waiter survives the call. Zero timeout is an immediate poll."
  (setq states (cond ((null states) '("done" "needs-input" "error" "stalled"))
                     ((stringp states) (list states))
                     ((or (vectorp states) (proper-list-p states)) (append states nil))
                     (t (user-error "states must be state names"))))
  (unless (and states (cl-every (lambda (state) (member state rata-agent-api--wait-states)) states))
    (user-error "Unknown requested helper state"))
  (when (and (stringp timeout_s) (string-match-p "\\`[0-9]+\\(?:\\.[0-9]+\\)?\\'" timeout_s))
    (setq timeout_s (string-to-number timeout_s)))
  (unless (or (null timeout_s) (and (numberp timeout_s) (>= timeout_s 0)))
    (user-error "timeout_s must be a nonnegative number"))
  (let ((deadline (+ (float-time) (min (or timeout_s 5) 30))) row)
    (while (progn
             (setq row (rata-agent-api--child-row (rata-agent-api--owned-child context id)))
             (and (not (member (alist-get 'state row) states)) (< (float-time) deadline)))
      (accept-process-output nil (min 0.05 (max 0 (- deadline (float-time))))))
    `((agent . ,row) (timed_out . ,(if (member (alist-get 'state row) states) :json-false t)))))

(defun rata-agent-api--helper-tool-specs (context)
  "Helper read closures with the lead identity fixed in CONTEXT."
  (list
   (list (lambda () "List only this lead's helpers."
           (rata-agent-api--invoke context #'rata-agent-api-agents-list))
         :id "agents_list" :description "This lead's helpers" :read-only t)
   (list (lambda (id &optional lines)
           "Read a bounded tail from this lead's helper.
MCP Parameters:
  id - owned helper ID from agents_list
  lines - positive line count, maximum 200 (default 40)"
           (rata-agent-api--invoke context #'rata-agent-api-agent-read id lines))
         :id "agent_read" :description "Read an owned helper" :read-only t
         :param-schemas '(("lines" (type . "integer") (minimum . 1) (maximum . 200))))
   (list (lambda (id &optional states timeout_s)
           "Wait for this lead's helper, with a bounded timeout.
MCP Parameters:
  id - owned helper ID from agents_list
  states - desired state names, default attention states
  timeout_s - timeout in seconds, maximum 30 (default 5)"
           (rata-agent-api--invoke context #'rata-agent-api-agent-wait id states timeout_s))
         :id "agent_wait" :description "Wait for an owned helper" :read-only t
         :param-schemas '(("states" (type . "array") (items (type . "string")))
                          ("timeout_s" (type . "number") (minimum . 0) (maximum . 30))))))

(defvar rata-agent-api--reservations nil
  "Lead contexts with an in-flight, possibly reentrant spawn.")

(defun rata-agent-api--text (text label limit)
  "Validate bounded nonblank TEXT for LABEL with LIMIT characters."
  (unless (and (stringp text) (not (string-blank-p text)) (<= (length text) limit))
    (user-error "%s must be nonblank text, at most %s characters" label limit))
  text)

(defun rata-agent-api--child-count (context)
  "Count live owned helpers and reserved starts for CONTEXT."
  (let ((count (cl-count-if (lambda (reserved)
                             (rata-agent-api--child-owned-p context
                              (list :lead-buffer (plist-get reserved :buffer)
                                    :lead-client (plist-get reserved :client)
                                    :lead-session (plist-get reserved :session-id)
                                    :lead-root (plist-get reserved :root))))
                           rata-agent-api--reservations)))
    ;; Replaced clients still occupy a live shell; do not evade the cap by restart.
    (maphash (lambda (_ record)
               (when (and (rata-agent-api--child-owned-p context record)
                          (buffer-live-p (plist-get record :buffer)))
                 (cl-incf count))) rata-agent-api--children)
    count))

(defun rata-agent-api--spawn-base (context worktree)
  "Validate lead branch and, for WORKTREE, clean disk and file buffers."
  (require 'init-agent-worktree)
  (let* ((root (rata-agent-api--validate context))
         (base (rata-agent-worktree--current-base root)))
    (when worktree
      (unless (string-empty-p (rata-agent-worktree--git! root "status" "--porcelain"))
        (user-error "Commit first: the lead worktree has uncommitted changes"))
      (when (seq-some (lambda (buffer)
                        (and (buffer-modified-p buffer)
                             (buffer-file-name buffer)
                             (file-in-directory-p (buffer-file-name buffer) root))) (buffer-list))
        (user-error "Save and commit first: the lead has unsaved file buffers")))
    base))

(defun rata-agent-api--fresh-config (context)
  "Fresh normal backend configuration, without lead permission overrides."
  (require 'agent-shell)
  (let* ((state (with-current-buffer (plist-get context :buffer)
                  (rata-agent-center--shell-state (current-buffer))))
         (identifier (map-nested-elt state '(:agent-config :identifier)))
         (config (and identifier
                      (seq-find (lambda (config) (eq (map-elt config :identifier) identifier))
                                (agent-shell--resolved-agent-configs)))))
    (unless config (user-error "No normal agent configuration matches the lead backend"))
    (setq config (copy-tree config))
    ;; A nil-producing function leaves the adapter's initial/default mode intact.
    ;; Never reuse the lead's current mode or configured automatic permission mode.
    (map-put! config :default-session-mode-id (lambda () nil))
    (map-put! config :default-config-options (lambda () nil))
    ;; Adapter options can contain durable permission rules. No session metadata
    ;; is needed to start a helper, so use the adapter defaults instead.
    (map-put! config :session-meta nil)
    config))

(defun rata-agent-api--start-helper (directory config)
  "Start a new normal shell in DIRECTORY with CONFIG without changing focus."
  (let ((default-directory (file-name-as-directory directory)))
    (agent-shell--start :config config :no-focus t :new-session t :session-strategy 'new)))

(defun rata-agent-api--enqueue (context record prompt)
  "Retain PROMPT until safe delivery to owned RECORD in CONTEXT."
  (rata-agent-api--owned-child context (plist-get record :id))
  (when (>= (length (plist-get record :pending)) 20)
    (user-error "Helper already has 20 pending messages"))
  (setq record (plist-put record :pending (append (plist-get record :pending) (list prompt))))
  (puthash (plist-get record :id) record rata-agent-api--children)
  (rata-agent-center--schedule-render)
  record)

(defun rata-agent-api-agent-spawn (context task prompt &optional worktree)
  "Start a confirmed, capped helper for TASK and PROMPT in CONTEXT.
WORKTREE creates a branch from the clean lead branch. No automatic rollback
removes an already-created worktree if shell startup fails."
  (rata-agent-api--text task "task" 200)
  (rata-agent-api--text prompt "prompt" 50000)
  (unless (memq worktree '(nil t :json-false)) (user-error "worktree must be boolean"))
  (setq worktree (eq worktree t))
  (let* ((root (rata-agent-api--validate context))
         (base (rata-agent-api--spawn-base context worktree))
         (config (rata-agent-api--fresh-config context))
         (directory root))
    (unless (plist-get context :session-id) (user-error "Wait for the lead session identity before spawning"))
    (unless (and (natnump rata-agent-api-max-children)
                 (< (rata-agent-api--child-count context) rata-agent-api-max-children))
      (user-error "Helper cap reached (%s)" rata-agent-api-max-children))
    (let ((rata-agent-api--reservations (cons context rata-agent-api--reservations)))
      (when (and rata-agent-api-spawn-confirm
                 (not (yes-or-no-p (format "Start helper %S for %s%s? This can spend money. "
                                          task (buffer-name (plist-get context :buffer))
                                          (if worktree (format " from branch %s" base) "")))))
        (user-error "Helper spawn declined"))
      (unless (and (natnump rata-agent-api-max-children)
                   (<= (rata-agent-api--child-count context) rata-agent-api-max-children))
        (user-error "Helper cap changed during confirmation"))
      ;; A confirmation can run arbitrary commands; do not use stale Git evidence.
      (unless (equal base (rata-agent-api--spawn-base context worktree))
        (user-error "Lead branch changed during confirmation"))
      (when worktree
        (let ((branch (concat (rata-agent-worktree-branch-name task) "-"
                              (substring (secure-hash 'sha256
                                         (format "%s:%s" (float-time) (cl-incf rata-agent-api--sequence))) 0 8))))
          (setq directory (rata-agent-worktree-create root branch t base))))
      (let* ((child (rata-agent-api--start-helper directory config))
             (record (rata-agent-api--register-child context child)))
        (rata-agent-center--put child :title task)
        (rata-agent-api--enqueue context record prompt)
        `((agent . ,(rata-agent-api--child-row record)) (queued . t))))))

(defun rata-agent-api-agent-send (context id prompt)
  "Queue PROMPT only for CONTEXT's owned helper ID."
  (rata-agent-api--text prompt "prompt" 50000)
  (let ((record (rata-agent-api--owned-child context id)))
    (rata-agent-api--enqueue context record prompt)
    `((id . ,id) (queued . t))))

(defun rata-agent-api--delivery-context (record)
  "Find the active endpoint for RECORD's unchanged logical lead."
  (let (found)
    (maphash (lambda (_ context)
               (when (and (plist-get context :active)
                          (rata-agent-api--child-owned-p context record))
                 (setq found context))) rata-agent-api--instances)
    found))

(defun rata-agent-api--drain-messages ()
  "Deliver pending helper messages once from the safe render path."
  (maphash
   (lambda (id record)
     (when (plist-get record :pending)
       (condition-case err
           (let* ((context (or (rata-agent-api--delivery-context record)
                               (user-error "Lead endpoint ended")))
                  (_ (rata-agent-api--owned-child context id))
                  (buffer (plist-get record :buffer))
                  (state (plist-get (rata-agent-center--entry buffer) :state)))
             (unless rata-agent-api-enabled (user-error "Emacs tools disabled"))
             (when (and (plist-get record :session-id) (memq state '(ready done)))
               (with-current-buffer buffer
                 (require 'agent-shell-prompt-queue)
                 (unless (shell-maker-busy)
                   ;; Upstream preserves drafts only in persistent-prompt mode.
                   ;; Wait for the operator to clear a draft in legacy mode.
                   (when (or (bound-and-true-p agent-shell-persistent-prompt-enabled)
                             (not (agent-shell--prompt-input)))
                     (let ((pending (plist-get record :pending)))
                       ;; Consume before arbitrary hooks/submission: errors cannot
                       ;; duplicate a potentially paid request on another render.
                       (setf (plist-get record :pending) nil)
                       (dolist (prompt pending)
                         (agent-shell--prompt-queue-enqueue :prompt prompt))
                       (agent-shell-prompt-queue-resume)))))))
         (error
          (setf (plist-get record :pending) nil)
          (message "Helper %s message delivery stopped: %s" id (error-message-string err))))))
   rata-agent-api--children))

(defun rata-agent-api--cancel-messages ()
  "Cancel locally pending messages when tracking is disabled."
  (maphash (lambda (id record)
             (when (plist-get record :pending)
               (setf (plist-get record :pending) nil)
               (message "Helper %s pending messages cancelled: tracking disabled" id)))
           rata-agent-api--children))

(add-hook 'rata-agent-render-functions #'rata-agent-api--drain-messages)
(add-hook 'rata-agent-center-disabled-hook #'rata-agent-api--cancel-messages)

(defun rata-agent-api--spend-tool-specs (context)
  "Explicit spend tools with CONTEXT captured outside client arguments."
  (list
   (list (lambda (task prompt &optional worktree)
           "Start a helper after operator confirmation; can spend money.
MCP Parameters:
  task - short task title, maximum 200 characters
  prompt - helper instructions, maximum 50000 characters
  worktree - create a clean lead-branch worktree (default false)"
           (rata-agent-api--invoke context #'rata-agent-api-agent-spawn task prompt worktree))
         :id "agent_spawn" :description "Start a confirmed helper (spends money)" :read-only nil
         :param-schemas '(("task" (type . "string") (maxLength . 200))
                          ("prompt" (type . "string") (maxLength . 50000))
                          ("worktree" (type . "boolean"))))
   (list (lambda (id prompt)
           "Send instructions to this lead's helper; can spend money.
MCP Parameters:
  id - owned helper ID from agents_list
  prompt - helper instructions, maximum 50000 characters"
           (rata-agent-api--invoke context #'rata-agent-api-agent-send id prompt))
         :id "agent_send" :description "Message an owned helper (spends money)" :read-only nil
         :param-schemas '(("prompt" (type . "string") (maxLength . 50000))))))

(defun rata-agent-api--tool-specs (context)
  "All currently implemented tools, each bound to CONTEXT."
  (append (rata-agent-api--read-tool-specs context) (rata-agent-api--helper-tool-specs context)
          (rata-agent-api--spend-tool-specs context)))

(provide 'rata-agent-api)
