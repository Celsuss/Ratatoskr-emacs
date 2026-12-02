;;; -*- lexical-binding: t; -*-
;;; agent-tasks-tests.el --- Task-driven agents using only fixture data

(require 'ert)
(require 'cl-lib)
(require 'rata-agent-tasks nil t)

(ert-deftest rata-test-agent-task-repo-and-prompt-builders ()
  "Explicit properties beat Jira memory; builders retain task and issue context."
  (should (equal (rata-agent-task-repo "/tmp/explicit" "ABC-1" '(("ABC" . "/tmp/remembered")))
                 "/tmp/explicit"))
  (should (equal (rata-agent-task-repo nil "ABC-1" '(("ABC" . "/tmp/remembered")))
                 "/tmp/remembered"))
  (should-not (rata-agent-task-repo nil nil '(("ABC" . "/tmp/remembered"))))
  (let* ((issue '((key . "ABC-1") (fields (summary . "Fix parser")
                                         (description . "Accept escaped strings"))))
         (org (rata-agent-prompt-from-org
               (list :title "Parser task" :parents '("Project" "Milestone")
                     :body "Keep old behavior" :jira issue)))
         (jira (rata-agent-prompt-from-jira issue)))
    (dolist (text '("Project" "Milestone" "Parser task" "Keep old behavior" "Accept escaped strings"))
      (should (string-match-p text org)))
    (should (string-match-p "ABC-1" jira))
    (should (string-match-p "Fix parser" jira))
    (should (string-match-p "Accept escaped strings" jira)))
  (should (string-match-p
           "Cloud description"
           (rata-agent-prompt-from-jira
            '((key . "ABC-2") (fields (summary . "Cloud issue")
                                     (description (type . "doc")
                                                  (content . [((type . "paragraph")
                                                               (content . [((type . "text")
                                                                            (text . "Cloud description"))]))]))))))))

(ert-deftest rata-test-agent-task-org-inheritance ()
  "REPO resolves from heading, ancestor and file properties in real Org buffers."
  (with-temp-buffer
    (insert "#+PROPERTY: REPO /tmp/file-repo\n* File task\nDetails\n* Project\n:PROPERTIES:\n:REPO: /tmp/project-repo\n:END:\n** Parent task\nBody\n** Override\n:PROPERTIES:\n:REPO: /tmp/task-repo\n:END:\nMore\n")
    (org-mode)
    (dolist (pair '(("File task" . "/tmp/file-repo") ("Parent task" . "/tmp/project-repo")
                    ("Override" . "/tmp/task-repo")))
      (goto-char (point-min))
      (search-forward (car pair))
      (let ((entry (rata-agent-task--org-entry)))
        (should (equal (plist-get entry :repo) (cdr pair)))
        (when (equal (car pair) "Parent task")
          (should (equal (plist-get entry :parents) '("Project"))))))))

(ert-deftest rata-test-agent-task-default-branch-and-explicit-base ()
  "Branch selection is local; explicit bases preserve background callers."
  (rata-test-agent-worktree--with-repo
    (should (equal (rata-agent-worktree-default-base repo) "main"))
    (rata-test-agent-worktree--git repo "branch" "trunk")
    (rata-test-agent-worktree--git repo "update-ref" "refs/remotes/origin/trunk" "HEAD")
    (rata-test-agent-worktree--git repo "symbolic-ref" "refs/remotes/origin/HEAD" "refs/remotes/origin/trunk")
    (should (equal (rata-agent-worktree-default-base repo) "trunk"))
    (rata-test-agent-worktree--git repo "checkout" "-qb" "feature")
    (write-region "feature\n" nil (expand-file-name "f.txt" repo))
    (rata-test-agent-worktree--git repo "commit" "-qam" "feature")
    (let ((worktree (rata-agent-worktree-create repo "agent/from-main" t "main")))
      (should (equal (rata-test-agent-worktree--git worktree "rev-parse" "HEAD")
                     (rata-test-agent-worktree--git repo "rev-parse" "main")))
      (should (equal (rata-agent-worktree--base repo "agent/from-main") "main")))
    (let ((worktree (rata-agent-worktree-create repo "agent/current-background" t)))
      (should (equal (rata-agent-worktree--base repo "agent/current-background") "feature"))
      (should (file-directory-p worktree))))
  (rata-test-agent-worktree--with-repo
    (rata-test-agent-worktree--git repo "branch" "-m" "master")
    (should (equal (rata-agent-worktree-default-base repo) "master"))
    (rata-test-agent-worktree--git repo "branch" "-m" "unconventional")
    (should-error (rata-agent-worktree-default-base repo) :type 'user-error)))

(ert-deftest rata-test-agent-task-manual-base-prefix ()
  "Manual commands default to the default branch; prefix selects current."
  (rata-test-agent-worktree--with-repo
    (rata-test-agent-worktree--git repo "checkout" "-qb" "feature")
    (let ((rata-agent-worktree-base 'default) (calls nil))
      (cl-letf (((symbol-function 'read-string) (lambda (&rest _) "agent/fixture"))
                ((symbol-function 'rata-agent-worktree-create)
                 (lambda (&rest args) (push args calls))))
        (rata-agent-worktree-new "fixture")
        (rata-agent-worktree-new "fixture" t))
      (should (equal (mapcar (lambda (args) (nth 3 args)) (nreverse calls)) '("main" "feature"))))))

(ert-deftest rata-test-agent-task-initial-prompt-and-writeback ()
  "Readiness inserts once, without submitting; the first session ID is written later."
  (rata-test-agent-worktree--with-repo
    (rata-test-agent-center--with-registry
      (let ((rata-agent-worktree--pending-starts (make-hash-table :test #'equal))
            (shell nil) (inserted nil))
        (unwind-protect
            (with-temp-buffer
              (insert "* TODO Fixture task\nKeep this body.\n")
              (org-mode)
              (goto-char (point-min))
              (let ((origin (rata-agent-task--origin)))
                (cl-letf (((symbol-function 'agent-shell-new-shell)
                           (lambda ()
                             (interactive)
                             (let ((directory default-directory))
                               (setq shell (generate-new-buffer " *task-agent*"))
                               (with-current-buffer shell
                                 (setq-local major-mode 'agent-shell-mode
                                             default-directory directory
                                             agent-shell--state '((:client . fixture-client) (:session)))
                                 (rata-agent-center--add-entry shell :state 'starting))
                               shell)))
                          ((symbol-function 'rata-agent-worktree--switch-layout) #'ignore)
                          ((symbol-function 'agent-shell-insert)
                           (lambda (&rest args) (push args inserted)))
                          ((symbol-function 'rata-agent-center--panel-windows) #'ignore))
                  (rata-agent-worktree-create repo "agent/fixture-task" nil "main" "Task prompt" origin)
                  (should (equal (org-entry-get nil "AGENT_BRANCH") "agent/fixture-task"))
                  (should-not inserted)
                  (rata-agent-center--handle-event shell (rata-test-agent-center--ev 'prompt-ready))
                  (rata-agent-center--render)
                  (should (= (length inserted) 1))
                  (should (eq (plist-get (car inserted) :shell-buffer) shell))
                  (should-not (plist-get (car inserted) :submit))
                  (should (equal (plist-get (car inserted) :text) "Task prompt"))
                  (with-current-buffer shell
                    (setf (alist-get :session agent-shell--state) '((:id . "first-session"))))
                  (rata-agent-center--handle-event shell (rata-test-agent-center--ev 'session-selected))
                  (with-current-buffer shell
                    (setf (alist-get :session agent-shell--state) '((:id . "later-session"))))
                  (rata-agent-center--handle-event shell (rata-test-agent-center--ev 'session-selected))
                  (rata-agent-center--render)
                  (rata-agent-center--render)
                  (should (= (length inserted) 1))
                  (should (equal (org-entry-get nil "AGENT_SESSION") "first-session"))
                  (should (= (hash-table-count rata-agent-worktree--pending-starts) 0))
                  (should (string-match-p "Keep this body" (buffer-string))))))
          (when (buffer-live-p shell) (kill-buffer shell)))))))

(ert-deftest rata-test-agent-task-invalid-property-does-not-pick ()
  "An explicit invalid repository refuses without substituting a project pick."
  (with-temp-buffer
    (insert "* Task\n:PROPERTIES:\n:REPO: /definitely-not-a-fixture-repo/\n:END:\n")
    (org-mode)
    (goto-char (point-min))
    (cl-letf (((symbol-function 'completing-read)
               (lambda (&rest _) (ert-fail "Invalid REPO fell back to project picker"))))
      (should-error (rata-agent-task-start-org) :type 'user-error))))

(ert-deftest rata-test-agent-task-org-command-context ()
  "An Org/Jira task passes the complete prompt and origin, without Jira writes."
  (rata-test-agent-worktree--with-repo
    (with-temp-buffer
      (insert (format "* Goal\n** TODO Fix task\n:PROPERTIES:\n:REPO: %s\n:JIRA: ABC-1\n:END:\nAcceptance details\n" repo))
      (org-mode)
      (goto-char (point-min))
      (search-forward "Fix task")
      (let (created)
        (cl-letf (((symbol-function 'rata-agent-task--jira-issue)
                   (lambda (_) '((key . "ABC-1") (fields (summary . "Issue") (description . "Jira detail")))))
                  ((symbol-function 'rata-agent-worktree-create)
                   (lambda (&rest args) (setq created args))))
          (rata-agent-task-start-org))
        (should (equal (nth 3 created) "main"))
        (should (string-prefix-p "agent/ABC-1-" (nth 1 created)))
        (should (string-match-p "Acceptance details" (nth 4 created)))
        (should (string-match-p "Jira detail" (nth 4 created)))
        (should (markerp (plist-get (nth 5 created) :marker)))))))

(ert-deftest rata-test-agent-task-startup-and-local-keys ()
  "Org and both Jira modes expose task start without replacing existing keys."
  (require 'jira-issues)
  (require 'jira-detail)
  (should (eq (rata-test--leader-lookup "SPC o r a") 'rata-agent-task-start-org))
  (with-temp-buffer
    (org-mode)
    (evil-normal-state)
    (should (eq (key-binding (kbd ", a")) 'rata-agent-task-start-org)))
  (dolist (mode '(jira-issues-mode jira-detail-mode))
    (with-temp-buffer
      (funcall mode)
      (should (eq (key-binding (kbd ", a")) 'rata-agent-task-start-jira))
      (should (eq evil-state 'normal)))))

(ert-deftest rata-test-agent-task-jira-linked-heading ()
  "Jira uses an existing heading's inherited repo and adds no headings."
  (rata-test-agent-worktree--with-repo
    (let* ((file (expand-file-name "tasks.org" repo))
           (issue '((key . "ABC-1") (fields (summary . "Issue") (description . "Issue detail"))))
           created visited)
      (write-region (format "* Goal\n:PROPERTIES:\n:REPO: %s\n:END:\n** Task\n:PROPERTIES:\n:JIRA: ABC-1\n:END:\nOrg detail\n" repo) nil file)
      (unwind-protect
          (with-temp-buffer
            (setq major-mode 'jira-issues-mode)
            (cl-letf (((symbol-function 'jira-utils-marked-item) (lambda () "ABC-1"))
                      ((symbol-function 'rata-jira--raw-issues-for) (lambda (_) (list issue)))
                      ((symbol-function 'rata-jira--org-file) (lambda () file))
                      ((symbol-function 'rata-agent-worktree-create) (lambda (&rest args) (setq created args)))
                      ((symbol-function 'completing-read) (lambda (&rest _) (ert-fail "Inherited REPO ignored"))))
              (rata-agent-task-start-jira))
            (should (file-equal-p (car created) repo))
            (should (string-match-p "Org detail" (nth 4 created)))
            (should (string-match-p "Issue detail" (nth 4 created)))
            (setq visited (marker-buffer (plist-get (nth 5 created) :marker)))
            (with-current-buffer visited
              (should (= (length (org-map-entries (lambda () 1))) 2))))
        (when (buffer-live-p visited) (kill-buffer visited))))))

(ert-deftest rata-test-agent-task-jira-missing-org-file ()
  "Looking for an imported task never creates its missing Org file."
  (let ((file (make-temp-name (expand-file-name "rata-no-task-" temporary-file-directory))))
    (cl-letf (((symbol-function 'rata-jira--org-file) (lambda () file))
              ((symbol-function 'find-file-noselect) (lambda (&rest _) (ert-fail "Visited missing Org file"))))
      (should-not (rata-agent-task--org-for-jira "ABC-1")))
    (should-not (file-exists-p file))))

(ert-deftest rata-test-agent-task-stale-origin-and-cancellation ()
  "Renamed headings refuse property writes, and disabling clears pending drafts."
  (with-temp-buffer
    (insert "* Original\nBody\n")
    (org-mode)
    (goto-char (point-min))
    (let ((origin (rata-agent-task--origin))
          (rata-agent-worktree--pending-starts (make-hash-table :test #'equal)))
      (delete-region (line-beginning-position) (line-end-position))
      (insert "* Different")
      (should-not (rata-agent-worktree--write-origin origin "AGENT_SESSION" "stale"))
      (should-not (string-match-p "AGENT_SESSION" (buffer-string)))
      (puthash "/tmp/fixture" '(:text "Never send") rata-agent-worktree--pending-starts)
      (rata-agent-worktree--cancel-starts)
      (should (= (hash-table-count rata-agent-worktree--pending-starts) 0)))))

(provide 'agent-tasks-tests)
