;;; -*- lexical-binding: t; -*-
;;; init-agent-worktree.el --- One git worktree per agent task

;; Several agents on one repository at once, each in its own git worktree and
;; its own persp layout, so they cannot overwrite each other's work (B6 in
;; plans/ai-agent-roadmap.md).  `SPC a i s w n' / `C' in *Agents* starts one;
;; `SPC a i s w f' / `X' finishes it; `SPC a i s w o' opens an existing one.
;;
;; Upstream has `agent-shell-new-worktree-shell', but it takes no arguments:
;; a random name, a `read-directory-name' prompt, and a branch named after the
;; directory, cut from HEAD.  We need to choose the branch and know its base,
;; so the `git worktree add' is ours; the shell is started the way the panel's
;; `c' starts one.  Layout: <main checkout>/.agent-shell/worktrees/<slug>, the
;; directory upstream uses, kept out of `git status' by .git/info/exclude.
;;
;; Finishing is the destructive half, so it refuses rather than asks while
;; anything would be lost: uncommitted or untracked files, an unsaved buffer,
;; a branch not merged into the base it was cut from.  Only worktrees this
;; module created (their branch carries `rataAgentBase' in the repo config)
;; can be finished.  agent-shell writes transcripts inside the worktree, where
;; they are ignored and `git worktree remove' would delete them without a
;; word, so they are copied to the main checkout first.  Branch deletion is a
;; second question and uses `git branch -d', which refuses unmerged work too.

