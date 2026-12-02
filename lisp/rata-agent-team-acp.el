;;; -*- lexical-binding: t; -*-
;;; rata-agent-team-acp.el --- Harness-specific ACP policies for team roles

;;; Commentary:
;; Separate from claude-loop's singleton state.  The supported adapter source
;; is pinned because tools (availability) and allowedTools (approval) differ.
;; No global permission responder or default session configuration is changed.
;; This is an adapter tool policy, not an operating-system sandbox.

;;; Code:
(require 'cl-lib)
(require 'map)
(require 'rata-agent-team)

(declare-function agent-shell--start "agent-shell")
(declare-function agent-shell-insert "agent-shell")
(declare-function agent-shell-subscribe-to "agent-shell")
(declare-function agent-shell-unsubscribe "agent-shell")
(declare-function agent-shell-interrupt "agent-shell")
(declare-function agent-shell-initialized-p "agent-shell")
(declare-function agent-shell-anthropic-make-claude-code-config "agent-shell-anthropic")
(declare-function agent-shell-openai-make-codex-config "agent-shell-openai")
(declare-function agent-shell-openai-make-codex-client "agent-shell-openai")

(defvar agent-shell-anthropic-claude-acp-command)
(defvar agent-shell-openai-codex-acp-command)
(defvar agent-shell-openai-codex-environment)
(defvar agent-shell-cwd-function)
(defvar agent-shell-mcp-servers)
(defvar agent-shell-permission-responder-function)
(defvar agent-shell--state)
(defvar rata-team-acp--prompt nil)
(defvar-local rata-team-acp--role nil)
(defvar-local rata-team-acp--run-id nil)

(defcustom rata-team-acp-reviewed-source-hashes
  '("e41014b49c5ac096b5e18a89f990ee0ec64452e440666b59dcf4e087f632e370")
  "Reviewed claude-agent-acp dist/acp-agent.js hashes.
The initial entry is adapter 0.73.0.  Recheck tools, strictMcpConfig,
settingSources, disallowedTools and budget forwarding before adding a
new hash.  Unknown versions disable this experiment, never other shells."
  :type '(repeat string) :group 'rata-team)

(defcustom rata-team-codex-command "codex"
  "Native Codex executable used by the owned team policy launcher."
  :type 'string :group 'rata-team)
(defcustom rata-team-codex-reviewed-source-hashes
  '("6b1bb4e7e9caaf4aeca1042ae4aec2dc2433b0b0e4b1614b38a4d41699902aaa")
  "Reviewed codex-acp dist/index.js hashes (initially 2.2.2).
Review CODEX_PATH, CODEX_CONFIG, mode overrides and ACP forwarding on update."
  :type '(repeat string) :group 'rata-team)
(defcustom rata-team-codex-reviewed-binary-hashes
  '("b452ca20f838a8855a88a41050ee4a694033fff4ea3ecdad5633e6e0e8d13f2b")
  "Reviewed native Codex binaries (initially Linux x64 0.169.0).
Revalidate shell/tool, hook, MCP and read-only sandbox enforcement on update."
  :type '(repeat string) :group 'rata-team)

(defun rata-team-acp--reviewed-file-p (file hashes)
  "Whether FILE exists and its literal content hash belongs to HASHES."
  (and file (file-readable-p file)
       (member (with-temp-buffer
                 (insert-file-contents-literally file)
                 (secure-hash 'sha256 (current-buffer))) hashes)))

(defun rata-team-acp--script (name)
  "Owned scripts directory's NAME, relative to this installed library."
  (expand-file-name (concat "scripts/" name)
                    (file-name-directory (directory-file-name
                                          (file-name-directory (locate-library "rata-agent-team-acp"))))))

(defun rata-team-acp-check ()
  "Check the real adapter and installed agent-shell before any task mutation."
  (require 'agent-shell)
  (pcase (rata-team--harness)
    ('claude
     (require 'agent-shell-anthropic)
     (let* ((command agent-shell-anthropic-claude-acp-command)
         (program (and (= (length command) 1) (executable-find (car command))))
         (source (and program (expand-file-name "acp-agent.js"
                                                (file-name-directory (file-truename program))))))
    (unless (and source (file-readable-p source)
                 (member (with-temp-buffer
                           (insert-file-contents-literally source)
                           (secure-hash 'sha256 (current-buffer)))
                         rata-team-acp-reviewed-source-hashes))
      (user-error "Team adapter policy unverified: use a reviewed claude-agent-acp executable without arguments"))))
    ('codex
     (require 'agent-shell-openai)
     (let* ((command agent-shell-openai-codex-acp-command)
            (program (and (= (length command) 1) (executable-find (car command))))
            (source (and program (file-truename program)))
            (binary (executable-find rata-team-codex-command)))
       (unless (and (rata-team-acp--reviewed-file-p source rata-team-codex-reviewed-source-hashes)
                    (rata-team-acp--reviewed-file-p binary rata-team-codex-reviewed-binary-hashes)
                    (file-executable-p (rata-team-acp--script "team-codex-policy.py"))
                    (file-readable-p (rata-team-acp--script "team-file-tools.py"))
                    (executable-find "python3"))
         (user-error "Codex team policy unverified: use reviewed codex-acp/native Codex and installed owned policy scripts"))))
    (_ (user-error "Unsupported team harness")))
  (dolist (function '(agent-shell--start agent-shell-insert agent-shell-subscribe-to
                                         agent-shell-unsubscribe agent-shell-interrupt))
    (unless (fboundp function) (user-error "Team requires agent-shell entry point %s" function))))

(defun rata-team-acp--claude-config (role)
  "Build a fresh ROLE config; no inherited SDK options or MCP servers."
  (let* ((config (copy-tree (agent-shell-anthropic-make-claude-code-config)))
         (tools (if (equal role "reviewer") '("Read" "Glob" "Grep")
                  '("Read" "Glob" "Grep" "Edit" "Write")))
         (model (rata-team--get (if (equal role "reviewer") :reviewer-model :developer-model)))
         (options `((tools . ,(vconcat tools))
                    (allowedTools . ["Read" "Glob" "Grep"])
                    (disallowedTools . ["Bash" "Agent" "Task" "Skill" "WebFetch" "WebSearch" "mcp__*"])
                    (settingSources . [])
                    (strictMcpConfig . t)
                    (mcpServers . ,(make-hash-table :test 'equal))
                    (plugins . [])
                    (agents . ,(make-hash-table :test 'equal))
                    (maxTurns . ,(rata-team--get :max-turns))
                    (maxBudgetUsd . ,(- (rata-team--get :budget) (rata-team--get :cost)))
                    ,@(when model (list (cons 'model model))))))
    (setf (map-elt config :session-meta) `((claudeCode . ((options . ,options)))))
    (setf (map-elt config :mcp-servers) nil)
    ;; Tool availability is restricted independently of permission mode.
    ;; acceptEdits approves developer file tools without any durable rule.
    (setf (map-elt config :default-session-mode-id)
          (lambda () (if (equal role "developer") "acceptEdits" "default")))
    (setf (map-elt config :default-model-id) (lambda () model))
    (setf (map-elt config :buffer-name)
          (format "Team %s %s %s" (plist-get (rata-team--get :issue) :id) role (rata-team--get :id)))
    config))

(defun rata-team-acp--codex-config (role)
  "Build a fresh Codex ROLE using the owned launcher and scoped file tools."
  (let* ((config (copy-tree (agent-shell-openai-make-codex-config)))
         (model (rata-team--get (if (equal role "reviewer") :reviewer-model :developer-model)))
         (environment
          (list (concat "CODEX_PATH=" (rata-team-acp--script "team-codex-policy.py"))
                "CODEX_CONFIG={}" "APP_SERVER_LOGS="
                (concat "INITIAL_AGENT_MODE=" (if (equal role "reviewer") "read-only" "workspace-write"))
                (concat "RATA_TEAM_CODEX_BINARY=" (executable-find rata-team-codex-command))
                (concat "RATA_TEAM_CODEX_ROOT=" (rata-team--get :worktree))
                (concat "RATA_TEAM_CODEX_EVIDENCE=" (rata-team--get :directory))
                (concat "RATA_TEAM_CODEX_ROLE=" role))))
    (setf (map-elt config :client-maker)
          (lambda (buffer)
            ;; Authentication remains upstream and lazy. Discard inherited
            ;; Codex configuration/environment overrides for these owned roles.
            (let ((agent-shell-openai-codex-environment environment))
              (agent-shell-openai-make-codex-client :buffer buffer))))
    (setf (map-elt config :session-meta) nil)
    (setf (map-elt config :mcp-servers) nil)
    (setf (map-elt config :default-config-options) nil)
    (setf (map-elt config :default-session-mode-id) (lambda () nil))
    (setf (map-elt config :default-model-id) (lambda () model))
    (setf (map-elt config :buffer-name)
          (format "Team %s %s Codex %s" (plist-get (rata-team--get :issue) :id) role (rata-team--get :id)))
    config))

(defun rata-team-acp--config (role)
  "Dispatch ROLE configuration through the recorded harness, never fallback."
  (pcase (rata-team--harness)
    ('claude (rata-team-acp--claude-config role))
    ('codex (rata-team-acp--codex-config role))
    (_ (user-error "Unsupported team harness"))))

(defun rata-team-acp--codex-file-write-p (tool-call)
  "Recognize the owned Codex MCP writer in TOOL-CALL.
The pinned adapter reports MCP calls as execute, including file writes.
Its correlated approval contains only the call ID/kind; agent-shell retains
the original raw input on that call.  Never infer permission from kind alone."
  (let* ((input (map-elt tool-call :raw-input))
         (server (map-elt input 'server))
         (arguments (map-elt input 'arguments)))
    (and (eq (rata-team--harness) 'codex)
         (equal (map-elt tool-call :kind) "execute")
         (stringp server)
         (string-match-p "\\`ratatoskr_team_files_[[:xdigit:]]\\{32\\}\\'" server)
         (equal (map-elt input 'tool) "write_file")
         (stringp (map-elt arguments 'path))
         (stringp (map-elt arguments 'text)))))

(defun rata-team-acp--responder (permission)
  "Authorize owned developer file writes once; reject unexpected requests.
Starting a developer authorizes its bounded project file tool.  Approval
never persists a session or global rule, and never applies to a reviewer."
  (if (and (equal rata-team-acp--run-id (rata-team--get :id))
           (eq (current-buffer) rata-team--shell)
           (not rata-team--role-finished))
      (let* ((tool-call (map-elt permission :tool-call))
             (kind (map-elt tool-call :kind))
             (auto-write (and (equal rata-team-acp--role "developer")
                              (equal (rata-team--get :stage) "developing")
                              (rata-team-acp--codex-file-write-p tool-call)))
             (allow (and auto-write
                         (seq-find (lambda (option) (equal (map-elt option :kind) "allow_once"))
                                   (map-elt permission :options))))
             (respond (map-elt permission :respond))
             (reject (seq-find (lambda (option) (equal (map-elt option :kind) "reject_once"))
                               (map-elt permission :options))))
        (cond
         ((and allow respond (map-elt allow :option-id))
          (funcall respond (map-elt allow :option-id))
          t)
         ((and (not auto-write) (equal rata-team-acp--role "developer")
               (member kind '("edit" "delete" "move"))) nil)
         (t
          (when-let* ((id (and reject (map-elt reject :option-id))))
            (when respond (funcall respond id)))
          (rata-team--later (lambda () (error "Unexpected tool permission in restricted team role")))
          t)))
    ;; Detached completed team shells retain their restricted tool list and
    ;; normal interactive permission questions, never automatic approvals.
    nil))

(defun rata-team-acp-detach ()
  "Unsubscribe this attempt without killing its readable transcript."
  (when rata-team--subscription
    (ignore-errors (agent-shell-unsubscribe :subscription rata-team--subscription)))
  (setq rata-team--subscription nil)
  (when (timerp rata-team--role-timer) (cancel-timer rata-team--role-timer)))

(defun rata-team-acp-cancel ()
  "Cancel only the current team's shell and detach its handlers."
  (rata-team-acp-detach)
  (when (and (buffer-live-p rata-team--shell) (not rata-team--role-finished))
    (with-current-buffer rata-team--shell
      (ignore-errors (agent-shell-interrupt t))))
  (setq rata-team--role-finished t))

(defun rata-team-acp--event (role event)
  "Record EVENT and schedule transitions; never run effects in a subscriber."
  (let ((data (map-elt event :data)))
    (pcase (map-elt event :event)
      ((or 'init-session 'init-finished)
       (with-current-buffer rata-team--shell
         (rata-team--put :session-id (map-nested-elt agent-shell--state '(:session :id)))))
      ('prompt-ready
       (unless (or rata-team--role-sent rata-team--role-finished)
         (setq rata-team--role-sent t)
         (rata-team--later
          (lambda ()
            (rata-team--put :paid-in-flight t)
            (rata-team--save "submit-intent")
            (agent-shell-insert :text rata-team-acp--prompt :submit t :no-focus t
                                :shell-buffer rata-team--shell)))))
      ('agent-message-chunk
       (when-let* ((chunk (map-elt data :text-chunk)))
         (setq rata-team--role-text (concat rata-team--role-text chunk))
         (when (> (length rata-team--role-text) rata-team-evidence-limit)
           (rata-team--later (lambda () (error "Role response exceeds size limit"))))))
      ('input-submitted
       (unless (equal (map-elt data :prompt) rata-team-acp--prompt)
         (rata-team--later (lambda () (error "Manual role submission invalidated pipeline ownership; take over or request fixes")))))
      ((or 'turn-complete 'error 'clean-up)
       (unless rata-team--role-finished
         (setq rata-team--role-finished t)
         (when (timerp rata-team--role-timer) (cancel-timer rata-team--role-timer))
         (let ((text rata-team--role-text)
               (cost (map-nested-elt data '(:usage :cost-amount)))
               (success (and (eq (map-elt event :event) 'turn-complete)
                             (equal (map-elt data :stop-reason) "end_turn"))))
           (rata-team--later
            (lambda ()
              (rata-team-acp-detach)
              (unless success (error "Team role ended without a successful turn: %S" event))
              (rata-team--role-complete role text cost)))))))))

(defun rata-team-acp-start (role prompt)
  "Open ROLE without selecting a window, then submit PROMPT when ready."
  (rata-team-acp-check)
  (rata-team-acp-detach)
  (setq rata-team--role-text "" rata-team--role-sent nil
        rata-team--role-finished nil rata-team-acp--prompt prompt)
  (let* ((root (file-name-as-directory (rata-team--get :worktree)))
         (default-directory root)
         (agent-shell-cwd-function (lambda () root))
         (agent-shell-mcp-servers nil)
         (buffer (agent-shell--start :config (rata-team-acp--config role)
                                     :no-focus t :new-session t :session-strategy 'new))
         (id (rata-team--get :id)) (epoch (rata-team--get :epoch)))
    (setq rata-team--shell buffer)
    (with-current-buffer buffer
      ;; session/new is asynchronous, so a dynamic let alone is insufficient.
      (setq-local agent-shell-cwd-function (lambda () root)
                  agent-shell-mcp-servers nil
                  agent-shell-permission-responder-function #'rata-team-acp--responder
                  rata-team-acp--role role rata-team-acp--run-id id))
    (rata-team--put (if (equal role "reviewer") :reviewer-buffer :developer-buffer) (buffer-name buffer))
    (rata-team--save "role-created")
    (setq rata-team--subscription
          (agent-shell-subscribe-to
           :shell-buffer buffer
           :on-event (lambda (event)
                       (when (rata-team--current-p id epoch)
                         (condition-case err (rata-team-acp--event role event)
                           (error (let ((reason (error-message-string err)))
                                    (rata-team--later (lambda () (error "%s" reason))))))))))
    (setq rata-team--role-timer
          (run-at-time (rata-team--get :stage-timeout) nil
                       (lambda () (when (rata-team--current-p id epoch)
                                    (rata-team--fail "Role time limit reached")))))
    (when (agent-shell-initialized-p :shell-buffer buffer)
      (rata-team-acp--event role '((:event . prompt-ready))))))

(provide 'rata-agent-team-acp)
;;; rata-agent-team-acp.el ends here
