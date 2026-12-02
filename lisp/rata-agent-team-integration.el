;;; -*- lexical-binding: t; -*-
;;; rata-agent-team-integration.el --- Integrate the exact accepted team result

;;; Commentary:
;; Only acceptance starts this local pipeline.  No agent, reset, rebase, push
;; or worktree deletion is involved.  Every failure leaves evidence and work.

;;; Code:
(require 'rata-agent-team)

(defun rata-team-integration--git (&rest args)
  (string-trim (apply #'rata-team--git (rata-team--get :worktree) args)))

(defun rata-team-integration--write-bytes (path bytes)
  (let ((coding-system-for-write 'no-conversion))
    (with-temp-file path
      (set-buffer-multibyte nil)
      (insert bytes))))

(defun rata-team-integration--tree (snapshot &optional frozen)
  "Return SNAPSHOT's Git tree using a private index.
FROZEN reconstructs immutable evidence from its diff and new-file bytes;
otherwise read the current worktree.  The real index is never changed."
  (let* ((scratch (make-temp-file "rata-team-tree-" t))
         (process-environment (copy-sequence process-environment)))
    (unwind-protect
        (progn
          (setenv "GIT_INDEX_FILE" (expand-file-name "index" scratch))
          (rata-team-integration--git "read-tree" (if frozen (rata-team--get :base-commit) "HEAD"))
          (if frozen
              (let ((patch (base64-decode-string (plist-get snapshot :diff))))
                (unless (string-empty-p patch)
                  (rata-team-integration--write-bytes (expand-file-name "change.patch" scratch) patch)
                  (rata-team-integration--git "apply" "--cached" "--binary" "--whitespace=nowarn"
                                            (expand-file-name "change.patch" scratch)))
                (dolist (file (plist-get snapshot :files))
                  (let* ((name (plist-get file :name))
                         (link (plist-get file :link))
                         (mode (if link "120000"
                                 (if (zerop (logand (plist-get file :mode) #o111)) "100644" "100755")))
                         (path (expand-file-name "blob" scratch)))
                    (unless (and (stringp name) (not (file-name-absolute-p name))
                                 (not (member ".." (split-string name "/")))
                                 (not (member ".git" (split-string name "/"))))
                      (error "Invalid frozen file path"))
                    (rata-team-integration--write-bytes
                     path (if link (encode-coding-string link 'utf-8-unix)
                            (base64-decode-string (plist-get file :content))))
                    (rata-team-integration--git "update-index" "--add" "--cacheinfo" mode
                                              (rata-team-integration--git "hash-object" "-w" path) name))))
            (rata-team-integration--git "add" "--update" "--" ".")
            (dolist (file (plist-get snapshot :files))
              (rata-team-integration--git "add" "--" (plist-get file :name))))
          (rata-team-integration--git "write-tree"))
      (delete-directory scratch t))))

(defun rata-team-integration--source ()
  "Require the current source tree to equal accepted evidence, even after commit."
  (unless (equal (rata-team--get :accepted-fingerprint) (rata-team--get :fingerprint))
    (error "Acceptance no longer matches the reviewed evidence"))
  (let* ((frozen (rata-team--read-evidence))
         (snapshot (rata-team--snapshot))
         (expected (rata-team-integration--tree frozen t))
         (actual (rata-team-integration--tree snapshot)))
    (unless (and (equal expected actual)
                 (equal (rata-team--snapshot-hash snapshot)
                        (rata-team--snapshot-hash (rata-team--snapshot))))
      (error "Source changed since acceptance; retain the worktree for review"))
    (rata-team--put :integration-tree expected)
    snapshot))

(defun rata-team-integration--target (heads)
  "Require a clean, saved target on the recorded branch, at one of HEADS."
  (let ((root (rata-team--get :root)))
    (dolist (buffer (buffer-list))
      (when-let* ((file (buffer-file-name buffer)))
        (when (and (buffer-modified-p buffer) (file-in-directory-p file root))
          (error "Save project buffer %s before integration" (buffer-name buffer)))))
    (unless (and (equal (rata-team--clean-source root) (rata-team--get :base))
                 (member (string-trim (rata-team--git root "rev-parse" "HEAD")) heads))
      (error "Integration target changed branch or HEAD; inspect manually"))))

(defun rata-team-integration--owned (continuation)
  "Check database, requirements and exact expected owner/status before CONTINUATION."
  (rata-team--bd
   '("where")
   (lambda (where)
     (unless (equal (file-truename (plist-get where :path)) (rata-team--get :workspace))
       (error "Beads workspace changed before integration"))
     (rata-team--bd
      (list "show" (plist-get (rata-team--get :issue) :id))
      (lambda (issues)
        (let ((issue (car issues)))
          (unless (and (equal (plist-get issue :assignee) (rata-team--get :actor))
                       (member (plist-get issue :status)
                               (cond ((rata-team--get :integration-issue-was-closed) '("closed"))
                                     ((rata-team--get :integration-closing) '("closed" "in_progress"))
                                     (t '("in_progress"))))
                       (equal (rata-team--issue-fingerprint issue) (rata-team--get :issue-hash)))
            (error "Task requirements, ownership or status changed before integration"))
          (when (equal (plist-get issue :status) "closed")
            (rata-team--put :integration-issue-was-closed t)))
        (funcall continuation))))))

(defun rata-team-integration-start ()
  "Integrate accepted work, including explicitly selected legacy accepted/closed runs."
  (unless (and (or (member (rata-team--get :stage) '("accepted" "closed"))
                   (and (rata-team--get :accepted-fingerprint)
                        (member (rata-team--get :stage) '("failed" "stopped" "integrating"))))
               (rata-team--verified-p)
               (equal (plist-get (rata-team--get :review) :status) "pass"))
    (user-error "Integration requires an accepted, verified and reviewed result"))
  (when (or (process-live-p rata-team--process)
            (and (buffer-live-p rata-team--shell) (not rata-team--role-finished)))
    (user-error "Wait for the current team operation to finish"))
  (when (and (equal (rata-team--get :stage) "closed")
             (not (rata-team--get :accepted-fingerprint)))
    (rata-team--put :integration-issue-was-closed t))
  (unless (rata-team--get :accepted-fingerprint)
    (rata-team--put :accepted-fingerprint (rata-team--get :fingerprint)))
  (rata-team--put :epoch (1+ (rata-team--get :epoch)))
  (rata-team--put :paused nil)
  (setq rata-team--pending nil)
  (rata-team--put :error nil)
  (rata-team--put :stage "integrating")
  (rata-team--put :integration-phase "preparing")
  (rata-team--put :integration-attempt (1+ (or (rata-team--get :integration-attempt) 0)))
  (rata-team--put :integration-verification nil)
  (rata-team--put :integration-started (float-time))
  (rata-team--save "integration-intent")
  (when (timerp rata-team--deadline-timer) (cancel-timer rata-team--deadline-timer))
  (let ((id (rata-team--get :id)) (epoch (rata-team--get :epoch)))
    (setq rata-team--deadline-timer
          (run-at-time (rata-team--get :stage-timeout) nil
                       (lambda () (when (rata-team--current-p id epoch)
                                    (rata-team--fail "Local integration time limit reached"))))))
  (rata-team-integration--owned
   (lambda ()
     (rata-team--lock)
     (rata-team-integration--prepare))))

(defun rata-team-integration--prepare ()
  "Stage only reviewed files, then create or reuse the exact integration commit."
  (let* ((snapshot (rata-team-integration--source))
         (base (rata-team--get :base-commit))
         (head (rata-team-integration--git "rev-parse" "HEAD")))
    (unless (equal (rata-team-integration--git "symbolic-ref" "--short" "HEAD")
                   (rata-team--get :branch))
      (error "Task branch changed before integration"))
    (rata-team-integration--target (delq nil (list base (rata-team--get :integration-commit))))
    (if (and (equal head base)
             (not (equal (rata-team-integration--git "rev-parse" "HEAD^{tree}")
                         (rata-team--get :integration-tree))))
        (progn
          (rata-team-integration--git "add" "--update" "--" ".")
          (dolist (file (plist-get snapshot :files))
            (rata-team-integration--git "add" "--" (plist-get file :name)))
          (unless (equal (rata-team-integration--git "write-tree") (rata-team--get :integration-tree))
            (error "Index changed before integration commit"))
          (rata-team--save "integration-commit-intent")
          (rata-team--exec
           (rata-team--get :worktree)
           (list "git" "commit" "-m" (format "Implement %s: %s"
                                             (plist-get (rata-team--get :issue) :id)
                                             (plist-get (rata-team--get :issue) :title)))
           (lambda (code output)
             (unless (zerop code) (error "Integration commit failed: %s" output))
             (rata-team-integration--commit-ready))
           (rata-team--get :stage-timeout)))
      (rata-team-integration--commit-ready))))

(defun rata-team-integration--commit-ready ()
  "Reject hook/source/history changes before the fast-forward."
  (rata-team-integration--source)
  (let* ((head (rata-team-integration--git "rev-parse" "HEAD"))
         (base (rata-team--get :base-commit)))
    (unless (and (string-empty-p (rata-team-integration--git "status" "--porcelain"))
                 (equal (rata-team-integration--git "rev-parse" "HEAD^{tree}")
                        (rata-team--get :integration-tree))
                 (or (equal head base)
                     (equal (rata-team-integration--git "rev-list" "--parents" "-n" "1" "HEAD")
                            (concat head " " base))))
      (error "Task history or commit differs from reviewed result; inspect manually"))
    (rata-team--put :integration-commit head)
    (rata-team--save "integration-commit-ready")
    (rata-team-integration--owned
     (lambda ()
       (rata-team-integration--target (list base head))
       (rata-team-integration--source)
       (rata-team--save "integration-merge-intent")
       (rata-team--exec
        (rata-team--get :root) (list "git" "merge" "--ff-only" head)
        (lambda (code output)
          (unless (zerop code) (error "Integration fast-forward failed: %s" output))
          (rata-team-integration--target (list head))
          (rata-team--put :integration-phase "verification")
          (rata-team--save "integration-merged")
          (setq rata-team--verify-pending (copy-tree (rata-team--get :commands)))
          (rata-team-integration--verify-next))
        (rata-team--get :stage-timeout))))))

(defun rata-team-integration--verify-next ()
  "Verify the integrated target, and close only after all checks pass."
  (rata-team-integration--target (list (rata-team--get :integration-commit)))
  (if-let* ((command (pop rata-team--verify-pending)))
      (let* ((started (float-time))
             (file (expand-file-name
                    (format "integration-%d-%d.log" (rata-team--get :integration-attempt)
                            (length (rata-team--get :integration-verification)))
                    (rata-team--get :directory))))
        (rata-team--exec
         (rata-team--get :root) command
         (lambda (code output)
           (with-temp-file file (insert output))
           (rata-team--put :integration-verification
                           (append (rata-team--get :integration-verification)
                                   (list (list :command command :exit code :log file
                                               :seconds (- (float-time) started)))))
           (rata-team--save "integration-verification-result")
           (unless (zerop code)
             (error "Integrated target verification failed; retain commit and claim"))
           (rata-team-integration--verify-next))
         (rata-team--get :stage-timeout)))
    (rata-team-integration--owned
     (lambda ()
       (rata-team-integration--target (list (rata-team--get :integration-commit)))
       (rata-team--put :integration-closing t)
       (rata-team--save "integration-close-intent")
       (if (rata-team--get :integration-issue-was-closed)
           (rata-team-integration--finished)
         (rata-team--bd
          (list "update" (plist-get (rata-team--get :issue) :id)
                "--if-assignee" (rata-team--get :actor) "--if-status" "in_progress"
                "--status" "closed")
          (lambda (_) (rata-team-integration--finished)) t))))))

(defun rata-team-integration--finished ()
  (rata-team-integration--target (list (rata-team--get :integration-commit)))
  (rata-team--put :stage "closed")
  (rata-team--put :integration-phase "complete")
  (rata-team--save "integrated-verified-closed")
  (when (timerp rata-team--deadline-timer) (cancel-timer rata-team--deadline-timer))
  (rata-team--unlock)
  (message "Team finished: integrated into %s, target checks passed, task closed"
           (rata-team--get :base)))

(provide 'rata-agent-team-integration)
;;; rata-agent-team-integration.el ends here