(require 'cl-lib)
(require 'subr-x)
(require 'init-agent-center)

(declare-function agent-shell-new-shell "agent-shell")
(declare-function persp-add-new "persp-mode")
(declare-function persp-kill "persp-mode")
(declare-function persp-names "persp-mode")
(declare-function persp-switch "persp-mode")
(declare-function evil-define-key* "evil-core")
(declare-function rata-leader "init-evil")
(declare-function agent-shell-insert "agent-shell")
(declare-function org-entry-put "org")
(declare-function org-get-heading "org")
(declare-function org-at-heading-p "org")
(autoload 'rata-agent-task-start-org "rata-agent-tasks" nil t)
(autoload 'rata-agent-task-start-jira "rata-agent-tasks" nil t)

(defcustom rata-agent-worktree-base 'default
  "Base policy for interactive worktree commands: default branch or current.
A prefix argument selects the other policy for one invocation. Explicit
BASE arguments to `rata-agent-worktree-create' always take precedence."
  :type '(choice (const default) (const current)) :group 'convenience)

(defcustom rata-agent-worktree-prefix "agent/"
  "Prefix of every branch an agent worktree is created on."
  :type 'string :group 'convenience)

(defcustom rata-agent-worktree-slug-max 40
  "Longest slug (the branch name after the prefix)."
  :type 'integer :group 'convenience)

(defconst rata-agent-worktree-directory ".agent-shell/worktrees"
  "Where worktrees go, relative to the main checkout (upstream's directory).")

(defconst rata-agent-worktree--base-key "rataAgentBase"
  "Repo-config key, under branch.<name>, recording the branch it was cut from.
Its presence is also what marks a worktree as one this module may finish.")

(defvar rata-agent-worktree-created-hook nil
  "Functions called with (DIR BRANCH BASE) after worktree creation.
The base has been recorded; layout and shell setup have not yet started.")

(defvar rata-agent-worktree-before-finish-functions nil
  "Functions called with (DIR BRANCH BASE) after checks and finish confirmation.
The worktree and branch still exist.  Return values are ignored; an error
is reported and finish continues.  Functions must preserve finish safety.")

(defvar rata-agent-worktree-finished-hook nil
  "Functions called with (DIR BRANCH BASE) after successful worktree removal.
The branch still exists until the separate branch deletion confirmation.")

;;; ------------------------------------------------------------
;;; Pure
;;; ------------------------------------------------------------

(defun rata-agent-worktree-branch-name (task)
  "Branch name for TASK: `rata-agent-worktree-prefix' plus a slug.
Lower case, runs of anything but letters and digits become one dash, cut
to `rata-agent-worktree-slug-max' without a trailing dash.  A Jira key
like ABC-123 survives as abc-123."
  (let* ((slug (replace-regexp-in-string "[^a-z0-9]+" "-" (downcase task)))
         (slug (string-trim slug "-+" "-+"))
         (slug (string-trim-right
                (substring slug 0 (min (length slug) rata-agent-worktree-slug-max))
                "-+")))
    (when (string-empty-p slug)
      (user-error "No letters or digits in %S to name a branch after" task))
    (concat rata-agent-worktree-prefix slug)))

(defun rata-agent-worktree--parse-list (porcelain)
  "PORCELAIN (`git worktree list --porcelain') as ((PATH . BRANCH) ...).
The main checkout comes first, as git lists it.  A detached worktree has
a nil BRANCH."
  (let (result)
    (dolist (block (split-string porcelain "\n\n" t "[\n ]+"))
      (let (path branch)
        (dolist (line (split-string block "\n" t))
          (cond ((string-prefix-p "worktree " line) (setq path (substring line 9)))
                ((string-prefix-p "branch refs/heads/" line)
                 (setq branch (substring line 18)))))
        (when path (push (cons path branch) result))))
    (nreverse result)))

(defun rata-agent-worktree--path (main-root branch)
  "Where BRANCH's worktree goes under MAIN-ROOT."
  (let ((slug (string-replace
               "/" "-" (string-remove-prefix rata-agent-worktree-prefix branch))))
    (expand-file-name (file-name-concat rata-agent-worktree-directory slug)
                      main-root)))

;;; ------------------------------------------------------------
;;; Git
;;; ------------------------------------------------------------

(defun rata-agent-worktree--git (dir &rest args)
  "Run git ARGS in DIR; return (EXIT-CODE . TRIMMED-OUTPUT).
Arguments go to git directly, never through a shell."
  (with-temp-buffer
    (let ((default-directory (file-name-as-directory dir)))
      (cons (apply #'process-file "git" nil t nil args)
            (string-trim (buffer-string))))))

(defun rata-agent-worktree--git! (dir &rest args)
  "Run git ARGS in DIR and return its output; a `user-error' if it fails."
  (let ((res (apply #'rata-agent-worktree--git dir args)))
    (unless (zerop (car res))
      (user-error "git %s failed: %s" (string-join args " ") (cdr res)))
    (cdr res)))

(defun rata-agent-worktree--list (dir)
  "Worktrees of the repository at DIR, main first, or nil outside one."
  (let ((res (rata-agent-worktree--git dir "worktree" "list" "--porcelain")))
    (when (zerop (car res))
      (rata-agent-worktree--parse-list (cdr res)))))

(defun rata-agent-worktree--base (dir branch)
  "The branch BRANCH was cut from, as recorded at creation, or nil."
  (let ((res (rata-agent-worktree--git
              dir "config" "--get"
              (format "branch.%s.%s" branch rata-agent-worktree--base-key))))
    (and (zerop (car res)) (cdr res))))

(defun rata-agent-worktree--at (dir)
  "The (PATH . BRANCH) of the worktree containing DIR, or nil.
The innermost one, since agent worktrees sit inside the main checkout."
  (let ((dir (file-name-as-directory (file-truename dir))))
    (car (sort (seq-filter (lambda (wt)
                             (file-in-directory-p
                              dir (file-name-as-directory (file-truename (car wt)))))
                           (rata-agent-worktree--list dir))
               (lambda (a b) (> (length (car a)) (length (car b))))))))

(defun rata-agent-worktree--ensure-ignored (main-root)
  "Keep the worktrees out of MAIN-ROOT's `git status', via info/exclude.
The file is shared by every worktree, so ignoring .agent-shell/ here also
hides agent-shell's own transcripts inside each worktree."
  (unless (zerop (car (rata-agent-worktree--git
                       main-root "check-ignore" "-q" rata-agent-worktree-directory)))
    (let ((exclude (expand-file-name
                    "info/exclude"
                    (rata-agent-worktree--git! main-root "rev-parse" "--path-format=absolute"
                                               "--git-common-dir"))))
      (make-directory (file-name-directory exclude) t)
      (write-region "/.agent-shell/\n" nil exclude t 'silent))))

;;; ------------------------------------------------------------
;;; Creating
;;; ------------------------------------------------------------

(defun rata-agent-worktree--current-base (dir)
  "Current local branch in DIR, refusing detached HEAD."
  (let ((result (rata-agent-worktree--git dir "symbolic-ref" "--short" "-q" "HEAD")))
    (if (zerop (car result)) (cdr result)
      (user-error "HEAD is detached in %s: no branch to merge back into" dir))))

(defun rata-agent-worktree-default-base (dir)
  "Local default branch in DIR: origin/HEAD's name, main, then master.
Never fetch or move refs. Report when the selected local branch is behind
its existing origin tracking ref, leaving updates to the operator."
  (unless (executable-find "git") (user-error "Agent worktrees need git on PATH"))
  (let* ((remote (rata-agent-worktree--git dir "symbolic-ref" "--short" "-q"
                                            "refs/remotes/origin/HEAD"))
         (candidates (delete-dups
                      (append (when (and (zerop (car remote))
                                         (string-prefix-p "origin/" (cdr remote)))
                                (list (string-remove-prefix "origin/" (cdr remote))))
                              '("main" "master"))))
         (base (seq-find (lambda (name)
                           (zerop (car (rata-agent-worktree--git
                                        dir "show-ref" "--verify" "-q" (concat "refs/heads/" name)))))
                         candidates)))
    (unless base (user-error "No local default branch in %s (origin/HEAD, main or master)" dir))
    (let ((behind (rata-agent-worktree--git
                   dir "rev-list" "--count" (concat base "..refs/remotes/origin/" base))))
      (when (and (zerop (car behind)) (> (string-to-number (cdr behind)) 0))
        (message "%s is %s commit(s) behind origin/%s; not updating it" base (cdr behind) base)))
    base))

(defun rata-agent-worktree-selected-base (dir &optional invert)
  "Select DIR's base from `rata-agent-worktree-base', reversed by INVERT."
  (let ((policy (if invert (if (eq rata-agent-worktree-base 'default) 'current 'default)
                  rata-agent-worktree-base)))
    (pcase policy
      ('default (rata-agent-worktree-default-base dir))
      ('current (rata-agent-worktree--current-base dir))
      (_ (user-error "Unknown agent worktree base policy: %S" policy)))))

(defvar rata-agent-worktree--pending-starts (make-hash-table :test #'equal)
  "Worktree path -> pending insert-only task prompt and optional Org origin.")

(defun rata-agent-worktree--write-origin (origin property value)
  "Set PROPERTY to VALUE on ORIGIN's original heading; never visit or save a file.
Refuse a stale marker or a different heading rather than writing to the
wrong task. Failure affects only property write-back, never submission."
  (condition-case err
      (let ((marker (plist-get origin :marker)))
        (unless (and (markerp marker) (buffer-live-p (marker-buffer marker)))
          (user-error "Task heading buffer was closed"))
        (with-current-buffer (marker-buffer marker)
          (save-excursion
            (goto-char marker)
            (unless (and (derived-mode-p 'org-mode) (org-at-heading-p)
                         (equal (org-get-heading t t t t) (plist-get origin :title)))
              (user-error "Task heading moved or changed"))
            (org-entry-put nil property value)))
        t)
    (error (message "Agent task: %s not written: %s" property (error-message-string err)) nil)))

(defun rata-agent-worktree--job-shells (path)
  "Registered live agent shells inside worktree PATH, never a layout fallback."
  (let (shells)
    (maphash
     (lambda (buffer _entry)
       (when (rata-agent-center--shell-p buffer)
         (let ((directory (buffer-local-value 'default-directory buffer)))
           (when (and (not (file-remote-p directory)) (file-directory-p directory)
                      (or (file-equal-p directory path)
                          (file-in-directory-p directory (file-name-as-directory path))))
             (push buffer shells)))))
     rata-agent-center--registry)
    shells))

(defun rata-agent-worktree--drain-starts ()
  "Insert ready task prompts and update properties from recorded session fields.
Runs only from rendering. No callback edits buffers or runs Org hooks. A
new-deferred shell may be ready before it has a session ID: insert its
draft first, then wait for the first identity without submitting it."
  (maphash
   (lambda (path job)
     (condition-case err
         (progn
           (unless (file-directory-p path) (user-error "Task worktree was removed"))
           (let* ((known (plist-get job :buffer))
                  (shells (unless known (rata-agent-worktree--job-shells path)))
                  (shell (or known (car shells))))
             (when (> (length shells) 1) (user-error "Several shells started in the task worktree"))
             (when shell
               (unless (and (buffer-live-p shell) (memq shell (rata-agent-worktree--job-shells path)))
                 (user-error "Task shell was closed or left its worktree"))
               (rata-agent-center--require-interactive-shell shell)
               (let* ((entry (rata-agent-center--entry shell))
                      (client (plist-get entry :session-client))
                      (id (plist-get entry :first-session-id))
                      (origin (plist-get job :origin)))
                 (when (and (plist-get job :client) (not (eq client (plist-get job :client))))
                   (user-error "Task shell restarted before tracking completed"))
                 (setq job (plist-put job :buffer shell))
                 (when client (setq job (plist-put job :client client)))
                 (when (and origin id (not (plist-get job :session-written)))
                   (rata-agent-worktree--write-origin origin "AGENT_SESSION" id)
                   (setq job (plist-put job :session-written t)))
                 (when (and (not (plist-get job :inserted))
                            (memq (plist-get entry :state) '(ready done))
                            (not (memq (rata-agent-center--status shell) '(busy blocked))))
                   (agent-shell-insert :text (plist-get job :text) :submit nil
                                       :no-focus t :shell-buffer shell)
                   (setq job (plist-put job :inserted t)))))
             (if (and (plist-get job :inserted)
                      (or (not (plist-get job :origin)) (plist-get job :session-written)))
                 (remhash path rata-agent-worktree--pending-starts)
               (puthash path job rata-agent-worktree--pending-starts))))
       (error
        (remhash path rata-agent-worktree--pending-starts)
        (message "Agent task tracking stopped for %s: %s" path (error-message-string err)))))
   rata-agent-worktree--pending-starts))

(defun rata-agent-worktree--cancel-starts ()
  "Cancel pending task drafts when tracking is explicitly disabled."
  (when (> (hash-table-count rata-agent-worktree--pending-starts) 0)
    (message "Canceled %d pending agent task draft(s)" (hash-table-count rata-agent-worktree--pending-starts)))
  (clrhash rata-agent-worktree--pending-starts))

(add-hook 'rata-agent-render-functions #'rata-agent-worktree--drain-starts)
(add-hook 'rata-agent-center-disabled-hook #'rata-agent-worktree--cancel-starts)

(defun rata-agent-worktree--switch-layout (name)
  "Create persp layout NAME if needed and switch to it; no-op without persp."
  (when (and (bound-and-true-p persp-mode) (fboundp 'persp-switch))
    (unless (member name (persp-names)) (persp-add-new name))
    (persp-switch name)))

(defun rata-agent-worktree-create (dir branch &optional background base initial-prompt origin)
  "Create BRANCH in a new worktree of DIR's repository and start a shell in it.
BRANCH is cut from explicit local BASE, or DIR's current branch when BASE
is nil, and that base is recorded. Interactive callers choose their policy
before calling. The shell opens in a layout named BRANCH. Return its path.
With BACKGROUND non-nil, create only the worktree, without selecting a
window, changing layouts or starting a shell; the third argument retains
its existing meaning for engineering-team callers.
INITIAL-PROMPT is inserted, never submitted, when the shell is ready.
ORIGIN optionally holds a task heading marker and title for property updates."
  (when initial-prompt
    (unless (and (stringp initial-prompt) (not (string-empty-p initial-prompt)))
      (user-error "Initial task prompt must be nonempty text"))
    (when background (user-error "A background worktree has no shell for an initial prompt"))
    (unless (memq #'rata-agent-center--on-mode-hook agent-shell-mode-hook)
      (user-error "Enable rata-agent-center tracking before starting a task prompt")))
  (let* ((main-root (or (car (car (rata-agent-worktree--list dir)))
                        (user-error "Not in a git repository: %s" dir)))
         (base (or base (rata-agent-worktree--current-base dir)))
         (path (rata-agent-worktree--path main-root branch)))
    (rata-agent-worktree--git! dir "check-ref-format" "--branch" base)
    (unless (zerop (car (rata-agent-worktree--git dir "show-ref" "--verify" "-q"
                                                 (concat "refs/heads/" base))))
      (user-error "Agent base is not a local branch: %s" base))
    (when (zerop (car (rata-agent-worktree--git
                       dir "show-ref" "--verify" "-q" (concat "refs/heads/" branch))))
      (user-error "Branch %s already exists" branch))
    (when (file-exists-p path)
      (user-error "Directory already exists: %s" path))
    (rata-agent-worktree--git! dir "check-ref-format" "--branch" branch)
    (rata-agent-worktree--ensure-ignored main-root)
    (make-directory (file-name-directory path) t)
    (rata-agent-worktree--git! dir "worktree" "add" "-q" "-b" branch path base)
    (rata-agent-worktree--git! dir "config"
                               (format "branch.%s.%s" branch rata-agent-worktree--base-key)
                               base)
    (rata-agent-run-hook-safely 'rata-agent-worktree-created-hook path branch base)
    (when initial-prompt
      (let ((job (list :path path :text initial-prompt :origin origin :branch branch)))
        (when (and origin (not (rata-agent-worktree--write-origin origin "AGENT_BRANCH" branch)))
          (setq job (plist-put job :origin nil)))
        (puthash path job rata-agent-worktree--pending-starts)))
    (unless background
      (rata-agent-worktree--switch-layout branch)
      ;; Never open the shell in the dedicated panel window.
      (when (window-parameter (selected-window) 'window-side)
        (select-window (rata-agent-center--main-window)))
      (let ((default-directory (file-name-as-directory path)))
        (condition-case err
            (let ((shell (call-interactively #'agent-shell-new-shell)))
              (when (and initial-prompt (buffer-live-p shell))
                (puthash path (plist-put (gethash path rata-agent-worktree--pending-starts)
                                        :buffer shell) rata-agent-worktree--pending-starts)))
          (error
           (remhash path rata-agent-worktree--pending-starts)
           (signal (car err) (cdr err))))))
    (message "Worktree %s on %s (from %s)" (abbreviate-file-name path) branch base)
    path))

(defun rata-agent-worktree--context-dir ()
  "The directory a command means: the panel line's shell or project, else here."
  (or (when (derived-mode-p 'rata-agent-center-mode)
        (if (get-text-property (line-beginning-position) 'rata-agent-center-heading)
            (when-let* ((project (get-text-property (line-beginning-position)
                                                    'rata-agent-center-project)))
              (expand-file-name project))
          (when-let* ((shell (tabulated-list-get-id))
                      ((buffer-live-p shell)))
            (buffer-local-value 'default-directory shell))))
      default-directory))

(defun rata-agent-worktree-new (task &optional invert-base)
  "Start an agent on TASK in a new worktree, branch and layout of its own.
In *Agents* the repository is the one on the current line.
Prefix INVERT-BASE reverses the configured default/current branch policy."
  (interactive (list (read-string "Task: ") current-prefix-arg))
  (let* ((dir (rata-agent-worktree--context-dir))
         (base (rata-agent-worktree-selected-base dir invert-base))
         (branch (read-string (format "Branch (from %s): " base) (rata-agent-worktree-branch-name task))))
    (rata-agent-worktree-create dir branch nil base)))

(defun rata-agent-worktree-open ()
  "Open an existing linked worktree and start a fresh agent shell there.
List worktrees of the current repository, or the panel line's repository,
with branch names and paths.  Include manually created and detached
worktrees, but omit the main checkout and directories that no longer exist.
Switch to the branch's layout (the path for a detached worktree).
To resume a saved conversation, use `rata-agent-session-restore' instead."
  (interactive)
  (unless (executable-find "git") (user-error "Agent worktrees need git on PATH"))
  (let* ((dir (rata-agent-worktree--context-dir))
         (worktrees (or (rata-agent-worktree--list dir)
                        (user-error "Not in a git repository: %s" dir)))
         (choices
          (mapcar (lambda (wt)
                    (cons (format "%s  %s" (or (cdr wt) "(detached)")
                                  (abbreviate-file-name (car wt)))
                          wt))
                  (seq-filter (lambda (wt) (file-directory-p (car wt)))
                              (cdr worktrees)))))
    (unless choices (user-error "No existing linked worktrees in %s" (caar worktrees)))
    (let* ((choice (completing-read "Open worktree: " choices nil t))
           (wt (cdr (assoc choice choices)))
           (path (car wt)))
      (unless (and path (file-directory-p path))
        (user-error "Selected worktree is no longer available"))
      (rata-agent-worktree--switch-layout (or (cdr wt) path))
      ;; Never open the shell in the dedicated panel window.
      (when (window-parameter (selected-window) 'window-side)
        (select-window (rata-agent-center--main-window)))
      (let ((default-directory (file-name-as-directory path)))
        (call-interactively #'agent-shell-new-shell)))))

;;; ------------------------------------------------------------
;;; Finishing
;;; ------------------------------------------------------------

(defun rata-agent-worktree--buffers-in (path)
  "Live buffers visiting a file in PATH or with their directory there."
  (let ((root (file-name-as-directory (file-truename path))))
    (seq-filter (lambda (buf)
                  (let ((file (buffer-local-value 'buffer-file-name buf))
                        (dir (buffer-local-value 'default-directory buf)))
                    (or (and file (file-in-directory-p file root))
                        (and dir (not (file-remote-p dir))
                             (file-in-directory-p dir root)))))
                (buffer-list))))

(defun rata-agent-worktree--keep-transcripts (path main-root)
  "Copy agent-shell transcripts from worktree PATH into MAIN-ROOT's.
A name already taken there gets the worktree's directory name appended."
  (let ((from (expand-file-name ".agent-shell/transcripts" path))
        (to (expand-file-name ".agent-shell/transcripts" main-root)))
    (when (file-directory-p from)
      (make-directory to t)
      (dolist (file (directory-files from t directory-files-no-dot-files-regexp))
        (let ((target (expand-file-name (file-name-nondirectory file) to)))
          (when (file-exists-p target)
            (setq target (expand-file-name
                          (format "%s-%s.%s" (file-name-base file)
                                  (file-name-nondirectory path)
                                  (or (file-name-extension file) ""))
                          to)))
          (copy-file file target nil t))))))

(defun rata-agent-worktree-finish-at (dir)
  "Remove the agent worktree containing DIR, its shells and its layout.
Refuses while anything would be lost; asks before acting, and again
before deleting the branch."
  (let* ((wt (or (rata-agent-worktree--at dir)
                 (user-error "Not in a git worktree: %s" dir)))
         (path (car wt))
         (branch (cdr wt))
         (main-root (car (car (rata-agent-worktree--list dir))))
         (base (and branch (rata-agent-worktree--base main-root branch))))
    (when (file-equal-p path main-root)
      (user-error "%s is the main checkout, not an agent worktree" path))
    (unless base
      (user-error "%s was not created by rata-agent-worktree-new; finish it by hand" path))
    (let ((status (rata-agent-worktree--git! path "status" "--porcelain")))
      (unless (string-empty-p status)
        (user-error "%s has uncommitted or untracked files:\n%s" branch status)))
    (when-let* ((unsaved (seq-filter (lambda (b) (and (buffer-file-name b)
                                                       (buffer-modified-p b)))
                                     (rata-agent-worktree--buffers-in path))))
      (user-error "Unsaved buffers in %s: %s" branch
                  (mapconcat #'buffer-name unsaved ", ")))
    (unless (zerop (car (rata-agent-worktree--git
                         main-root "merge-base" "--is-ancestor" branch base)))
      (user-error "%s is not merged into %s" branch base))
    (when (y-or-n-p (format "Finish %s: kill its shells and layout, remove %s? "
                            branch (abbreviate-file-name path)))
      (let ((default-directory (file-name-as-directory main-root)))
        (rata-agent-run-hook-safely
         'rata-agent-worktree-before-finish-functions path branch base)
        ;; Already asked, and nothing unsaved: no per-buffer questions.
        (let (kill-buffer-query-functions)
          (mapc #'kill-buffer (rata-agent-worktree--buffers-in path)))
        (rata-agent-worktree--keep-transcripts path main-root)
        (when (and (bound-and-true-p persp-mode) (member branch (persp-names)))
          (persp-kill branch t))
        (rata-agent-worktree--git! main-root "worktree" "remove" path)
        (rata-agent-run-hook-safely 'rata-agent-worktree-finished-hook path branch base)
        (if (y-or-n-p (format "Also delete branch %s (merged into %s)? " branch base))
            (progn (rata-agent-worktree--git! main-root "branch" "-d" branch)
                   (message "Removed %s and deleted %s" (abbreviate-file-name path) branch))
          (message "Removed %s; branch %s kept" (abbreviate-file-name path) branch))))))

(defun rata-agent-worktree--read (dir)
  "Pick one of the agent worktrees of DIR's repository."
  (let* ((main-root (or (car (car (rata-agent-worktree--list dir)))
                        (user-error "Not in a git repository: %s" dir)))
         (own (seq-filter (lambda (wt) (and (cdr wt)
                                            (rata-agent-worktree--base main-root (cdr wt))))
                          (cdr (rata-agent-worktree--list dir)))))
    (unless own (user-error "No agent worktrees in %s" main-root))
    (car (rassoc (completing-read "Finish worktree: " (mapcar #'cdr own) nil t)
                 own))))

(defun rata-agent-worktree-finish ()
  "Finish an agent worktree: the panel line's, the current one, or one picked."
  (interactive)
  (let* ((dir (rata-agent-worktree--context-dir))
         (wt (rata-agent-worktree--at dir))
         (main-root (car (car (rata-agent-worktree--list dir)))))
    (rata-agent-worktree-finish-at
     (if (and wt (not (file-equal-p (car wt) main-root)))
         (car wt)
       (rata-agent-worktree--read dir)))))

;;; ------------------------------------------------------------
;;; The panel
;;; ------------------------------------------------------------

(defun rata-agent-worktree-project-label (dir)
  "`repo ⎇ branch' when DIR is in a git repository or worktree, else nil.
On `rata-agent-center-project-label-functions'."
  (unless (file-remote-p dir)
    (when-let* ((list (rata-agent-worktree--list dir))
                (main-root (car (car list)))
                (name (file-name-nondirectory (directory-file-name main-root)))
                (repo (if (string-empty-p name) main-root name))
                (wt (rata-agent-worktree--at dir))
                (branch (or (cdr wt) "(detached)")))
      (format "%s ⎇ %s" repo branch))))

(add-hook 'rata-agent-center-project-label-functions #'rata-agent-worktree-project-label)

(with-eval-after-load 'evil
  (evil-define-key* 'normal rata-agent-center-mode-map
    (kbd "C") #'rata-agent-worktree-new
    (kbd "X") #'rata-agent-worktree-finish))

(with-eval-after-load 'general
  (rata-leader
    :states '(normal visual)
    "aisw" '(:ignore t :which-key "worktrees")
    "aiswn" '(rata-agent-worktree-new :which-key "new worktree")
    "aiswf" '(rata-agent-worktree-finish :which-key "finish worktree")
    "aiswo" '(rata-agent-worktree-open :which-key "open worktree")))

(provide 'init-agent-worktree)
;;; init-agent-worktree.el ends here
