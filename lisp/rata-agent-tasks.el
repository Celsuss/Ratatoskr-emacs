;;; -*- lexical-binding: t; -*-
;;; rata-agent-tasks.el --- Explicit task to worktree agent entry points

;; Loaded only on request. Read the task the operator selected; never scan
;; private notes at startup, create a heading, send to Jira or submit a prompt.
(require 'cl-lib)
(require 'subr-x)
(require 'init-agent-worktree)

(declare-function org-back-to-heading "org")
(declare-function org-get-heading "org")
(declare-function org-entry-get "org")
(declare-function org-up-heading-safe "org")
(declare-function org-end-of-meta-data "org")
(declare-function org-end-of-subtree "org")
(declare-function org-before-first-heading-p "org")
(declare-function org-map-entries "org")
(declare-function jira-utils-marked-item "jira-utils")
(declare-function rata-jira--raw-issues-for "init-jira")
(declare-function rata-jira--org-file "init-jira")
(declare-function jira-api-call "jira-api")
(declare-function request-response-data "request")
(declare-function project-known-project-roots "project")
(autoload 'jira-doc-markup "jira-doc")
(defvar savehist-additional-variables)

(defvar rata-agent-task-jira-repositories nil
  "Jira project key -> last chosen repository, persisted locally by savehist.")
(with-eval-after-load 'savehist
  (add-to-list 'savehist-additional-variables 'rata-agent-task-jira-repositories))

(defconst rata-agent-task--jira-regexp "\\`\\([A-Z][A-Z0-9_]*\\)-[0-9]+\\'")

(defun rata-agent-task-repo (property jira-key remembered)
  "Repository from inherited PROPERTY, else JIRA-KEY's project in REMEMBERED.
Pure path expansion only: callers validate the selected repository."
  (let* ((key (and (stringp jira-key) (upcase jira-key)))
         (prefix (and key (string-match rata-agent-task--jira-regexp key) (match-string 1 key)))
         (property (and (stringp property) (not (string-blank-p property)) (string-trim property)))
         (value (or property (and prefix (cdr (assoc-string prefix remembered t))))))
    (when (and (stringp value) (not (string-blank-p value))) (expand-file-name value))))

(defun rata-agent-prompt-from-jira (issue)
  "Build a prompt from raw Jira ISSUE data, including Server or Cloud description."
  (let* ((fields (alist-get 'fields issue))
         (description (alist-get 'description fields)))
    (format "# Jira task %s: %s\n\n%s\n"
            (alist-get 'key issue) (or (alist-get 'summary fields) "")
            (if (stringp description) description
              (if description (jira-doc-markup description) "")))))

(defun rata-agent-prompt-from-org (entry)
  "Build a prompt from Org ENTRY, its parents, body and optional Jira data."
  (concat "# Task: " (plist-get entry :title) "\n\n"
          (when (plist-get entry :parents)
            (concat "## Parent goals\n\n" (string-join (plist-get entry :parents) " → ") "\n\n"))
          "## Task details\n\n" (or (plist-get entry :body) "") "\n"
          (when (plist-get entry :jira)
            (concat "\n" (rata-agent-prompt-from-jira (plist-get entry :jira))))))

(defun rata-agent-task--org-entry ()
  "Read the selected Org heading, inherited REPO, parents and detail."
  (unless (derived-mode-p 'org-mode) (user-error "Select an Org task heading"))
  (when (org-before-first-heading-p) (user-error "No Org task heading here"))
  (save-excursion
    (org-back-to-heading t)
    (let* ((title (org-get-heading t t t t))
           (repo (org-entry-get nil "REPO" t))
           (key (org-entry-get nil "JIRA" nil))
           (body (save-excursion
                   (org-end-of-meta-data t)
                   (let ((start (point)))
                     (org-end-of-subtree t t)
                     (string-trim (buffer-substring-no-properties start (point))))))
           (parents (save-excursion
                      (let (titles)
                        (while (org-up-heading-safe) (push (org-get-heading t t t t) titles))
                        titles))))
      (list :title title :repo repo :jira-key key :body body :parents parents))))

(defun rata-agent-task--origin ()
  "Marker and title identifying the existing Org heading."
  (save-excursion
    (org-back-to-heading t)
    (list :marker (copy-marker (point) t) :title (org-get-heading t t t t))))

(defun rata-agent-task--jira-key (key)
  "Canonical KEY, or a clear user error before any request."
  (let ((value (and (stringp key) (upcase (string-trim key)))))
    (unless (and value (string-match-p rata-agent-task--jira-regexp value))
      (user-error "Invalid Jira issue key: %s" key))
    value))

(defun rata-agent-task--jira-issue (key)
  "Fetch KEY's full summary and description, read-only and only on user request."
  (require 'jira-api)
  (let ((issue (request-response-data
                (jira-api-call "GET" (concat "issue/" (rata-agent-task--jira-key key))
                               :params '(("fields" . "summary,description")) :sync t))))
    (unless (alist-get 'key issue) (user-error "Jira returned no task for %s" key))
    issue))

(defun rata-agent-task--validate-repo (repo)
  "Return REPO's Git root; invalid resolved paths are never replaced by a picker."
  (unless (executable-find "git") (user-error "Agent tasks need git on PATH"))
  (when (or (file-remote-p repo) (not (file-directory-p repo)))
    (user-error "Task REPO is not a local Git repository: %s" repo))
  (let ((result (rata-agent-worktree--git repo "rev-parse" "--show-toplevel")))
    (unless (zerop (car result)) (user-error "Task REPO is not a Git repository: %s" repo))
    (file-name-as-directory (cdr result))))

(defun rata-agent-task--choose-repo (property key)
  "Return (ROOT . PICKED) from PROPERTY or an explicit project choice for KEY."
  (let ((resolved (rata-agent-task-repo property key rata-agent-task-jira-repositories)))
    ;; A remembered path is checked too, before offering it as the default.
    (when resolved (setq resolved (rata-agent-task--validate-repo resolved)))
    (if (and (stringp property) (not (string-blank-p property)))
        (cons resolved nil)
      (require 'project)
      (require 'projectile nil t)
      (let* ((known (and (boundp 'projectile-known-projects)
                         (symbol-value 'projectile-known-projects)))
             (choices (delete-dups (append (and resolved (list resolved)) known
                                            (project-known-project-roots))))
             (selected (if choices
                           (completing-read "Task repository: " choices nil t nil nil resolved)
                         (read-directory-name "Task repository: ")))
             (repo (rata-agent-task--validate-repo selected)))
        (when key
          (string-match rata-agent-task--jira-regexp key)
          (setf (alist-get (match-string 1 key) rata-agent-task-jira-repositories nil nil #'equal) repo))
        (cons repo t)))))

(defun rata-agent-task--branch (title key)
  "Task branch, preserving a canonical Jira KEY and the configured slug length."
  (if (not key) (rata-agent-worktree-branch-name title)
    (let* ((room (- rata-agent-worktree-slug-max (length key) 1))
           (slug (string-remove-prefix rata-agent-worktree-prefix
                                       (rata-agent-worktree-branch-name title))))
      (when (< room 1) (user-error "Worktree slug limit is too short for %s" key))
      (concat rata-agent-worktree-prefix key "-"
              (string-trim-right (substring slug 0 (min room (length slug))) "-+")))))

(defun rata-agent-task-start-org ()
  "Start the selected Org task in its repository, inserting a draft, never sending."
  (interactive)
  (require 'org)
  (let* ((entry (rata-agent-task--org-entry))
         (origin (rata-agent-task--origin))
         (key (and (plist-get entry :jira-key) (rata-agent-task--jira-key (plist-get entry :jira-key))))
         (chosen (rata-agent-task--choose-repo (plist-get entry :repo) key))
         (repo (car chosen))
         (base (rata-agent-worktree-selected-base repo)))
    (when (and (cdr chosen) (y-or-n-p "Write this repository as REPO on the task? "))
      (rata-agent-worktree--write-origin origin "REPO" repo))
    (when key (setq entry (plist-put entry :jira (rata-agent-task--jira-issue key))))
    (rata-agent-worktree-create repo (rata-agent-task--branch (plist-get entry :title) key)
                                nil base (rata-agent-prompt-from-org entry) origin)))

(defun rata-agent-task--org-for-jira (key)
  "Existing matching heading marker for KEY, or nil; never create a file."
  (require 'org)
  (let ((file (rata-jira--org-file)) matches)
    (when (and file (file-exists-p file))
      (with-current-buffer (find-file-noselect file)
        (org-map-entries
         (lambda ()
           (when (equal (org-entry-get nil "JIRA" nil) key)
             (push (rata-agent-task--origin) matches))) nil nil)))
    (when (> (length matches) 1) (user-error "Several Org headings claim Jira issue %s" key))
    (car matches)))

(defun rata-agent-task-start-jira ()
  "Start the issue at point, respecting its existing Org task's properties."
  (interactive)
  (unless (derived-mode-p 'jira-issues-mode 'jira-detail-mode)
    (user-error "Select a Jira list or detail issue"))
  (let* ((key (rata-agent-task--jira-key (jira-utils-marked-item)))
         (issue (car (rata-jira--raw-issues-for (list key))))
         (origin (rata-agent-task--org-for-jira key))
         (entry (when origin
                  (with-current-buffer (marker-buffer (plist-get origin :marker))
                    (save-excursion (goto-char (plist-get origin :marker)) (rata-agent-task--org-entry)))))
         (chosen (rata-agent-task--choose-repo (plist-get entry :repo) key))
         (repo (car chosen))
         (base (rata-agent-worktree-selected-base repo)))
    (when (and origin (cdr chosen) (y-or-n-p "Write this repository as REPO on the linked task? "))
      (rata-agent-worktree--write-origin origin "REPO" repo))
    (unless (assq 'description (alist-get 'fields issue))
      (setq issue (rata-agent-task--jira-issue key)))
    (rata-agent-worktree-create
     repo (rata-agent-task--branch (or (alist-get 'summary (alist-get 'fields issue)) key) key)
     nil base (if entry
                  (rata-agent-prompt-from-org (plist-put entry :jira issue))
                (rata-agent-prompt-from-jira issue)) origin)))

(provide 'rata-agent-tasks)
