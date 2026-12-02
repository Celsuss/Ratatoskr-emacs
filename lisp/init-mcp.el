;;; -*- lexical-binding: t; -*-
;;; init-mcp.el --- Declared MCP servers for interactive agent shells

;; No package or process is loaded here. agent-shell evaluates dynamic values
;; and starts servers when the operator starts a session. Loop shells override
;; this registry buffer-locally, including after their asynchronous handshake.
(require 'cl-lib)
(require 'json)
(require 'subr-x)

;; Upstream variable declared before the optional consumer is loaded.
(eval-and-compile (defvar agent-shell-mcp-servers nil))
(declare-function rata-leader "init-evil")
(declare-function project-current "project")
(declare-function project-root "project")
(declare-function projectile-project-root "projectile")

(defcustom rata-mcp-servers
  '((:name "time" :command "uvx" :args ("mcp-server-time") :targets (agent-shell)))
  "MCP registry, consumed only when an interactive session starts.
Each entry has :name, :targets (agent-shell; gptel is reserved), and either
:command/:args/:env or :url/:type (http or sse). Environment values may be
strings or lambdas over `rata-auth-get', evaluated by agent-shell at session
start, never here. Machine-specific definitions belong in local.el; no tokens."
  :type 'sexp :group 'convenience)

(defvar rata-mcp--warnings (make-hash-table :test #'equal)
  "Problems already reported, without environment values or secrets.")

(defvar rata-mcp-server-functions nil
  "Session-time providers returning additional registry entries.
Called only while an interactive shell builds MCP config. No provider is
called at startup or for a buffer with its own MCP setting (including nil).")

(defcustom rata-mcp-org-roam-command
  '("uvx" "--from" "git+https://github.com/aserranoni/org-roam-mcp"
    "--with" "mcp>=1,<2" "python" "-m" "org_roam_mcp.server")
  "Executable and arguments for the SQLite-backed org-roam MCP bridge.
Select its Git source explicitly: the PyPI package with the same name is
an unrelated Emacs-API server. Keep the compatible SDK major version and
run the module: upstream's console entry point does not await async main.
Nothing is downloaded during registration."
  :type '(repeat string) :group 'rata)

(defcustom rata-mcp-org-roam-enabled t
  "Whether interactive agent shells may register the org-roam MCP bridge."
  :type 'boolean :group 'rata)

(defcustom rata-mcp-org-roam-db-path nil
  "Bridge database path, or nil for org-roam.db inside rata-org-roam-dir.
Relative paths resolve against the note directory. Constructors never
open notes or a database."
  :type '(choice (const nil) file) :group 'rata)

(eval-when-compile (defvar rata-org-roam-dir))

(defun rata-mcp-org-roam-env (&optional roam-dir db-path)
  "ACP environment from ROAM-DIR and DB-PATH, or configured defaults.
Normalize path text without inspecting the filesystem. Refuse TRAMP paths
because the stdio server runs locally."
  (let* ((directory (or roam-dir (and (boundp 'rata-org-roam-dir) rata-org-roam-dir)))
         (database (or db-path rata-mcp-org-roam-db-path)))
    (unless (and (stringp directory) (not (string-blank-p directory))
                 (not (file-remote-p directory)))
      (user-error "Org-roam MCP needs a local rata-org-roam-dir"))
    (when (and database (or (not (stringp database)) (string-blank-p database)
                            (file-remote-p database)))
      (user-error "Org-roam MCP database must be a local path"))
    (setq directory (file-name-as-directory (expand-file-name directory)))
    `(((name . "ORG_ROAM_DIR") (value . ,directory))
      ((name . "ORG_ROAM_DB_PATH")
       (value . ,(expand-file-name (or database "org-roam.db") directory))))))

(defun rata-mcp-org-roam-server-spec (&optional roam-dir db-path command)
  "Pure ACP stdio spec from ROAM-DIR, DB-PATH and COMMAND, or defaults.
No executable probing, server start, file access or registration happens."
  (let ((command (or command rata-mcp-org-roam-command)))
    (unless (and (proper-list-p command) (consp command)
                 (rata-mcp--text-p (car command)) (cl-every #'stringp (cdr command)))
      (user-error "Org-roam MCP command must be executable text and string arguments"))
    (rata-mcp-acp-spec
     (list :name "org-roam" :command (car command) :args (cdr command)
           :targets '(agent-shell)
           :env (mapcar (lambda (pair) (cons (alist-get 'name pair) (alist-get 'value pair)))
                        (rata-mcp-org-roam-env roam-dir db-path))))))

(defun rata-mcp-claude-code-config (&optional roam-dir db-path command)
  "Pure standalone Claude config from ROAM-DIR, DB-PATH and COMMAND.
Return data suitable for json-encode; export is a separate action."
  (let ((spec (rata-mcp-org-roam-server-spec roam-dir db-path command)))
    `((mcpServers . (("org-roam" . ((command . ,(alist-get 'command spec))
                                   (args . ,(alist-get 'args spec))
                                   (env . ,(mapcar (lambda (pair)
                                                    (cons (alist-get 'name pair) (alist-get 'value pair)))
                                                  (alist-get 'env spec))))))))))

(defun rata-mcp--text-p (value)
  "Whether VALUE is a nonblank string."
  (and (stringp value) (not (string-blank-p value))))

(defun rata-mcp--dynamic-p (value)
  "Whether VALUE is an anonymous function that upstream evaluates lazily."
  (and (not (symbolp value)) (functionp value)))

(defun rata-mcp-server-problems (entry)
  "Return field-level faults in ENTRY without evaluating dynamic values."
  (if (not (and (proper-list-p entry) (cl-evenp (length entry))
                (cl-loop for (key _value) on entry by #'cddr always (keywordp key))))
      '("entry must be a property list")
    (let ((command (plist-get entry :command)) (url (plist-get entry :url)) faults)
      (unless (rata-mcp--text-p (plist-get entry :name)) (push "name must be nonblank text" faults))
      (unless (and (proper-list-p (plist-get entry :targets))
                   (cl-every (lambda (target) (memq target '(agent-shell gptel)))
                             (plist-get entry :targets)))
        (push "targets must name agent-shell or reserved gptel" faults))
      (if url
          (progn
            (when (or command (plist-member entry :args) (plist-member entry :env))
              (push "URL and stdio fields cannot be combined" faults))
            (unless (and (stringp url) (string-match-p "\\`https?://[^[:space:]]+\\'" url))
              (push "url must use http or https" faults))
            (unless (memq (plist-get entry :type) '(http sse))
              (push "URL type must be http or sse" faults)))
        (unless (rata-mcp--text-p command) (push "command must be nonblank text" faults))
        (when (plist-member entry :type) (push "stdio entries cannot set type" faults))
        (unless (and (proper-list-p (plist-get entry :args))
                     (cl-every #'stringp (plist-get entry :args)))
          (push "args must be a list of strings" faults))
        (unless (and (proper-list-p (plist-get entry :env))
                     (cl-every (lambda (pair)
                                 (and (consp pair) (rata-mcp--text-p (car pair))
                                      (or (stringp (cdr pair)) (rata-mcp--dynamic-p (cdr pair)))))
                               (plist-get entry :env)))
          (push "env must pair names with text or anonymous functions" faults)))
      (nreverse faults))))

(defun rata-mcp-acp-spec (entry)
  "Construct an ACP server from ENTRY, without probing or evaluating secrets."
  (when-let* ((problems (rata-mcp-server-problems entry)))
    (user-error "MCP %s: %s" (and (listp entry) (plist-get entry :name))
                (string-join problems "; ")))
  (if (plist-get entry :url)
      `((name . ,(plist-get entry :name))
        (type . ,(symbol-name (plist-get entry :type)))
        (url . ,(plist-get entry :url)) (headers . []))
    `((name . ,(plist-get entry :name)) (command . ,(plist-get entry :command))
      (args . ,(vconcat (plist-get entry :args)))
      ;; Upstream traverses cons cells when evaluating lambdas, then turns
      ;; collections into JSON arrays. A vector here would hide lazy secrets.
      (env . ,(or (mapcar (lambda (pair) `((name . ,(car pair)) (value . ,(cdr pair))))
                          (plist-get entry :env)) [])))))

(defun rata-mcp--warn (name problem &optional invalid)
  "Report NAME's PROBLEM once, without printing its configuration."
  (let ((key (list name problem)))
    (unless (gethash key rata-mcp--warnings)
      (puthash key t rata-mcp--warnings)
      (display-warning 'init-mcp
                       (format (if invalid "Invalid MCP registry entry %s: %s" "MCP %s: %s")
                               name problem) :warning))))

(defun rata-mcp-org-roam-available-p (&optional command)
  "Whether COMMAND's executable is available, warning once when it is not.
Only probe PATH. Never open notes, inspect a database or start a server."
  (let ((command (or command rata-mcp-org-roam-command)))
    (cond
     ((not (and (proper-list-p command) (consp command)
                (rata-mcp--text-p (car command)) (cl-every #'stringp (cdr command))))
      (rata-mcp--warn "org-roam" "command must be executable text and string arguments" t)
      nil)
     ((executable-find (car command)) t)
     (t (rata-mcp--warn "org-roam" (format "executable missing: %s; server disabled" (car command)))
        nil))))

(defun rata-mcp-register-agent-shell ()
  "Publish valid available registry entries without loading agent-shell.
Missing commands disable only their own server. Repeated calls replace the
registry deterministically, avoiding duplicate registrations. No server starts."
  (let (specs seen)
    (unless (proper-list-p rata-mcp-servers)
      (rata-mcp--warn "registry" "expected a list of server entries" t))
    (dolist (entry (and (proper-list-p rata-mcp-servers) rata-mcp-servers))
      (let* ((faults (rata-mcp-server-problems entry))
             (name (and (listp entry) (plist-get entry :name))))
        (cond
         (faults (rata-mcp--warn name (string-join faults "; ") t))
         ((member name seen) (rata-mcp--warn name "duplicate server name" t))
         (t
          (push name seen)
          (when (memq 'agent-shell (plist-get entry :targets))
            (if (and (plist-get entry :command)
                     (not (executable-find (plist-get entry :command))))
                (rata-mcp--warn name (format "executable missing: %s; server disabled" (plist-get entry :command)))
              (push (rata-mcp-acp-spec entry) specs)))))))
    ;; The bridge is derived only once its optional consumer is loaded. The
    ;; explicit registry wins on a name clash, including reserved targets.
    (when (and (featurep 'agent-shell) rata-mcp-org-roam-enabled
               (not (member "org-roam" seen)) (rata-mcp-org-roam-available-p))
      (condition-case err
          (push (rata-mcp-org-roam-server-spec) specs)
        (error (rata-mcp--warn "org-roam" (error-message-string err) t))))
    (setq-default agent-shell-mcp-servers (nreverse specs))))

;; Set the declared default without requiring the optional consumer. Reapply
;; when it loads, after its defcustom has been evaluated. Loop-local nil wins.
(rata-mcp-register-agent-shell)
(defun rata-mcp--refresh-session (&rest _)
  "Refresh session-specific providers before upstream builds its wire config."
  (when (and (not noninteractive) rata-mcp-server-functions
             (derived-mode-p 'agent-shell-mode)
             (not (local-variable-p 'agent-shell-mcp-servers)))
    (let (extra)
      (when (proper-list-p rata-mcp-servers)
        (dolist (provider rata-mcp-server-functions)
          (condition-case err
              (let ((entries (funcall provider)))
                (unless (proper-list-p entries) (error "provider must return a list of entries"))
                (setq extra (append extra entries)))
            (error (rata-mcp--warn (if (symbolp provider) provider "provider")
                                  (error-message-string err))))))
      (let ((rata-mcp-servers (if (proper-list-p rata-mcp-servers)
                                 (append rata-mcp-servers extra) rata-mcp-servers)))
        (rata-mcp-register-agent-shell)))))

(with-eval-after-load 'agent-shell
  (rata-mcp-register-agent-shell)
  (advice-add 'agent-shell--mcp-servers :before #'rata-mcp--refresh-session))

(defun rata-mcp--project-root ()
  "Current project root, without guessing a destination outside a project."
  (require 'project)
  (or (and (featurep 'projectile) (ignore-errors (projectile-project-root)))
      (when-let* ((project (project-current nil))) (project-root project))
      (user-error "Choose a project buffer before exporting MCP config")))

(defun rata-mcp--json-object (parent key)
  "Return PARENT's object at KEY, creating it only when absent."
  (let ((value (gethash key parent :rata-absent)))
    (cond ((eq value :rata-absent)
           (let ((object (make-hash-table :test #'equal)))
             (puthash key object parent) object))
          ((hash-table-p value) value)
          (t (user-error ".mcp.json %s must be a JSON object" key)))))

(defun rata-mcp-write-project-mcp-json (&optional directory)
  "Generate or update org-roam in DIRECTORY's .mcp.json, defaulting to project.
Preserve unrelated servers, settings and environment entries. Refuse invalid
JSON, symbolic links and unsaved visiting buffers; replace the file atomically.
No server starts, package installs, note reads or credential resolution occur."
  (interactive)
  (let* ((directory (file-name-as-directory (expand-file-name (or directory (rata-mcp--project-root)))))
         (file (expand-file-name ".mcp.json" directory))
         (visiting (get-file-buffer file)) temporary)
    (unless (and (not (file-remote-p directory)) (file-directory-p directory))
      (user-error "MCP export needs an existing local project directory"))
    (when (file-symlink-p file) (user-error "Refusing to replace a symbolic-link .mcp.json"))
    (when (and visiting (buffer-modified-p visiting))
      (user-error "Save or discard the .mcp.json buffer's edits before exporting"))
    (let* ((document (if (file-exists-p file)
                         (condition-case nil
                             (with-temp-buffer
                               (insert-file-contents file)
                               (json-parse-buffer :object-type 'hash-table :null-object :null :false-object :false))
                           (error (user-error "Existing .mcp.json cannot be read as JSON")))
                       (make-hash-table :test #'equal)))
           (desired (json-parse-string (json-encode (rata-mcp-claude-code-config)) :object-type 'hash-table)))
      (unless (hash-table-p document) (user-error ".mcp.json must contain a JSON object"))
      (let* ((servers (rata-mcp--json-object document "mcpServers"))
             (bridge (rata-mcp--json-object servers "org-roam"))
             (environment (rata-mcp--json-object bridge "env"))
             (new (gethash "org-roam" (gethash "mcpServers" desired))))
        ;; Managed transport is stdio. Retain other server options and env.
        (dolist (key '("type" "url" "headers")) (remhash key bridge))
        (dolist (key '("command" "args")) (puthash key (gethash key new) bridge))
        (maphash (lambda (key value) (puthash key value environment)) (gethash "env" new)))
      (unwind-protect
          (progn
            (setq temporary (make-temp-file (expand-file-name ".mcp.json.tmp-" directory)))
            (with-temp-buffer
              (insert (json-serialize document :null-object :null :false-object :false))
              (json-pretty-print-buffer)
              (goto-char (point-max)) (insert "\n")
              (let ((coding-system-for-write 'utf-8-unix))
                (write-region (point-min) (point-max) temporary nil 'silent)))
            (set-file-modes temporary (or (file-modes file) #o600))
            (rename-file temporary file t)
            (setq temporary nil))
        (when (and temporary (file-exists-p temporary)) (delete-file temporary)))
      (when visiting (with-current-buffer visiting (revert-buffer t t t)))
      (message "Org-roam MCP config written: %s" file)
      file)))

(defun rata-mcp-status ()
  "Show executable, bridge paths, database presence and global registration.
Only this explicit status command probes note/database paths; it reads no
contents, evaluates no credential lambdas and starts no server."
  (interactive)
  (let* (problem
         (spec (condition-case err (rata-mcp-org-roam-server-spec)
                 (error (setq problem (error-message-string err)) nil)))
         (environment (alist-get 'env spec))
         (notes (alist-get 'value (car environment)))
         (database (alist-get 'value (cadr environment)))
         (binary (and spec (executable-find (alist-get 'command spec))))
         (registered (seq-some (lambda (server) (equal (alist-get 'name server) "org-roam"))
                               (default-value 'agent-shell-mcp-servers)))
         (buffer (get-buffer-create "*MCP*")))
    (with-current-buffer buffer
      (let ((inhibit-read-only t))
        (erase-buffer)
        (insert "MCP — new interactive sessions\n\n"
                (format "agent-shell loaded: %s\n" (if (featurep 'agent-shell) "yes" "no"))
                (format "Org-roam enabled: %s\n" (if rata-mcp-org-roam-enabled "yes" "no"))
                (format "Command: %s\n" (or (alist-get 'command spec) "invalid"))
                (format "Executable: %s\n" (or binary "missing"))
                (format "Notes: %s [%s]\n" (or notes "invalid")
                        (if (and notes (file-directory-p notes)) "present" "missing"))
                (format "Database: %s [%s]\n" (or database "invalid")
                        (if (and database (file-exists-p database)) "present" "missing"))
                (format "Org-roam registered: %s\n" (if registered "yes" "no")))
        (when problem (insert "Configuration problem: " problem "\n"))
        (insert "\nGlobal registry (buffer-local exclusions still apply):\n")
        (dolist (server (default-value 'agent-shell-mcp-servers))
          (insert (format "  %s [%s]\n" (alist-get 'name server)
                          (or (alist-get 'type server) "stdio"))))
        (insert "\nSPC a m t toggles the bridge for new sessions.\n")
        (special-mode)))
    (display-buffer buffer)
    buffer))

(defun rata-mcp-toggle-org-roam ()
  "Toggle the org-roam bridge for new interactive sessions, without starting it."
  (interactive)
  (setq rata-mcp-org-roam-enabled (not rata-mcp-org-roam-enabled))
  (rata-mcp-register-agent-shell)
  (message "Org-roam MCP %s for new sessions" (if rata-mcp-org-roam-enabled "enabled" "disabled")))

(with-eval-after-load 'general
  (rata-leader :states '(normal visual)
    "am" '(:ignore t :which-key "MCP")
    "ams" '(rata-mcp-status :which-key "status")
    "amg" '(rata-mcp-write-project-mcp-json :which-key "export project config")
    "amt" '(rata-mcp-toggle-org-roam :which-key "toggle org-roam")))

(provide 'init-mcp)
