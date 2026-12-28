;;; -*- lexical-binding: t; -*-
;;; init-mcp.el --- Declared MCP servers for interactive agent shells

;; No package or process is loaded here. agent-shell evaluates dynamic values
;; and starts servers when the operator starts a session. Loop shells override
;; this registry buffer-locally, including after their asynchronous handshake.
(require 'cl-lib)
(require 'subr-x)

;; Upstream variable declared before the optional consumer is loaded.
(eval-and-compile (defvar agent-shell-mcp-servers nil))
(declare-function rata-leader "init-evil")
(defcustom rata-mcp-servers nil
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

(defun rata-mcp-status ()
  "Show declared servers and session-scoped Emacs integration without starting it.
Do not evaluate credentials, call providers, or open server connections."
  (interactive)
  (let ((buffer (get-buffer-create "*MCP*")))
    (with-current-buffer buffer
      (let ((inhibit-read-only t))
        (erase-buffer)
        (insert "MCP — new interactive sessions\n\n"
                (format "agent-shell loaded: %s\n" (if (featurep 'agent-shell) "yes" "no"))
                (format "Emacs tools enabled: %s\n"
                        (if (bound-and-true-p rata-agent-api-enabled) "yes" "no"))
                "Emacs transport: owned packages/rata-emacs-mcp (Python stdio + emacsclient)\n"
                "Emacs tools register per interactive agent-shell session.\n"
                "Loop/team sessions retain their buffer-local exclusions.\n"
                "\nDeclared servers (buffer-local exclusions still apply):\n")
        (dolist (entry (and (proper-list-p rata-mcp-servers) rata-mcp-servers))
          (let ((problems (rata-mcp-server-problems entry)))
            (insert (if problems
                        (format "  Invalid entry: %s\n" (string-join problems "; "))
                      (format "  %s [%s]\n" (plist-get entry :name)
                              (or (plist-get entry :type) "stdio"))))))
        (insert "\nTime and Org-roam MCPs are managed outside this repository.\n"
                "Reconnect existing agent sessions after changing MCP configuration.\n")
        (special-mode)))
    (display-buffer buffer)
    buffer))

(with-eval-after-load 'general
  (rata-leader :states '(normal visual)
    "am" '(:ignore t :which-key "MCP")
    "ams" '(rata-mcp-status :which-key "status")))

(provide 'init-mcp)
