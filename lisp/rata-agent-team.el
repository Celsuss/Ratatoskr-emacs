;;; -*- lexical-binding: t; -*-
;;; rata-agent-team.el --- One explicitly dispatched engineering task

;;; Commentary:
;; Beads owns issue state; this library owns a single pipeline's execution.
;; Process callbacks schedule top-level work.  Every asynchronous continuation
;; carries a run id and epoch, including cancellation and timeout callbacks.
;; Run files contain JSON data, never executable Lisp.  See the experiment plan.

;;; Code:
(require 'cl-lib)
(require 'json)
(require 'subr-x)
(require 'button)
(require 'init-agent-worktree)

(declare-function rata-team-acp-check "rata-agent-team-acp")
(declare-function rata-team-acp-start "rata-agent-team-acp")
(declare-function rata-team-acp-cancel "rata-agent-team-acp")
(declare-function rata-team-acp-detach "rata-agent-team-acp")
(declare-function magit-status "magit-status")

(defgroup rata-team nil "Experimental engineering task pipeline." :group 'tools)
(defcustom rata-team-harness 'codex
  "Default harness offered by interactive dispatch; each run records its choice."
  :type '(choice (const codex) (const claude)) :group 'rata-team)
(defcustom rata-team-bd-command "bd"
  "Beads executable.  Resolved only when the experiment is invoked."
  :type 'string :group 'rata-team)
(defcustom rata-team-verify-commands '(("just" "test"))
  "Verification argument lists, run without a shell in the task worktree.
Set explicitly for each project before dispatch.  Never accept commands
from issue text or untrusted file-local variables."
  :type '(repeat (repeat string)) :group 'rata-team)
(defcustom rata-team-stage-timeout 900
  "Maximum seconds for a role turn or one verification command."
  :type 'natnum :group 'rata-team)
(defcustom rata-team-run-timeout 3600
  "Maximum wall seconds including permission waits and pauses."
  :type 'natnum :group 'rata-team)
(defcustom rata-team-budget-usd 2.0
  "Maximum combined reported role cost; each new session gets the remainder.
The adapter enforces its session cap.  Missing cost makes further paid
calls require an explicit continuation with cost shown as unknown."
  :type 'number :group 'rata-team)
(defcustom rata-team-max-turns 15
  "Adapter turn cap for each role session."
  :type 'natnum :group 'rata-team)
(defcustom rata-team-developer-model nil
  "Optional developer model; nil uses the adapter default."
  :type '(choice (const nil) string) :group 'rata-team)
(defcustom rata-team-reviewer-model nil
  "Optional independent reviewer model."
  :type '(choice (const nil) string) :group 'rata-team)
(defcustom rata-team-evidence-limit (* 16 1024 1024)
  "Maximum bytes in a frozen result, including untracked files."
  :type 'natnum :group 'rata-team)

(defvar rata-team--run nil "Serializable current run, including its preview.")
(defvar rata-team--process nil)
(defvar rata-team--process-timer nil)
(defvar rata-team--deadline-timer nil)
(defvar rata-team--role-timer nil)
(defvar rata-team--shell nil)
(defvar rata-team--subscription nil)
(defvar rata-team--role-text "")
(defvar rata-team--role-sent nil)
(defvar rata-team--role-finished nil)
(defvar rata-team--pending nil "Continuation held by a user pause.")
(defvar rata-team--verify-pending nil)
(defvar rata-team--verify-baseline nil)

(defun rata-team--harness ()
  "Recorded run harness. Older saved runs used Claude exclusively."
  (pcase (rata-team--get :harness)
    ((or 'codex "codex") 'codex)
    ((or 'claude "claude" 'nil) 'claude)
    (_ (user-error "Unsupported saved team harness"))))

(defun rata-team--read-harness ()
  "Choose an explicitly supported harness without loading an adapter."
  (intern (completing-read "Team harness: " '("codex" "claude") nil t nil nil
                           (symbol-name rata-team-harness))))

(defun rata-team-select-harness ()
  "Change the displayed preview's harness; never change an active run."
  (interactive)
  (unless (equal (rata-team--get :stage) "preview")
    (user-error "Choose a harness in a task preview; stop/release an active run first"))
  (let ((harness (rata-team--read-harness)))
    (rata-team--put :harness (symbol-name harness))
    (setq rata-team-harness harness))
  (rata-team-status))

(defun rata-team--get (key) (plist-get rata-team--run key))
(defun rata-team--put (key value)
  (setq rata-team--run (plist-put rata-team--run key value)))

(defun rata-team--json (text)
  "Parse TEXT as inert data with consistent keyword keys."
  (json-parse-string text :object-type 'plist :array-type 'list
                     :null-object nil :false-object nil))

(defun rata-team--encode (value)
  "Encode keyword objects and list arrays without json.el's alist ambiguity."
  (cl-labels ((normalize
                (item)
                (cond
                 ((and (consp item) (keywordp (car item)))
                  (cl-loop for (key val) on item by #'cddr
                           append (list key (normalize val))))
                 ((consp item) (vconcat (mapcar #'normalize item)))
                 ((vectorp item) (vconcat (mapcar #'normalize item)))
                 (t item))))
    (json-encode (normalize value))))

(defun rata-team--issue-fingerprint (issue)
  "Hash task requirements, excluding ownership and volatile timestamps."
  (secure-hash 'sha256
               (rata-team--encode
                (cl-loop for key in '(:id :title :description :design
                                          :acceptance_criteria :dependencies :labels)
                         append (list key (plist-get issue key))))))

(defun rata-team--eligible-p (issue)
  "Non-nil if ready ISSUE is explicitly eligible for the experiment."
  (and (stringp (plist-get issue :id))
       (member "team-experiment" (plist-get issue :labels))
       (equal (plist-get issue :status) "open")
       (member (plist-get issue :issue_type) '("task" "bug" "feature"))
       (not (plist-get issue :defer_until))
       (or (null (plist-get issue :assignee))
           (equal (plist-get issue :assignee) ""))
       (stringp (plist-get issue :acceptance_criteria))
       (not (string-empty-p (string-trim (plist-get issue :acceptance_criteria))))))

(defun rata-team--select (issues &optional id)
  "Select the first eligible ready task in ISSUES, optionally restricted to ID."
  (car (sort (cl-remove-if-not
              (lambda (issue) (and (rata-team--eligible-p issue)
                                   (or (null id) (equal id (plist-get issue :id)))))
              (copy-sequence issues))
             (lambda (a b)
               (let ((pa (or (plist-get a :priority) 4))
                     (pb (or (plist-get b :priority) 4)))
                 (if (/= pa pb) (< pa pb)
                   (string-lessp (concat (plist-get a :created_at) (plist-get a :id))
                                 (concat (plist-get b :created_at) (plist-get b :id)))))))))

(defun rata-team--next-state (state event)
  "Pure pipeline transition for STATE and EVENT; refuse invalid transitions."
  (or (cdr (assoc (cons state event)
                  '((("preview" . start) . "claiming")
                    (("claiming" . claimed) . "preparing")
                    (("preparing" . prepared) . "baseline")
                    (("baseline" . verified) . "developing")
                    (("developing" . completed) . "verifying")
                    (("verifying" . verified) . "reviewing")
                    (("reviewing" . completed) . "awaiting-human")
                    (("awaiting-human" . repair) . "developing")
                    (("awaiting-human" . accept) . "accepted"))))
      (error "Invalid team transition %s / %s" state event)))

(defun rata-team--current-p (id epoch)
  (and (equal id (rata-team--get :id))
       (equal epoch (rata-team--get :epoch))))

(defun rata-team--later (function)
  "Schedule guarded FUNCTION outside callbacks; respect an operator pause."
  (let ((id (rata-team--get :id)) (epoch (rata-team--get :epoch)))
    (run-at-time
     0 nil
     (lambda ()
       (when (rata-team--current-p id epoch)
         (condition-case err
             (if (rata-team--get :paused)
                 (setq rata-team--pending function)
               (funcall function))
           (error (rata-team--fail (error-message-string err)))))))))

(defun rata-team--write-json (path data)
  "Atomically replace PATH with JSON DATA in the same directory."
  (let ((tmp (make-temp-file (concat path ".tmp-"))))
    (unwind-protect
        (progn (with-temp-file tmp (insert (rata-team--encode data) "\n"))
               (set-file-modes tmp #o600)
               (rename-file tmp path t))
      (when (file-exists-p tmp) (delete-file tmp)))))

(defun rata-team--save (&optional event)
  "Persist current state and EVENT before subsequent side effects."
  (when-let* ((dir (rata-team--get :directory)))
    (rata-team--write-json (expand-file-name "run.json" dir) rata-team--run)
    (let ((coding-system-for-write 'utf-8-unix))
      (write-region (concat (rata-team--encode
                             (list :time (float-time) :stage (rata-team--get :stage)
                                   :event (or event "state"))) "\n")
                    nil (expand-file-name "journal.jsonl" dir) t 'silent))))

(defun rata-team--transition (event)
  (rata-team--put :stage (rata-team--next-state (rata-team--get :stage) event))
  (rata-team--save (symbol-name event)))

(defun rata-team--fail (reason)
  "Halt visibly, preserving ownership and every artifact."
  (let ((preview-only (and (equal (rata-team--get :stage) "preview")
                           (not (rata-team--get :directory)))))
    (rata-team--put :stage (if preview-only "preview" "failed")))
  (rata-team--put :epoch (1+ (or (rata-team--get :epoch) 0)))
  (rata-team--put :paused nil)
  (rata-team--put :error reason)
  (rata-team--cancel)
  (condition-case err (rata-team--save "failed")
    (error (message "Team journal unavailable: %s" (error-message-string err))))
  (message "Team halted: %s (M-x rata-team-status)" reason))

(defun rata-team--exec (directory command continuation &optional seconds)
  "Run argument list COMMAND asynchronously in DIRECTORY.
CONTINUATION receives (EXIT OUTPUT).  Timeout is an uncertain outcome,
especially for Beads writes; callers must reconcile rather than retry."
  (when (process-live-p rata-team--process) (error "Team process already active"))
  (let* ((default-directory (file-name-as-directory directory))
         (buffer (generate-new-buffer " *team-process*"))
         (id (rata-team--get :id)) (epoch (rata-team--get :epoch))
         (done nil) (timed-out nil) process timer)
    (condition-case err
        (setq process
              (make-process
               :name "rata-team" :buffer buffer :command command
               :connection-type 'pipe :noquery t
               :sentinel
               (lambda (proc _event)
                 (when (and (not done) (memq (process-status proc) '(exit signal)))
                   (setq done t)
                   (when (timerp timer) (cancel-timer timer))
                   (let ((code (if timed-out 124 (process-exit-status proc)))
                         (output (with-current-buffer buffer (buffer-string))))
                     (kill-buffer buffer)
                     (when (rata-team--current-p id epoch)
                       (setq rata-team--process nil rata-team--process-timer nil)
                       (rata-team--later (lambda () (funcall continuation code output)))))))))
      (error (kill-buffer buffer) (signal (car err) (cdr err))))
    (setq timer (run-at-time
                 (or seconds rata-team-stage-timeout) nil
                 (lambda ()
                   (when (and (not done) (process-live-p process))
                     (setq timed-out t)
                     (delete-process process)))))
    (setq rata-team--process process rata-team--process-timer timer)))

(defun rata-team--bd (args callback &optional write)
  "Call Beads ARGS using the captured workspace; WRITE enables mutations."
  (rata-team--exec
   (rata-team--get :root)
   (append (list rata-team-bd-command "--sandbox" "--json")
           ;; Pin the CLI-resolved database, so a redirect edited after
           ;; preview cannot send a write to a different workspace.
           (when (rata-team--get :database-path)
             (list "--db" (rata-team--get :database-path)))
           (unless write '("--readonly"))
           (when write (list "--actor" (rata-team--get :actor))) args)
   (lambda (code output)
     (unless (zerop code)
       (error "bd %s: exit %s; outcome may need reconciliation: %s"
              (car args) code output))
     (funcall callback (rata-team--json output))) 30))

(defun rata-team--git (dir &rest arguments)
  "Return unmodified Git output; never pass arguments through a shell."
  (with-temp-buffer
    (let ((default-directory (file-name-as-directory dir))
          (coding-system-for-read 'no-conversion))
      (unless (zerop (apply #'process-file "git" nil (list t nil) nil arguments))
        (error "git %s failed: %s" (car arguments) (buffer-string)))
      (buffer-string))))

(defun rata-team--clean-source (root)
  "Return ROOT's branch after refusing detached or dirty source trees."
  (unless (string-empty-p (rata-team--git root "status" "--porcelain"))
    (user-error "Commit or stash source changes first; worktrees start at committed code"))
  (string-trim (rata-team--git root "symbolic-ref" "--short" "HEAD")))

;;;###autoload
(defun rata-team-dispatch (&optional issue-id harness)
  "Preview one eligible task in this project, optionally ISSUE-ID.
Only `rata-team-start' claims the task or starts paid work."
  (interactive (list (when current-prefix-arg (read-string "Beads task ID: "))
                     (rata-team--read-harness)))
  (setq harness (or harness rata-team-harness))
  (unless (memq harness '(codex claude)) (user-error "Unsupported team harness: %s" harness))
  (when (process-live-p rata-team--process) (user-error "A team query is already running"))
  (when (and rata-team--run
             (not (member (rata-team--get :stage) '("preview" "released" "closed"))))
    (user-error "A team run already exists; use status, resume, or release"))
  (unless (executable-find rata-team-bd-command) (user-error "Beads executable unavailable"))
  (unless (and rata-team-verify-commands
               (cl-every (lambda (command) (and (consp command) (cl-every #'stringp command)))
                         rata-team-verify-commands)
               (> rata-team-stage-timeout 0) (> rata-team-run-timeout 0)
               (or (eq harness 'codex)
                   (and (> rata-team-max-turns 0) (> rata-team-budget-usd 0))))
    (user-error "Configure verification commands and positive team execution limits"))
  (let* ((root (condition-case nil
                   (file-name-as-directory
                    (string-trim (rata-team--git default-directory "rev-parse" "--show-toplevel")))
                 (error
                  (user-error "Open a file in the target Git project before dispatching (current directory: %s)"
                              default-directory))))
         (base (rata-team--clean-source root)))
    (setq rata-team-harness harness)
    (setq rata-team--run
          (list :version 1 :harness (symbol-name harness) :id (format "%s-%s" (format-time-string "%Y%m%dT%H%M%S")
                                       (substring (secure-hash 'sha256 (format "%s%s" (float-time) (random))) 0 8))
                :epoch 0 :stage "preview" :root root :base base
                :base-commit (string-trim (rata-team--git root "rev-parse" "HEAD"))
                :commands (copy-tree rata-team-verify-commands)
                :stage-timeout rata-team-stage-timeout :run-timeout rata-team-run-timeout
                :budget rata-team-budget-usd :max-turns rata-team-max-turns
                :developer-model rata-team-developer-model :reviewer-model rata-team-reviewer-model
                :repairs 0 :cost 0 :cost-unknown nil))
    (rata-team--bd
     '("where")
     (lambda (where)
       (let ((workspace (plist-get where :path)))
         (unless (and (stringp workspace) (file-directory-p workspace))
           (error "bd where returned no workspace directory"))
         (rata-team--put :workspace (file-truename workspace)))
       (let ((database (plist-get where :database_path)))
         (unless (and (stringp database) (file-name-absolute-p database))
           (error "bd where returned no absolute database path"))
         (rata-team--put :database-path database))
       (rata-team--bd
        '("ready" "--limit" "0")
        (lambda (issues)
          (let ((issue (rata-team--select issues issue-id)))
            (unless issue (error "No ready, unassigned team-experiment task with acceptance criteria"))
            (rata-team--bd
             (list "show" (plist-get issue :id))
             (lambda (details)
               (let ((full (car details)))
                 (unless (rata-team--eligible-p full) (error "Task changed while preparing preview"))
                 (rata-team--put :issue full)
                 (rata-team--put :issue-hash (rata-team--issue-fingerprint full))
                 (rata-team-status)))))))))))

(defun rata-team--owned (continuation)
  "Reconcile ownership and requirements before CONTINUATION."
  (rata-team--bd
   '("where")
   (lambda (where)
     (unless (equal (file-truename (plist-get where :path)) (rata-team--get :workspace))
       (error "Beads workspace redirect changed; reconcile manually"))
     (rata-team--bd
      (list "show" (plist-get (rata-team--get :issue) :id))
      (lambda (issues)
        (let ((issue (car issues)))
          (unless (and (equal (plist-get issue :assignee) (rata-team--get :actor))
                       (equal (plist-get issue :status) "in_progress")
                       (equal (rata-team--issue-fingerprint issue) (rata-team--get :issue-hash)))
            (error "Task requirements, status or ownership changed; reconcile manually")))
        (funcall continuation))))))

(defun rata-team--bd-check ()
  "Check actor and conditional-write support without touching a database."
  (with-temp-buffer
    (unless (zerop (process-file rata-team-bd-command nil t nil "update" "--help"))
      (user-error "Cannot inspect Beads update capabilities"))
    (let ((help (buffer-string)))
      (dolist (flag '("--db" "--actor" "--if-assignee" "--if-status" "--sandbox"))
        (unless (string-match-p (regexp-quote flag) help)
          (user-error "Installed Beads lacks team capability %s" flag))))))

(defun rata-team--lock-path ()
  (expand-file-name "team-dispatch.lock" (rata-team--get :workspace)))

(defun rata-team--lock ()
  "Acquire the workspace-wide exclusive lock, never stealing an old lock."
  (let ((path (rata-team--lock-path)))
    (if (file-exists-p path)
        (unless (equal (string-trim (with-temp-buffer
                                      (insert-file-contents path) (buffer-string)))
                       (rata-team--get :actor))
          (error "Beads workspace has another team owner: %s" path))
      (write-region (rata-team--get :actor) nil path nil 'silent nil 'excl)
      (set-file-modes path #o600))))

(defun rata-team--unlock ()
  (when (and (rata-team--get :workspace) (file-exists-p (rata-team--lock-path)))
    (when (equal (string-trim (with-temp-buffer
                                (insert-file-contents (rata-team--lock-path)) (buffer-string)))
                 (rata-team--get :actor))
      (delete-file (rata-team--lock-path)))))

;;;###autoload
(defun rata-team-start ()
  "Start the displayed preview after its concrete execution policy is accepted."
  (interactive)
  (unless (and (equal (rata-team--get :stage) "preview") (rata-team--get :issue))
    (user-error "Dispatch a task preview first"))
  (require 'rata-agent-team-acp)
  (rata-team-acp-check)
  (rata-team--bd-check)
  (rata-team--clean-source (rata-team--get :root))
  (unless (equal (rata-team--get :base-commit)
                 (string-trim (rata-team--git (rata-team--get :root) "rev-parse" "HEAD")))
    (user-error "Source HEAD changed; dispatch a new preview"))
  (when (yes-or-no-p
         (if (eq (rata-team--harness) 'codex)
             "Start Codex developer, checks and independent reviewer? USD/turn caps unavailable; wall-time limits apply. Acceptance will commit, integrate, test and close the task. "
           "Start Claude developer, checks and independent reviewer within displayed limits? Acceptance will commit, integrate, test and close the task. "))
    (condition-case err
        (rata-team--start-confirmed)
      (error (rata-team--fail (error-message-string err))))))

(defun rata-team--start-confirmed ()
  "Record the approved run before acquiring ownership or creating work."
  (rata-team--put :actor (concat "rata-team-" (rata-team--get :id)))
  (let* ((main (caar (rata-agent-worktree--list (rata-team--get :root))))
         (dir (expand-file-name (concat ".agent-shell/team-runs/" (rata-team--get :id)) main)))
    (rata-agent-worktree--ensure-ignored main)
    (make-directory dir t)
    (set-file-modes dir #o700)
    (rata-team--put :directory dir))
  (rata-team--put :started (float-time))
  (rata-team--save "lock-intent")
  (rata-team--lock)
  (rata-team--transition 'start)
  (rata-team--arm-deadline)
  ;; Recheck readiness and requirements immediately before the atomic claim.
  (rata-team--bd
   '("ready" "--limit" "0")
   (lambda (issues)
     (let ((fresh (rata-team--select issues (plist-get (rata-team--get :issue) :id))))
       (unless fresh (error "Selected issue is no longer eligible")))
     (rata-team--bd
      (list "show" (plist-get (rata-team--get :issue) :id))
      (lambda (details)
        (unless (and (rata-team--eligible-p (car details))
                     (equal (rata-team--issue-fingerprint (car details)) (rata-team--get :issue-hash)))
          (error "Selected task requirements changed"))
        (rata-team--save "claim-intent")
        (rata-team--bd
         ;; CAS both fields: unlike --claim this cannot take an issue
         ;; concurrently assigned to a configured claim pool or closed.
         (list "update" (plist-get (rata-team--get :issue) :id)
               "--if-assignee" "" "--if-status" "open"
               "--assignee" (rata-team--get :actor) "--status" "in_progress")
         (lambda (_reply)
           (rata-team--owned
            (lambda ()
              (rata-team--transition 'claimed)
              (rata-team--prepare)))) t))))))

(defun rata-team--arm-deadline ()
  (when (timerp rata-team--deadline-timer) (cancel-timer rata-team--deadline-timer))
  (let ((remaining (- (rata-team--get :run-timeout)
                      (- (float-time) (rata-team--get :started))))
        (id (rata-team--get :id)))
    (when (<= remaining 0) (error "Run wall-time limit exhausted; take over manually"))
    (setq rata-team--deadline-timer
          (run-at-time remaining nil
                       (lambda () (when (equal id (rata-team--get :id))
                                    (rata-team--fail "Run wall-time limit reached")))))))

(defun rata-team--prepare ()
  (rata-team--save "worktree-intent")
  (let ((branch (rata-agent-worktree-branch-name
                 (format "team-%s-%s" (plist-get (rata-team--get :issue) :id) (rata-team--get :id)))))
    (rata-team--put :branch branch)
    (rata-team--save)
    (rata-team--put :worktree
                    (rata-agent-worktree-create (rata-team--get :root) branch t)))
  (unless (equal (rata-team--get :base-commit)
                 (string-trim (rata-team--git (rata-team--get :worktree) "rev-parse" "HEAD")))
    (error "Base branch moved during preparation; retain the worktree for inspection"))
  (rata-team--transition 'prepared)
  (rata-team--verify t))

(defun rata-team--verify (baseline)
  (setq rata-team--verify-baseline baseline
        rata-team--verify-pending (copy-tree (rata-team--get :commands)))
  (rata-team--put (if baseline :baseline :verification) nil)
  (if baseline
      (rata-team--put :baseline-source-hash (rata-team--snapshot-hash (rata-team--snapshot)))
    (rata-team--freeze))
  (rata-team--verify-next))

(defun rata-team--verify-next ()
  (if-let* ((command (pop rata-team--verify-pending)))
      (let* ((started (float-time))
             (key (if rata-team--verify-baseline :baseline :verification))
             (file (expand-file-name
                    (format "%s-%d-%d.log" (substring (symbol-name key) 1)
                            (rata-team--get :repairs) (length (rata-team--get key)))
                    (rata-team--get :directory))))
        (rata-team--save (concat "verify-intent: " (string-join command " ")))
        (rata-team--exec
         (rata-team--get :worktree) command
         (lambda (code output)
           (with-temp-file file (insert output))
           (rata-team--put key (append (rata-team--get key)
                                       (list (list :command command :exit code :log file
                                                   :seconds (- (float-time) started)))))
           (rata-team--save "verify-result")
           (rata-team--verify-next))
         (rata-team--get :stage-timeout)))
    (if rata-team--verify-baseline
        (progn
          (unless (equal (rata-team--get :baseline-source-hash)
                         (rata-team--snapshot-hash (rata-team--snapshot)))
            (error "Baseline verification changed source; inspect the worktree manually"))
          (rata-team--transition 'verified)
          (rata-team--launch "developer"))
      (rata-team--assert-frozen)
      (rata-team--owned
       (lambda ()
         (rata-team--transition 'verified)
         (rata-team--launch "reviewer"))))))

;;; Frozen evidence includes all tracked changes and every nonignored new file.
(defun rata-team--snapshot ()
  "Capture exact source evidence, rejecting unsaved buffers and submodules."
  (let* ((root (file-name-as-directory (rata-team--get :worktree)))
         (base (rata-team--get :base-commit))
         (limit rata-team-evidence-limit) files)
    (dolist (buffer (buffer-list))
      (when-let* ((path (buffer-file-name buffer)))
        (when (and (buffer-modified-p buffer) (file-in-directory-p path root))
          (error "Save or revert the worktree buffer %s first" (buffer-name buffer)))))
    (when (string-match-p "^160000 " (rata-team--git root "ls-files" "--stage"))
      (error "Team snapshot does not support submodules; review manually"))
    (let ((diff (rata-team--git root "diff" "--binary" "--no-ext-diff" "--no-textconv" base "--" "."))
          (staged (rata-team--git root "diff" "--cached" "--binary" "--no-ext-diff" "--no-textconv"))
          (unstaged (rata-team--git root "diff" "--binary" "--no-ext-diff" "--no-textconv")))
      (setq limit (- limit (length diff) (length staged) (length unstaged)))
      (when (< limit 0) (error "Team evidence exceeds size limit"))
      (dolist (name (split-string (rata-team--git root "ls-files" "--others" "--exclude-standard" "-z") "\0" t))
        (unless (string-match-p "\\`\\(?:\\.agent-shell/\\|\\.beads/\\)" name)
          (let ((path (expand-file-name name root)))
            (unless (or (file-regular-p path) (file-symlink-p path))
              (error "Unsupported new file: %s" name))
            (let* ((link (file-symlink-p path))
                   (size (if link (length link) (file-attribute-size (file-attributes path)))))
              (cl-decf limit size)
              (when (< limit 0) (error "Team evidence exceeds size limit"))
              (push (list :name name :mode (file-modes path) :link link
                          :content (unless link
                                     (with-temp-buffer
                                       (set-buffer-multibyte nil)
                                       (insert-file-contents-literally path)
                                       (base64-encode-string (buffer-string) t)))) files)))))
      (list :head (string-trim (rata-team--git root "rev-parse" "HEAD"))
            :diff (base64-encode-string diff t)
            :staged (base64-encode-string staged t)
            :unstaged (base64-encode-string unstaged t)
            :files (nreverse files)))))

(defun rata-team--snapshot-hash (snapshot)
  (secure-hash 'sha256 (rata-team--encode snapshot)))

(defun rata-team--freeze ()
  (let* ((snapshot (rata-team--snapshot))
         (hash (rata-team--snapshot-hash snapshot))
         (path (expand-file-name (format "evidence-%d.json" (rata-team--get :repairs))
                                 (rata-team--get :directory))))
    (rata-team--write-json path snapshot)
    (rata-team--put :fingerprint hash)
    (rata-team--put :evidence path)
    (let ((review-path (expand-file-name (format "change-%d.diff" (rata-team--get :repairs))
                                         (rata-team--get :directory))))
      (with-temp-file review-path (rata-team--insert-snapshot snapshot))
      (rata-team--put :review-path review-path))
    (rata-team--save "frozen")))

(defun rata-team--assert-frozen ()
  (when (rata-team--get :evidence) (rata-team--read-evidence))
  (unless (equal (rata-team--get :fingerprint)
                 (rata-team--snapshot-hash (rata-team--snapshot)))
    (error "Source changed since verification/review; request a new repair cycle")))

(defun rata-team--read-evidence ()
  "Read frozen evidence only if its contents still match the run fingerprint."
  (let ((snapshot (with-temp-buffer
                    (insert-file-contents (rata-team--get :evidence))
                    (rata-team--json (buffer-string)))))
    (unless (equal (rata-team--get :fingerprint) (rata-team--snapshot-hash snapshot))
      (error "Stored review evidence changed; cannot trust this result"))
    snapshot))

(defun rata-team--result (text role)
  "Validate one final JSON role result in TEXT, or a legacy delimited result.
An initial progress message is allowed.  ACP can concatenate distinct message
chunks without a newline.  The first object must occupy the remainder of the
response, so competing results and trailing commentary are refused."
  (let* ((body
          (if (string-match-p "^RATA-TEAM-RESULT-" text)
              (progn
                (unless (and (string-match "^RATA-TEAM-RESULT-BEGIN\n\\(\\(?:.\\|\n\\)*?\\)\nRATA-TEAM-RESULT-END[ \t\n]*\\'" text)
                             (not (string-match-p "^RATA-TEAM-RESULT-" (substring text 0 (match-beginning 0))))
                             (not (string-match-p "{" (substring text 0 (match-beginning 0))))
                             (not (string-match-p "^RATA-TEAM-RESULT-" (match-string 1 text))))
                  (error "Missing or ambiguous structured team result"))
                (match-string 1 text))
            (unless (and (string-match "{" text)
                         (not (string-match-p "```" (substring text 0 (match-beginning 0)))))
              (error "Missing or ambiguous structured team result"))
            (substring text (match-beginning 0))))
         (raw (json-parse-string body :object-type 'hash-table :array-type 'array))
         (result (rata-team--json body)))
    (unless (and (= (or (plist-get result :version) 0) 1)
                 (vectorp (gethash "checks" raw))
                 (cl-every #'stringp (gethash "checks" raw))
                 (vectorp (gethash "findings" raw))
                 (equal (plist-get result :run) (rata-team--get :id))
                 (equal (plist-get result :issue) (plist-get (rata-team--get :issue) :id))
                 (equal (plist-get result :role) role)
                 (equal (plist-get result :attempt) (rata-team--get :repairs))
                 (equal (plist-get result :fingerprint)
                        (if (equal role "reviewer") (rata-team--get :fingerprint)
                          (rata-team--get :base-commit)))
                 (stringp (plist-get result :summary))
                 (not (string-empty-p (string-trim (plist-get result :summary))))
                 (member (plist-get result :status)
                         (if (equal role "reviewer") '("pass" "changes-requested" "inconclusive")
                           '("done" "blocked" "unverified")))
                 (listp (plist-get result :findings))
                 (cl-every
                  (lambda (finding)
                    (and (member (plist-get finding :severity) '("critical" "major" "minor"))
                         (cl-every (lambda (key) (stringp (plist-get finding key)))
                                   '(:file :location :rationale :correction))))
                  (plist-get result :findings))
                 (not (and (equal (plist-get result :status) "pass")
                           (plist-get result :findings))))
      (error "Invalid or mismatched team result"))
    result))

(defun rata-team--prompt (role)
  "Expand the role template once; replacement text is never interpreted again."
  (let* ((file (expand-file-name (concat "team-prompts/" role ".txt")
                                 (file-name-directory (directory-file-name
                                                       (file-name-directory (locate-library "rata-agent-team"))))))
         (schema (list :version 1 :run (rata-team--get :id)
                       :issue (plist-get (rata-team--get :issue) :id)
                       :role role :attempt (rata-team--get :repairs)
                       :fingerprint (if (equal role "reviewer") (rata-team--get :fingerprint)
                                      (rata-team--get :base-commit))
                       :status (if (equal role "reviewer") "inconclusive" "blocked")
                       :summary "Explain the outcome and acceptance criteria covered"
                       :checks [] :findings []))
         (values `(("task" . ,(rata-team--encode (rata-team--get :issue)))
                   ("base" . ,(rata-team--get :base-commit))
                   ("schema" . ,(rata-team--encode schema))
                   ("evidence" . ,(format "%s\nReadable complete change: %s"
                                          (or (rata-team--get :evidence) "Not frozen yet")
                                          (or (rata-team--get :review-path) "Not frozen yet")))
                   ("verification" . ,(rata-team--encode (list :baseline (rata-team--get :baseline)
                                                               :current (rata-team--get :verification))))
                   ("feedback" . ,(or (rata-team--get :feedback) "None")))))
    (with-temp-buffer
      (insert-file-contents file)
      (replace-regexp-in-string "{{\\([a-z]+\\)}}"
                                (lambda (match) (or (cdr (assoc (substring match 2 -2) values)) match))
                                (buffer-string) t t))))

(defun rata-team--launch-ready (role id epoch)
  "Start ROLE only while the approved run ID/EPOCH and evidence still apply."
  (unless (and (rata-team--current-p id epoch) (not (rata-team--get :paused)))
    (error "Run changed while confirming role launch"))
  (when (and (numberp (rata-team--get :started))
             (>= (- (float-time) (rata-team--get :started)) (rata-team--get :run-timeout)))
    (error "Run wall-time limit exhausted"))
  (when (equal role "reviewer") (rata-team--assert-frozen))
  (rata-team--put :role role)
  (rata-team--put :error nil)
  (rata-team--put :epoch (1+ (rata-team--get :epoch)))
  (rata-team--save (concat role "-intent"))
  (rata-team-acp-start role (rata-team--prompt role)))

(defun rata-team--launch (role)
  "Launch one paid role after reconciling ownership and remaining budget."
  (let ((id (rata-team--get :id)) (epoch (rata-team--get :epoch)))
   (rata-team--owned
   (lambda ()
     (when (and (not (eq (rata-team--harness) 'codex)) (rata-team--get :cost-unknown))
       (error "Role cost unknown; resume explicitly before another paid call"))
     (when (and (not (eq (rata-team--harness) 'codex))
                (<= (- (rata-team--get :budget) (rata-team--get :cost)) 0))
       (error "Combined role budget exhausted"))
     (rata-team--launch-ready role id epoch)))))

(defun rata-team--role-complete (role text cost)
  "Consume an adapter outcome at top level, never trusting a turn end alone."
  (rata-team--put :paid-in-flight nil)
  (if (and (not (eq (rata-team--harness) 'codex)) (numberp cost) (>= cost 0))
      (rata-team--put :cost (+ (rata-team--get :cost) cost))
    (rata-team--put :cost-unknown t))
  (let ((result (rata-team--result text role)))
    (rata-team--put (if (equal role "reviewer") :review :developer) result)
    (rata-team--save (concat role "-result"))
    (if (equal role "developer")
        (if (equal (plist-get result :status) "done")
            (progn (rata-team--transition 'completed) (rata-team--verify nil))
          (error "Developer outcome: %s" (plist-get result :status)))
      (rata-team--assert-frozen)
      (rata-team--transition 'completed)
      (when (timerp rata-team--deadline-timer) (cancel-timer rata-team--deadline-timer))
      (message "Team review ready: %s — M-x rata-team-handoff"
               (plist-get result :status)))))

(defun rata-team--cancel ()
  "Cancel only this run's owned processes and subscriptions."
  (when (rata-team--get :paid-in-flight)
    (rata-team--put :cost-unknown t))
  (dolist (timer (list rata-team--process-timer rata-team--deadline-timer rata-team--role-timer))
    (when (timerp timer) (cancel-timer timer)))
  (when (process-live-p rata-team--process) (delete-process rata-team--process))
  (setq rata-team--process nil rata-team--pending nil)
  (when (fboundp 'rata-team-acp-cancel) (rata-team-acp-cancel)))

;;; Operator controls
(defun rata-team-pause ()
  "Hold the next pipeline transition; an in-flight role may finish."
  (interactive)
  (unless (rata-team--get :directory) (user-error "No started team run"))
  (when (member (rata-team--get :stage) '("awaiting-human" "accepted" "released" "closed"))
    (user-error "No active pipeline stage to pause"))
  (rata-team--put :paused t)
  (rata-team--save "paused")
  (message "Team paused; current work and execution deadlines remain active"))

(defun rata-team-stop ()
  "Cancel this run's current processes; retain its claim and all work."
  (interactive)
  (rata-team--require-started)
  (when (member (rata-team--get :stage) '("accepted" "released" "closed"))
    (user-error "Run is already terminal"))
  (rata-team--put :epoch (1+ (rata-team--get :epoch)))
  (rata-team--put :stage "stopped")
  (rata-team--put :paused nil)
  (rata-team--cancel)
  (rata-team--save "stopped"))

(defun rata-team--require-started ()
  "Recover a saved run when no started run is selected.
A failed dispatch preview must not hide an earlier run's claim.  Recovery
only reads metadata; the calling operator command decides what happens next."
  (unless (rata-team--get :directory)
    (when (process-live-p rata-team--process)
      (user-error "Wait for the team query to finish before selecting a saved run"))
    (let ((default-directory (or (rata-team--get :root) default-directory)))
      (rata-team--recover))))

(defun rata-team--recover ()
  "Read an interrupted run from the current repository, without side effects."
  (let* ((main (caar (rata-agent-worktree--list default-directory)))
         (root (and main (expand-file-name ".agent-shell/team-runs" main)))
         (files (and root (file-directory-p root)
                     (directory-files-recursively root "\\`run\\.json\\'")))
         (path (and files (completing-read "Saved team run: " files nil t))))
    (unless path (user-error "No saved team runs in this project"))
    (let ((record (with-temp-buffer (insert-file-contents path) (rata-team--json (buffer-string)))))
      (unless (and (= (or (plist-get record :version) 0) 1)
                   (equal (file-truename (file-name-directory path))
                          (file-name-as-directory (file-truename (plist-get record :directory))))
                   (member (plist-get record :stage)
                           '("claiming" "preparing" "baseline" "developing" "verifying"
                             "reviewing" "awaiting-human" "accepted" "integrating" "failed" "stopped" "released" "closed")))
        (user-error "Unsupported or relocated team run record"))
      (setq rata-team--run record)
      (rata-team--put :epoch (1+ (rata-team--get :epoch)))
      (when (rata-team--get :paid-in-flight) (rata-team--put :cost-unknown t))
      (rata-team--put :paused t))))

(defun rata-team-resume ()
  "Resume a paused continuation or explicitly recover an interrupted run.
Interrupted agent turns are never replayed automatically.  Recovery restarts
verification/review if frozen evidence exists; otherwise it requires manual
inspection before a new developer attempt."
  (interactive)
  (unless rata-team--run (rata-team--recover))
  (when (rata-team--get :accepted-fingerprint)
    (user-error "Use rata-team-integrate to resume local integration; no agent replay is needed"))
  (unless (rata-team--get :directory) (user-error "Start the preview first"))
  (when (member (rata-team--get :stage) '("accepted" "released" "closed"))
    (user-error "Run is terminal; inspect status or dispatch another task"))
  (unless (or (rata-team--get :paused)
              (member (rata-team--get :stage) '("failed" "stopped")))
    (user-error "Run is not paused or interrupted"))
  (when (and (rata-team--get :cost-unknown)
             (not (yes-or-no-p
                   (if (eq (rata-team--harness) 'codex)
                       "Codex USD/turn caps unavailable. Resume under displayed wall-time limits? "
                     "Cost unknown. Allow another capped role session within the displayed budget? "))))
    (user-error "Resume cancelled"))
  (when (and (not (eq (rata-team--harness) 'codex)) (rata-team--get :cost-unknown))
    ;; Conservative reservation for the unreported call: the operator must
    ;; enlarge the total cap explicitly to permit further paid work.
    (rata-team--put :cost (rata-team--get :budget))
    (when (<= rata-team-budget-usd (rata-team--get :cost))
      (user-error "Increase rata-team-budget-usd beyond the reserved spent cap first"))
    (rata-team--put :budget rata-team-budget-usd)
    (rata-team--put :paid-in-flight nil)
    (rata-team--put :cost-unknown nil))
  (rata-team--arm-deadline)
  (rata-team--lock)
  (rata-team--put :paused nil)
  (if (or (process-live-p rata-team--process)
          (and (buffer-live-p rata-team--shell) (not rata-team--role-finished)))
      (progn (rata-team--save "unpaused") (message "Team unpaused; current stage is still running"))
    (rata-team--owned
     (lambda ()
       (rata-team--save "resume-reconciled")
       (cond
        (rata-team--pending
         (let ((next rata-team--pending)) (setq rata-team--pending nil) (funcall next)))
        ((process-live-p rata-team--process) (message "Team process still running"))
        ((and (buffer-live-p rata-team--shell) (not rata-team--role-finished))
         (message "Team role still running"))
        ((not (rata-team--get :worktree))
         (error "Interrupted preparation: inspect branch %s and claim; release or take over manually"
                (rata-team--get :branch)))
        ((rata-team--get :evidence)
         (rata-team--assert-frozen)
         (rata-team--put :stage "verifying")
         (rata-team--verify nil))
        (t (error "Interrupted developer: inspect the worktree and use request-fixes to restart explicitly")))))))

(defun rata-team-request-fixes (feedback)
  "Explicitly request one repair cycle with FEEDBACK in a fresh developer shell."
  (interactive (list (read-string "Repair request: ")))
  (when (rata-team--get :accepted-fingerprint)
    (user-error "This result was accepted; finish its integration or take over manually"))
  (unless (and (rata-team--get :worktree)
               (member (rata-team--get :stage) '("awaiting-human" "failed" "stopped")))
    (user-error "Wait for handoff or stop the current role first"))
  (when (>= (rata-team--get :repairs) 1) (user-error "Repair limit reached; take over manually"))
  (when (and (not (eq (rata-team--harness) 'codex)) (rata-team--get :cost-unknown))
    (user-error "Resolve unknown cost with resume before requesting another paid call"))
  (when (string-empty-p (string-trim feedback)) (user-error "Explain the requested correction"))
  (rata-team--arm-deadline)
  (rata-team--put :feedback (concat feedback "\nPrevious findings: "
                                    (rata-team--encode (rata-team--get :review))))
  (rata-team--put :repairs (1+ (rata-team--get :repairs)))
  (rata-team--put :paused nil)
  (rata-team--put :stage "developing")
  (rata-team--save "repair")
  (rata-team--launch "developer"))

(defun rata-team--verified-p ()
  (and (rata-team--get :baseline) (rata-team--get :verification)
       (cl-every (lambda (check) (zerop (plist-get check :exit)))
                 (append (rata-team--get :baseline) (rata-team--get :verification)))))

(defun rata-team-accept ()
  "Accept the reviewed result, integrate it, verify the target and close its task."
  (interactive)
  (unless (and (equal (rata-team--get :stage) "awaiting-human")
               (rata-team--verified-p)
               (equal (plist-get (rata-team--get :review) :status) "pass"))
    (user-error "Acceptance requires passing baseline, verification and review"))
  (rata-team--assert-frozen)
  (let ((id (rata-team--get :id)) (epoch (rata-team--get :epoch))
        (fingerprint (rata-team--get :fingerprint)))
   (rata-team--owned
   (lambda ()
     (when (yes-or-no-p "Accept this exact result, commit and integrate it, then test the target and close the task? ")
       (if (not (and (rata-team--current-p id epoch)
                     (equal fingerprint (rata-team--get :fingerprint))))
           (message "Run changed while confirming acceptance; no acceptance recorded")
         (rata-team--assert-frozen)
         (rata-team--put :accepted-fingerprint fingerprint)
         (rata-team--transition 'accept)
         (rata-team-integrate)))))))

(defun rata-team-release ()
  "Explicitly release the owned claim and lock, preserving work and transcripts."
  (interactive)
  (rata-team--require-started)
  (unless (member (rata-team--get :stage) '("failed" "stopped" "accepted" "awaiting-human"))
    (user-error "Stop the run before releasing its claim"))
  ;; Recovery pauses pipeline continuations.  Release owns its own guarded
  ;; reconciliation: discard old continuations before allowing these queries.
  (rata-team--put :epoch (1+ (rata-team--get :epoch)))
  (rata-team--cancel)
  (rata-team--put :paused nil)
  (rata-team--save "release-reconcile")
  (rata-team--bd
   '("where")
   (lambda (where)
     (unless (equal (file-truename (plist-get where :path)) (rata-team--get :workspace))
       (error "Beads redirect changed; do not release in another workspace"))
     (rata-team--bd
      (list "show" (plist-get (rata-team--get :issue) :id))
      (lambda (issues)
        (let* ((issue (car issues))
               (owned (and (equal (plist-get issue :assignee) (rata-team--get :actor))
                           (equal (plist-get issue :status) "in_progress")))
               (finish (lambda (&rest _)
                         (rata-team--put :stage "released")
                         (rata-team--save "released")
                         (rata-team--unlock))))
          (when (yes-or-no-p
                 (if owned "Release your claim back to open and retain its worktree? "
                   "Task is not owned by this run. Release only the local team lock, retaining all work? "))
            (rata-team--save "release-intent")
            (if owned
                (rata-team--bd
                 (list "update" (plist-get issue :id)
                       "--if-assignee" (rata-team--get :actor) "--if-status" "in_progress"
                       "--assignee" "" "--status" "open") finish t)
              (funcall finish)))))))))

(defun rata-team-close-issue ()
  "Finish accepted integration; closure requires successful target verification."
  (interactive)
  (rata-team-integrate))

(defun rata-team-integrate ()
  "Integrate an accepted result, or explicitly recover its local integration."
  (interactive)
  (require 'rata-agent-team-integration)
  (rata-team-integration-start))

;;; Human-facing status and evidence
(defun rata-team--link (label function)
  (insert-text-button label 'follow-link t 'action (lambda (_) (funcall function)))
  (insert "\n"))

(define-derived-mode rata-team-mode special-mode "Agent-Team"
  "Read the engineering team's state and explicitly control its next action.")

(defun rata-team-status ()
  "Show preview or saved run state without starting any work."
  (interactive)
  (unless rata-team--run (rata-team--recover))
  (let ((buffer (get-buffer-create "*Agent Team*")))
    (with-current-buffer buffer
      (let ((inhibit-read-only t))
        (erase-buffer)
        (rata-team-mode)
        (setq default-directory (file-name-as-directory (rata-team--get :root)))
        (insert (format "Agent team — %s\n\nStage: %s%s\nTask: %s — %s\nBase: %s (%s)\n"
                        (rata-team--get :id) (rata-team--get :stage)
                        (if (rata-team--get :paused) " (paused)" "")
                        (plist-get (rata-team--get :issue) :id)
                        (plist-get (rata-team--get :issue) :title)
                        (rata-team--get :base) (rata-team--get :base-commit)))
        (insert (format "Harness: %s\n" (rata-team--harness)))
        (insert (format "Checks: %S\nModels: developer=%s reviewer=%s\n"
                        (rata-team--get :commands)
                        (or (rata-team--get :developer-model) "default")
                        (or (rata-team--get :reviewer-model) "default")))
        (if (eq (rata-team--harness) 'codex)
            (insert "Cost: unavailable; USD and internal turn caps unsupported.\nStart authorizes developer, checks and independent reviewer.\n")
          (insert (format "Cost: %s / $%.2f; %s turns per role\n"
                        (if (rata-team--get :cost-unknown) "unknown" (format "$%.4f" (rata-team--get :cost)))
                        (rata-team--get :budget) (rata-team--get :max-turns))))
        (insert (format "Limits: %ss per stage, %ss total, one repair\n\n"
                        (rata-team--get :stage-timeout) (rata-team--get :run-timeout)))
        (insert "Policy: developer edits files; reviewer reads/searches.\nEmacs runs checks. No agent shell commands or inherited MCP.\nAcceptance commits the reviewed tree, fast-forwards the unchanged target,\nruns target checks, then closes the task. Nothing is pushed or deleted.\nCodex uses owned project file tools; reviewer filesystem is read-only.\n\n")
        (when-let* ((reason (rata-team--get :error))) (insert "Last halt: " reason "\n\n"))
        (when (equal (rata-team--get :stage) "preview")
          (insert (or (plist-get (rata-team--get :issue) :description) "") "\n\nAcceptance criteria:\n"
                  (or (plist-get (rata-team--get :issue) :acceptance_criteria) "") "\n\n")
          (rata-team--link "Start displayed task" #'rata-team-start))
        (when (equal (rata-team--get :stage) "preview")
          (rata-team--link "Change harness" #'rata-team-select-harness))
        (dolist (role '(:developer :review))
          (when-let* ((result (rata-team--get role)))
            (insert (format "%s: %s\n%s\n\n" role (plist-get result :status) (plist-get result :summary)))
            (dolist (finding (plist-get result :findings))
              (insert (format "%s %s:%s — %s\nCorrection: %s\n"
                              (plist-get finding :severity) (plist-get finding :file)
                              (plist-get finding :location) (plist-get finding :rationale)
                              (plist-get finding :correction))))))
        (when-let* ((phase (rata-team--get :integration-phase)))
          (insert (format "Integration: %s into %s\n" phase (rata-team--get :base)))
          (when (equal phase "complete")
            (insert "Finished: accepted change integrated, target checks passed, task closed.\n\n")))
        (dolist (pair '((:baseline . "Baseline") (:verification . "Verification")
                        (:integration-verification . "Target verification")))
          (dolist (check (rata-team--get (car pair)))
            (let ((path (plist-get check :log)))
              (rata-team--link (format "%s: %S → %s (%.1fs)" (cdr pair)
                                       (plist-get check :command) (plist-get check :exit)
                                       (plist-get check :seconds))
                               (lambda () (find-file path))))))
        (when (rata-team--get :worktree)
          (rata-team--link "Review complete frozen change" #'rata-team-review)
          (rata-team--link "Magit in task worktree" (lambda () (magit-status (rata-team--get :worktree)))))
        (when (buffer-live-p rata-team--shell)
          (rata-team--link "Visit latest role transcript" (lambda () (pop-to-buffer rata-team--shell))))
        (dolist (entry '(("Refresh" . rata-team-status) ("Pause" . rata-team-pause)
                         ("Resume or reconcile" . rata-team-resume) ("Stop" . rata-team-stop)
                         ("Request fixes" . rata-team-request-fixes) ("Accept and integrate result" . rata-team-accept)
                         ("Release claim" . rata-team-release) ("Finish accepted integration" . rata-team-integrate)))
          (let ((command (cdr entry)))
            (when (pcase command
                    ('rata-team-pause
                     (member (rata-team--get :stage) '("claiming" "preparing" "baseline" "developing" "verifying" "reviewing" "integrating")))
                    ('rata-team-resume
                     (and (not (rata-team--get :accepted-fingerprint))
                          (or (rata-team--get :paused) (member (rata-team--get :stage) '("failed" "stopped")))))
                    ('rata-team-stop
                     (and (rata-team--get :directory)
                          (not (member (rata-team--get :stage) '("accepted" "released" "closed")))))
                    ('rata-team-request-fixes
                     (and (rata-team--get :worktree) (not (rata-team--get :accepted-fingerprint))
                          (< (rata-team--get :repairs) 1)
                          (member (rata-team--get :stage) '("awaiting-human" "failed" "stopped"))))
                    ('rata-team-accept
                     (and (equal (rata-team--get :stage) "awaiting-human")
                          (equal (plist-get (rata-team--get :review) :status) "pass")
                          (rata-team--verified-p)))
                    ('rata-team-release
                     (and (rata-team--get :directory)
                          (member (rata-team--get :stage) '("failed" "stopped" "accepted" "awaiting-human"))))
                    ('rata-team-integrate
                     (and (not (equal (rata-team--get :integration-phase) "complete"))
                          (or (member (rata-team--get :stage) '("accepted" "closed"))
                              (and (rata-team--get :accepted-fingerprint)
                                   (member (rata-team--get :stage) '("failed" "stopped"))))))
                    (_ t))
              (rata-team--link (car entry) (lambda () (call-interactively command))))))
        (goto-char (point-min))))
    (pop-to-buffer buffer)))

(defalias 'rata-team-handoff #'rata-team-status)

(defun rata-team--insert-snapshot (snapshot)
  "Insert complete SNAPSHOT as a readable diff and new-file inventory."
  (insert (format "Frozen change %s\nBase %s\nHEAD %s\n\n"
                  (rata-team--get :fingerprint) (rata-team--get :base-commit)
                  (plist-get snapshot :head)))
  (insert (decode-coding-string (base64-decode-string (plist-get snapshot :diff)) 'utf-8) "\n")
  (dolist (file (plist-get snapshot :files))
    (insert (format "\nNew file: %s (mode %s)\n" (plist-get file :name) (plist-get file :mode)))
    (if (plist-get file :link)
        (insert "Symlink → " (plist-get file :link) "\n")
      (let ((content (base64-decode-string (plist-get file :content))))
        (if (string-match-p "\0" content)
            (insert (format "Binary file: %s bytes; full contents in evidence JSON\n" (length content)))
          (insert (decode-coding-string content 'utf-8) "\n"))))))

(defun rata-team-review ()
  "Display the entire immutable result, including WIP and new files.
The ordinary agent-review cockpit's committed range remains unchanged."
  (interactive)
  (unless (rata-team--get :evidence) (user-error "No frozen result yet"))
  (let* ((snapshot (rata-team--read-evidence))
         (buffer (get-buffer-create (format "*Team Review: %s*" (rata-team--get :id)))))
    (with-current-buffer buffer
      (let ((inhibit-read-only t))
        (erase-buffer)
        (rata-team--insert-snapshot snapshot)
        (diff-mode)
        (setq buffer-read-only t)
        (goto-char (point-min))))
    (pop-to-buffer buffer)))

(provide 'rata-agent-team)
;;; rata-agent-team.el ends here
