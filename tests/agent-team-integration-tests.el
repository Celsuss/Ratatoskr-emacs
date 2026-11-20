;;; -*- lexical-binding: t; -*-
;;; agent-team-integration-tests.el --- Accepted integration in temporary repos

(require 'rata-agent-team-integration)

(defun rata-team-test--reviewed (&optional commands)
  "Prepare reviewed edits using fake Beads and real Git/checks, never a model."
  (when commands (setq rata-team-verify-commands commands))
  (cl-letf (((symbol-function 'rata-team-status) #'ignore)
            ((symbol-function 'rata-team-acp-check) #'ignore)
            ((symbol-function 'yes-or-no-p) (lambda (&rest _) t))
            ((symbol-function 'rata-team--launch) #'ignore))
    (rata-team-dispatch)
    (rata-team-test--wait (lambda () (rata-team--get :issue)))
    (rata-team-start)
    (rata-team-test--wait (lambda () (equal "developing" (rata-team--get :stage))))
    (with-temp-file (expand-file-name "tracked.txt" (rata-team--get :worktree)))
    (with-temp-file (expand-file-name "new.txt" (rata-team--get :worktree)) (insert "accepted\n"))
    (rata-team--put :stage "verifying")
    (rata-team--verify nil)
    (rata-team-test--wait (lambda () (equal "reviewing" (rata-team--get :stage))))
    (rata-team--put :review '(:status "pass" :findings nil))
    (rata-team--put :stage "awaiting-human")
    (rata-team--save "fixture-reviewed")))

(defun rata-team-test--accept-and-wait (stage &optional no-prompt)
  (let ((prompts 0))
    (cl-letf (((symbol-function 'yes-or-no-p)
               (lambda (&rest _) (cl-incf prompts) t))
              ((symbol-function 'rata-team-acp-start)
               (lambda (&rest _) (ert-fail "Integration started a paid agent"))))
      (rata-team-accept)
      (rata-team-test--wait (lambda () (equal stage (rata-team--get :stage))))
      (should (= (if no-prompt 0 1) prompts)))))

(ert-deftest rata-test-team-integrates-exact-reviewed-tree-and-closes ()
  (rata-team-test--with-project
   (rata-team-test--reviewed)
   (let ((worktree (rata-team--get :worktree)))
     ;; Include a binary, executable and a deletion in the accepted tree.
     (delete-file (expand-file-name "tracked.txt" worktree))
     (with-temp-file (expand-file-name "binary.dat" worktree)
       (set-buffer-multibyte nil) (insert "a\0b\377"))
     (with-temp-file (expand-file-name "script" worktree) (insert "#!/bin/sh\nexit 0\n"))
     (set-file-modes (expand-file-name "script" worktree) #o755)
     (rata-team--freeze)
     (rata-team-test--accept-and-wait "closed")
     (should (equal "complete" (rata-team--get :integration-phase)))
     (should-not (file-exists-p (expand-file-name "tracked.txt" repo)))
     (should (file-exists-p (expand-file-name "binary.dat" repo)))
     (should (file-executable-p (expand-file-name "script" repo)))
     (should (string-prefix-p "100755 " (rata-team--git repo "ls-files" "--stage" "--" "script")))
     (should (equal (rata-team-integration--git "rev-parse" "HEAD")
                    (string-trim (rata-team--git repo "rev-parse" "HEAD"))))
     (should (string-empty-p (rata-team--git repo "status" "--porcelain")))
     (should (= 0 (plist-get (car (rata-team--get :integration-verification)) :exit)))
     (should (equal "closed" (plist-get (plist-get (rata-team-test--state) :issue) :status)))
     (should-not (file-exists-p (rata-team--lock-path))))))

(ert-deftest rata-test-team-integration-refuses-changed-source-and-target ()
  (dolist (change '(source dirty-target moved-target lost-claim))
    (rata-team-test--with-project
     (rata-team-test--reviewed)
     (pcase change
       ('source
        (with-temp-file (expand-file-name "new.txt" (rata-team--get :worktree)))
        (should-error (rata-team-accept)))
       ('dirty-target (with-temp-file (expand-file-name "unrelated.txt" repo)))
       ('moved-target
        (rata-team--git repo "commit" "--allow-empty" "-qm" "unrelated advance"))
       ('lost-claim
        (let ((state (rata-team-test--state)))
          (rata-team--write-json
           (getenv "FAKE_TEAM_BD_STATE")
           (plist-put state :issue (plist-put (plist-get state :issue) :assignee "other"))))))
     (unless (eq change 'source)
       (rata-team-test--accept-and-wait "failed" (eq change 'lost-claim)))
     (should-not (file-exists-p (expand-file-name "new.txt" repo)))
     (should-not (equal "closed" (plist-get (plist-get (rata-team-test--state) :issue) :status))))))

(ert-deftest rata-test-team-integration-rejects-commit-hook-edit ()
  (rata-team-test--with-project
   (rata-team-test--reviewed)
   (let ((hook (expand-file-name ".git/hooks/pre-commit" repo)))
     (with-temp-file hook
       (insert "#!/bin/sh\nprintf 'hook changed source\\n' > new.txt\ngit add -- new.txt\n"))
     (set-file-modes hook #o755))
   (rata-team-test--accept-and-wait "failed")
   (should (equal (rata-team--get :base-commit)
                  (string-trim (rata-team--git repo "rev-parse" "HEAD"))))
   (should (equal "in_progress" (plist-get (plist-get (rata-team-test--state) :issue) :status)))))

(ert-deftest rata-test-team-integration-target-failure-recovers-after-restart ()
  (rata-team-test--with-project
   (let* ((flag (expand-file-name "allow-target" scratch))
          (command (list "python3" "-c"
                         "from pathlib import Path; import sys; sys.exit(0 if Path('.git').is_file() or Path(sys.argv[1]).exists() else 7)"
                         flag)))
     (rata-team-test--reviewed (list command))
     (rata-team-test--accept-and-wait "failed")
     (should (= 7 (plist-get (car (rata-team--get :integration-verification)) :exit)))
     (should (equal "in_progress" (plist-get (plist-get (rata-team-test--state) :issue) :status)))
     (let ((commit (rata-team--get :integration-commit))
           (path (expand-file-name "run.json" (rata-team--get :directory))))
       (with-temp-file flag)
       (setq rata-team--run nil)
       (cl-letf (((symbol-function 'completing-read) (lambda (&rest _) path))
                 ((symbol-function 'yes-or-no-p) (lambda (&rest _) (ert-fail "Recovery asked for approval"))))
         (rata-team--recover)
         (rata-team-integrate)
         (rata-team-test--wait (lambda () (equal "closed" (rata-team--get :stage)))))
       (should (equal commit (string-trim (rata-team--git repo "rev-parse" "HEAD"))))
       (should (equal "2" (string-trim (rata-team--git repo "rev-list" "--count" "HEAD"))))))))

(ert-deftest rata-test-team-integration-finishes-legacy-closed-committed-run ()
  (rata-team-test--with-project
   (rata-team-test--reviewed)
   (rata-team-integration--git "add" "--all")
   (rata-team-integration--git "commit" "-qm" "operator accepted commit")
   (let ((state (rata-team-test--state)))
     (rata-team--write-json
      (getenv "FAKE_TEAM_BD_STATE")
      (plist-put state :issue (plist-put (plist-get state :issue) :status "closed"))))
   (rata-team--put :stage "closed")
   (rata-team-integrate)
   (rata-team-test--wait (lambda () (equal "complete" (rata-team--get :integration-phase))))
   (should (equal (rata-team-integration--git "rev-parse" "HEAD")
                  (string-trim (rata-team--git repo "rev-parse" "HEAD"))))
   (should (= 1 (cl-count-if (lambda (args) (member "update" args))
                             (plist-get (rata-team-test--state) :calls))))))

(ert-deftest rata-test-team-integration-reconciles-uncertain-closure ()
  (rata-team-test--with-project
   (rata-team-test--reviewed)
   (let ((state (rata-team-test--state)))
     (rata-team--write-json (getenv "FAKE_TEAM_BD_STATE") (plist-put state :uncertain_close t)))
   (rata-team-test--accept-and-wait "failed")
   (should (equal "closed" (plist-get (plist-get (rata-team-test--state) :issue) :status)))
   (rata-team-integrate)
   (rata-team-test--wait (lambda () (equal "closed" (rata-team--get :stage))))
   (should (= 2 (cl-count-if (lambda (args) (member "update" args))
                             (plist-get (rata-team-test--state) :calls))))))

(ert-deftest rata-test-team-integration-target-check-cannot-alter-reviewed-tree ()
  (rata-team-test--with-project
   (rata-team-test--reviewed
    '(("python3" "-c" "from pathlib import Path; Path('unexpected.txt').touch() if Path('.git').is_dir() else None")))
   (rata-team-test--accept-and-wait "failed")
   (should (file-exists-p (expand-file-name "unexpected.txt" repo)))
   (should (equal "in_progress" (plist-get (plist-get (rata-team-test--state) :issue) :status)))
   (should (file-exists-p (rata-team--lock-path)))))

(ert-deftest rata-test-team-acceptance-rechecks-after-confirmation ()
  (dolist (change '(source epoch))
    (rata-team-test--with-project
     (rata-team-test--reviewed)
     (let (prompted)
       (cl-letf (((symbol-function 'yes-or-no-p)
                  (lambda (&rest _)
                    (setq prompted t)
                    (if (eq change 'source)
                        (with-temp-file (expand-file-name "new.txt" (rata-team--get :worktree)))
                      (rata-team--put :epoch (1+ (rata-team--get :epoch))))
                    t)))
         (rata-team-accept)
         (rata-team-test--wait (lambda () prompted))
         (should-not (rata-team--get :accepted-fingerprint))
         (should (equal (if (eq change 'source) "failed" "awaiting-human")
                        (rata-team--get :stage)))
         (should (equal (rata-team--get :base-commit)
                        (string-trim (rata-team--git repo "rev-parse" "HEAD")))))))))

;;; agent-team-integration-tests.el ends here
