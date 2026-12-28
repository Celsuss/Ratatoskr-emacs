;;; -*- lexical-binding: t; -*-
;;; init-org.el --- Org mode configuration

;; The `rata' customization group is defined in init-system.el (a core module
;; loaded well before this one).
;; The shared `rata-org-roam-dir' path is defined there too, before Khoj loads.

;; --- Work agenda calendar span ---
;; The "w" work agenda opens with a dated `agenda' block covering this many days
;; from today.  Its backlog block below discards everything the calendar already
;; shows, so the horizon has to be computable at agenda-build time.

(defcustom rata-org-work-agenda-span 14
  "Number of days the calendar block of the \"w\" work agenda shows."
  :type 'integer
  :group 'rata)

(defun rata-org-work-agenda-horizon ()
  "Return the last date the work agenda calendar covers, as YYYY-MM-DD.
The backlog block of the \"w\" agenda discards everything the calendar
already shows, so deadlines past this date need a group of their own.
Goes through `org-time-from-absolute' rather than adding 86400-second
days, so a DST boundary inside the span cannot shift the horizon by a day."
  (format-time-string
   "%Y-%m-%d"
   (org-time-from-absolute (+ (org-today) (1- rata-org-work-agenda-span)))))

(defun rata-org-capture-fleeting ()
  "Capture a fleeting note to inbox.org."
  (interactive)
  (org-capture nil "f"))

(use-package org
  :defer t
  :after general
  :commands (org-capture org-agenda org-todo-list org-deadline org-latex-preview)
  :hook (org-mode . auto-fill-mode)
  :config
  (setq-default fill-column 80)

  ;;;; Org Agenda
  (setq org-agenda-inhibit-startup t)
  (setq org-agenda-dim-blocked-tasks nil)
  (setq org-agenda-skip-unavailable-files t)

  ;; Agenda window layout
  (setq org-agenda-window-setup 'reorganize-frame)
  (setq org-agenda-restore-windows-after-quit t)
  (setq org-agenda-window-frame-fractions '(0.8 . 0.9))

  (advice-add 'org-agenda :around
              (lambda (orig-fun &rest args)
                (let ((split-width-threshold 40)
                      (split-height-threshold nil))
                  (apply orig-fun args))))

  (setq org-agenda-prefix-format
        '((agenda . " %i %?-12t% s")
          (todo   . " %i %?-12t% s")
          (tags   . " %i %?-12t% s")
          (search . " %i %?-12t% s")))

  (setq org-agenda-files
        (list (expand-file-name "inbox.org" rata-org-roam-dir)))

  ;; Tag-based agenda inclusion: dynamically add roam files with :hastodo: tag
  (defun rata-org-roam-agenda-files ()
    "Return list of org-roam files tagged with :hastodo:."
    (when (fboundp 'org-roam-db-query)
      (mapcar #'car
              (org-roam-db-query
               [:select [nodes:file]
                        :from tags
                        :left-join nodes
                        :on (= tags:node-id nodes:id)
                        :where (= tags:tag "hastodo")
                        :group-by nodes:file]))))

  (defun rata-org-agenda-files-with-roam ()
    "Return combined agenda files: static list + roam :hastodo: files."
    (delete-dups (append org-agenda-files (rata-org-roam-agenda-files))))

  ;; Advise org-agenda to include roam :hastodo: files
  (defun rata-org-agenda-files-advice (orig-fun &rest args)
    "Advice to dynamically include roam :hastodo: files in agenda."
    (let ((org-agenda-files (rata-org-agenda-files-with-roam)))
      (apply orig-fun args)))
  (advice-add 'org-agenda :around #'rata-org-agenda-files-advice)
  (advice-add 'org-todo-list :around #'rata-org-agenda-files-advice)

  (org-super-agenda-mode)

  ;; Org habits
  (add-to-list 'org-modules 'org-habit)
  (require 'org-habit)
  (setq org-habit-graph-column 60)
  (setq org-habit-show-habits-only-for-today nil)
  (setq org-agenda-skip-scheduled-if-done nil)

  ;; Org directory
  (setq org-directory rata-org-roam-dir)

  ;; Dependency tracking
  (setq org-enforce-todo-dependencies t)
  (setq org-enforce-todo-checkbox-dependencies t)

  ;; Stamp finished tasks with CLOSED.  Until now no task carried one, so the
  ;; finished block had no order at all; `rata-org--task-sort-key' below reads it.
  (setq org-log-done 'time)

  ;;;; Org Babel — source block execution
  (org-babel-do-load-languages
   'org-babel-load-languages
   '((shell      . t)
     (python     . t)
     (rust       . t)
     (emacs-lisp . t)))
  (setq org-confirm-babel-evaluate
        (lambda (lang _body)
          (not (member lang '("emacs-lisp" "elisp")))))
  (setq org-babel-python-command "python3")

  ;; Capture templates
  (setq org-capture-templates
        `(("t" "TODO" entry (file ,(expand-file-name "todo.org" rata-org-roam-dir) "TODOs")
           "** TODO %?\n  :PROPERTIES:\n  :CREATED: %U\n  :END:")

          ("w" "Work Task" entry (file ,(expand-file-name "work_tasks.org" rata-org-roam-dir) "Tasks" )
           "** TODO %? :work:\n  :PROPERTIES:\n  :CREATED: %U\n  :END:")

          ("h" "Home Lab Task" entry
           (file+headline ,(expand-file-name "homelab_tasks.org" rata-org-roam-dir) "Tasks")
           "** TODO %? :homelab:\n  :PROPERTIES:\n  :CREATED: %U\n  :END:")

          ("e" "Emacs Tweak" entry (file ,(expand-file-name "emacs_tweak_tasks.org" rata-org-roam-dir) "Tasks")
           "** TODO %? :emacs:\n  :PROPERTIES:\n  :CREATED: %U\n  :END:")

          ("d" "Dotfiles Tweak" entry (file ,(expand-file-name "dotfiles_tweak_tasks.org" rata-org-roam-dir) "Tasks")
           "** TODO %? :dotfiles:\n  :PROPERTIES:\n  :CREATED: %U\n  :END:")

          ("c" "Curriculum Task" entry (file ,(expand-file-name "curriculum_tasks.org" rata-org-roam-dir))
           "** TODO %? :curriculum:\n  :PROPERTIES:\n  :CREATED: %U\n  :END:")

          ("l" "Link/Read Later" entry
           (file+headline ,(expand-file-name "reading-list.org" rata-org-roam-dir) "Reading List")
           "* TODO %a :reading:\nCaptured on: %U\n"
           :empty-lines 1
           :immediate-finish t)

          ("f" "Fleeting Note (Inbox)" entry
           (file ,(expand-file-name "inbox.org" rata-org-roam-dir))
           "** %U %?\n%i\n%a"
           :empty-lines 1))))

;; --- Evil Org (context-aware o/O for tables and items) ---
(use-package evil-org
  :after (org evil)
  :hook (org-mode . evil-org-mode)
  :config
  (evil-org-set-key-theme '(navigation insert textobjects additional calendar)))

;; --- Org Agenda Evil setup ---
;; org-agenda-mode is in evil-emacs-state-modes by default, which disables evil
;; entirely. Switch to motion state so the SPC leader and evil navigation work.
(with-eval-after-load 'org-agenda
  (evil-set-initial-state 'org-agenda-mode 'motion)
  (evil-define-key 'motion org-agenda-mode-map
    (kbd "j")   #'org-agenda-next-line
    (kbd "k")   #'org-agenda-previous-line
    (kbd "RET") #'org-agenda-switch-to
    (kbd "TAB") #'org-agenda-goto
    (kbd "t")   #'org-agenda-todo
    (kbd "s")   #'org-agenda-schedule
    (kbd "d")   #'org-agenda-deadline
    (kbd "r")   #'org-agenda-redo
    (kbd "q")   #'org-agenda-quit
    (kbd "Q")   #'org-agenda-Quit
    (kbd ".")   #'org-agenda-goto-today
    (kbd "f")   #'org-agenda-later
    (kbd "b")   #'org-agenda-earlier
    (kbd "v")   #'org-agenda-view-mode-dispatch
    (kbd "[")   #'org-agenda-earlier
    (kbd "]")   #'org-agenda-later))

;; --- org-super-agenda + Evil compatibility ---
;; org-super-agenda-header-map is a copy of org-agenda-mode-map taken at load
;; time and applied as a `keymap' text property on group-header lines.
;; Text-property keymaps have higher priority than evil's emulation maps, so
;; SPC/j/k on headers bypass evil entirely.
;; Fix: replace with an empty sparse keymap so lookups fall through to evil.
(with-eval-after-load 'org-super-agenda
  (setq org-super-agenda-header-map (make-sparse-keymap)))

;; --- ob-rust (Rust source blocks for org-babel) ---
(use-package ob-rust :ensure t :defer t)

;; --- Org Roam ---
(dolist (cmd '(org-roam-buffer-toggle org-roam-node-find org-roam-graph
				      org-roam-node-insert org-roam-capture
				      org-roam-dailies-capture-today org-roam-dailies-goto-today
				      org-roam-dailies-goto-yesterday org-roam-dailies-goto-tomorrow
				      org-roam-dailies-goto-date))
  (autoload cmd "org-roam" nil t))

(defun rata-toggle-hastodo-filetag ()
  "Toggle :hastodo: filetag on the current org-roam buffer.
When present the file is included in org-agenda via the :hastodo: query."
  (interactive)
  (unless (org-roam-file-p)
    (user-error "Not an org-roam file"))
  (save-excursion
    (goto-char (point-min))
    (if (re-search-forward "^#\\+filetags:.*:hastodo:" nil t)
        (progn
          (goto-char (point-min))
          (re-search-forward "^#\\+filetags:" nil t)
          (save-restriction
            (narrow-to-region (point) (line-end-position))
            (goto-char (point-min))
            (while (re-search-forward ":hastodo" nil t)
              (replace-match "")))
          (message "Removed :hastodo: — file excluded from agenda"))
      (goto-char (point-min))
      (if (re-search-forward "^#\\+filetags:\\s-*" nil t)
          (progn
            (goto-char (line-end-position))
            (unless (eq (char-before) ?:) (insert ":"))
            (insert "hastodo:")
            (message "Added :hastodo: — file included in agenda"))
        (goto-char (point-min))
        (re-search-forward "^#\\+\\(title\\|date\\|author\\):" nil t)
        (end-of-line)
        (insert "\n#+filetags: :hastodo:")
        (message "Added #+filetags: :hastodo: — file included in agenda"))))
  (save-buffer)
  (org-roam-db-update-file))

;;;; Task ordering — open tasks first, finished ones last, newest finished first
;;
;; The task files (work_tasks.org, homelab_tasks.org, ...) are flat `** TODO'
;; lists under one parent, and a heading stays where it was written when it is
;; finished — so DONE entries sit wherever they happened to be closed, and an
;; appended capture or Jira import lands *after* them.  Nothing carried a CLOSED
;; stamp, so there was nothing to order the finished ones by either.  Three
;; pieces: `org-log-done' (in the `use-package org' :config above) stamps every
;; finished task; `rata-org-sort-tasks' is a stable sort of the siblings by
;; keyword then completion time; and a hook moves a task across the
;; open/finished boundary as its done-ness changes, so a sorted file stays
;; sorted on its own.  The hook deliberately ignores changes inside the open
;; block (TODO -> STRT): hand order there is meaningful and only the explicit
;; sort touches it.  Movement goes through `org-move-subtree-down', which
;; saves and reinstalls markers, so an agenda line's marker follows the entry
;; rather than pointing at whatever slid into its old place.

(eval-when-compile
  (defvar org-state)
  (defvar org-last-state)
  (defvar org-file-tags)
  (defvar org-todo-keywords-1)
  (defvar org-done-keywords))
(declare-function org-back-to-heading "org")
(declare-function org-before-first-heading-p "org")
(declare-function org-up-heading-safe "org")
(declare-function org-at-heading-p "org")
(declare-function org-get-next-sibling "org")
(declare-function org-get-todo-state "org")
(declare-function org-entry-get "org")
(declare-function org-entry-is-done-p "org")
(declare-function org-time-string-to-time "org")
(declare-function org-sort-entries "org")
(declare-function org-move-subtree-down "org")

(defvar rata-org-order-tasks-on-state-change t
  "When non-nil, a task that becomes done or is reopened is moved among its
siblings to the open/finished boundary.  Applies only in files whose
#+filetags: carry `hastodo' — the same tag that puts them in the agenda.")

(defun rata-org--task-sort-key ()
  "Sort key for the entry at point: (KEYWORD-INDEX . NEGATED-CLOSED-SECONDS).
Keywords sort in the order the file's #+SEQ_TODO: declares them; an entry
without a keyword sorts after all of them.  Among equal keywords a later
CLOSED sorts first; entries without one tie, and the sort is stable, so the
hand order of the open block survives."
  (let* ((kw (org-get-todo-state))
         (n (length org-todo-keywords-1))
         (index (if kw (- n (length (member kw org-todo-keywords-1))) n))
         (closed (org-entry-get nil "CLOSED"))
         (secs (if closed (float-time (org-time-string-to-time closed)) 0.0)))
    (cons index (- secs))))

(defun rata-org--task-key-lessp (a b)
  "Order two `rata-org--task-sort-key' values."
  (or (< (car a) (car b))
      (and (= (car a) (car b)) (< (cdr a) (cdr b)))))

(defun rata-org-sort-tasks ()
  "Sort the task list around point by TODO state, then by completion time.
On a heading that carries a TODO keyword the siblings are sorted; on one
without (the `* Tasks' parent) its children are; before the first heading
the top-level entries are.  Open states come first in #+SEQ_TODO: order,
done states last with the most recently CLOSED first.  The sort is stable,
so the hand order inside the open block is kept."
  (interactive)
  (unless (derived-mode-p 'org-mode)
    (user-error "Not in an org buffer"))
  (save-excursion
    (if (org-before-first-heading-p)
        (goto-char (point-min))
      (org-back-to-heading t)
      (when (org-get-todo-state)
        (unless (org-up-heading-safe)
          (goto-char (point-min)))))
    (org-sort-entries nil ?f #'rata-org--task-sort-key #'rata-org--task-key-lessp)))

(defun rata-org--sibling-positions ()
  "Positions of the heading at point and every sibling, in buffer order."
  (save-excursion
    (org-back-to-heading t)
    (if (org-up-heading-safe)
        (progn (outline-next-heading) t)
      (goto-char (point-min))
      (unless (org-at-heading-p) (outline-next-heading)))
    (let (positions)
      (while (progn (push (point) positions) (org-get-next-sibling)))
      (nreverse positions))))

(defun rata-org--move-task-to-boundary ()
  "Move the task at point to just after its last open sibling.
A task that has just been finished thereby heads the finished block (newest
first, matching `rata-org--task-sort-key'); one that has just been reopened
joins the end of the open block.  Return the number of siblings moved past,
negative for upward, 0 when it was already in place."
  (org-back-to-heading t)
  (let* ((self (point))
         (positions (rata-org--sibling-positions))
         (index (seq-position positions self))
         (last-open -1)
         (k 0))
    (dolist (pos positions)
      (unless (= pos self)
        (unless (save-excursion (goto-char pos) (org-entry-is-done-p))
          (setq last-open k))
        (setq k (1+ k))))
    (let ((delta (- (1+ last-open) index)))
      (unless (zerop delta)
        (org-move-subtree-down delta))
      delta)))

(defun rata-org-order-task-on-state-change ()
  "Keep the open/finished boundary when a task's done-ness changes.
For `org-after-todo-state-change-hook'.  Runs only in `hastodo' files and
only when the change crosses between an open and a done state, so a
TODO -> STRT change leaves the entry where it is."
  (when (and rata-org-order-tasks-on-state-change
             (member "hastodo" org-file-tags)
             (not (eq (and (member org-state org-done-keywords) t)
                      (and (member org-last-state org-done-keywords) t))))
    (rata-org--move-task-to-boundary)))

(add-hook 'org-after-todo-state-change-hook #'rata-org-order-task-on-state-change)

(use-package org-roam
  :after (org general)
  ;; `org-roam-alias-add' / `-remove' carry no ;;;###autoload cookie upstream,
  ;; so `rata-roam-alias-add-to-file' below would hit a void-function before
  ;; anything else had loaded org-roam.
  :commands (org-roam-alias-add org-roam-alias-remove)
  :custom
  (org-roam-directory (file-truename rata-org-roam-dir))
  (org-roam-completion-everywhere t)
  (org-roam-mode-sections
   (list #'org-roam-backlinks-section
         #'org-roam-reflinks-section
         #'org-roam-unlinked-references-section))
  (org-roam-capture-templates `(("d" "default" plain
                                 "%?"
                                 :if-new (file+head "%<%Y%m%d%H%M%S>-${slug}.org"
                                                    ,(concat "#+title: ${title}\n"
                                                             "#+author: " user-full-name "\n"
                                                             "#+date: %U\n\n"
                                                             "* ${title}"))
                                 :unnarrowed t)

                                ("p" "project" plain
                                 "One of [[id:1ae70a1c-485e-43fb-acc2-4c364510d632][my projects]].

** Goal
Describe the outcome of this project.

** Kanban Board
#+BEGIN: kanban :mirrored t
#+END:

** Tasks
*** TODO Setup Project Structure
*** TODO Define milestones
%?"

                                 :if-new (file+head "%<%Y%m%d%H%M%S>-${slug}.org"
                                                    ,(concat "#+title: ${title}\n"
                                                             "#+author: " user-full-name "\n"
                                                             "#+date: %U\n"
                                                             "#+filetags: :project:${slug}:hastodo:\n"
                                                             "#+SEQ_TODO: TODO STRT WAIT | DONE\n"
                                                             "#+startup: content\n"
                                                             "\n\n* TODO ${title}\n"))
                                 :unnarrowed t)


                                ;; NB: the :blog: filetag must match
                                ;; `rata-blog-tag' in init-blog.el, which
                                ;; selects posts by it, and the "Blog Posts"
                                ;; org-super-agenda group below, which groups
                                ;; on it.  Without the tag a post is
                                ;; indistinguishable from any other note in the
                                ;; flat roam tree and that group stays empty.
                                ;; :export_file_name: must carry a value:
                                ;; ox-hugo exports a subtree only when it has
                                ;; one, so an empty property means SPC o b e
                                ;; silently falls through to the whole file.
                                ;; snippets/org-mode/hugo-frontmatter is the
                                ;; same shape for a note captured some other
                                ;; way; keep the two in step.
                                ("b" "blog-post" plain
                                 "\n
One of my [[id:b0b348f1-7824-4a8c-af56-46ad9372071f][blog post]]s.

* ${title}
:properties:
:export_hugo_section: /posts/
:export_file_name: ${slug}
:end:"

                                 :if-new (file+head "%<%Y%m%d%H%M%S>-${slug}.org"
                                                    ,(concat "#+title: ${title}\n"
                                                             "#+author: " user-full-name "\n"
                                                             "#+date: %U\n"
                                                             "#+filetags: :blog:\n"
                                                             "#+hugo_base_dir: ../hugo/\n"
                                                             "\n"))
                                 :unnarrowed t)

                                ;; NB: the :presentation: filetag must match
                                ;; `rata-reveal-deck-tag' in init-present.el,
                                ;; which selects decks by that tag.
                                ("r" "presentation" plain
                                 "%?"
                                 :if-new (file+head "%<%Y%m%d%H%M%S>-${slug}.org"
                                                    ,(concat "#+title: ${title}\n"
                                                             "#+author: " user-full-name "\n"
                                                             "#+date: %U\n"
                                                             "#+filetags: :presentation:\n"
                                                             "#+OPTIONS: toc:nil num:nil timestamp:nil\n"
                                                             "#+REVEAL_THEME: night\n"
                                                             "#+REVEAL_TRANS: slide\n"
                                                             "#+REVEAL_INIT_OPTIONS: width:1280, height:800, hash:true, slideNumber:\"c/t\"\n"
                                                             "#+REVEAL_PLUGINS: (notes)\n"
                                                             "\n\n* ${title}\n"))
                                 :unnarrowed t)

                                ("m" "meeting" plain
                                 "%?\n\n* Action Items\n** TODO \n"
                                 :if-new (file+head "%<%Y%m%d%H%M%S>-${slug}.org"
                                                    ,(concat "#+title: ${title}\n"
                                                             "#+author: " user-full-name "\n"
                                                             "#+date: %U\n"
                                                             "#+filetags: :work:hastodo:\n"
                                                             "\n\n* Meeting Notes\n"))
                                 :unnarrowed t)

                                ("e" "tool evaluation" plain
                                 "\n** What it does\n%?\n\n** Pros\n- \n\n** Cons\n- \n\n** Alternatives & Comparison\n| Tool | Pros | Cons | Verdict |\n|------+------+------+---------|\n| ${title} | | | |\n| | | | |\n\n** Verdict\n/adopt · trial · reject · revisit/\n"
                                 :if-new (file+head "%<%Y%m%d%H%M%S>-${slug}.org"
                                                    ,(concat "#+title: ${title}\n"
                                                             "#+author: " user-full-name "\n"
                                                             "#+date: %U\n"
                                                             "#+filetags: :tool-eval:\n"
                                                             "\n\n* ${title}\n"))
                                 :unnarrowed t)

                                ("T" "troubleshooting" plain
                                 "%?\n\n* Environment\n- OS: \n- Tool version: \n\n* Steps Tried\n1. \n\n* Root Cause\n\n* Solution\n"
                                 :if-new (file+head "%<%Y%m%d%H%M%S>-${slug}.org"
                                                    ,(concat "#+title: ${title}\n"
                                                             "#+author: " user-full-name "\n"
                                                             "#+date: %U\n"
                                                             "#+filetags: :troubleshooting:\n"
                                                             "\n\n* Problem\n"))
                                 :unnarrowed t)))

  :config
  (require 'org-roam-protocol)
  ;; Dailies
  (setq org-roam-dailies-directory (expand-file-name "daily" rata-org-roam-dir))
  (setq org-roam-dailies-capture-templates
        `(("d" "default" entry
           "** %<%H:%M> %?"
           :target (file+head+olp "%<%Y-%m-%d>.org"
                                  "#+title: %<%A %B %d, %Y>
#+filetags: :daily:
#+author: Jens Lordén

* Daily notes for %<%A %B %d, %Y>

* Morning Protocol
- [ ] Review Agenda (Work & Projects)
- [ ] Check email
- [ ] Top 3 Priorities for Today
  1. [ ]
  2. [ ]
  3. [ ]
- Hours slept:

* Habits
- [ ] Commit Dotfiles/Emacs Tweaks
- [ ] Coding
- [ ] Clear Inbox
- [ ] Workout
- [ ] Chinese Study
- [ ] Reading
- [ ] Supplements
  - [ ] Creatine
  - [ ] Protein
  - [ ] Vitamins

* Nutrition
| Food  | Amount (g) | Kcal/100g | P/100g | Kcal (Tot) | P (Tot) | Meal         |
|-------+------------+-----------+--------+------------+---------+--------------|
|       |            |           |        |          0 |     0.0 | Breakfast    |
|       |            |           |        |          0 |     0.0 | Lunch        |
|       |            |           |        |          0 |     0.0 | Pre workout  |
|       |            |           |        |          0 |     0.0 | Post workout |
|       |            |           |        |          0 |     0.0 | Dinner       |
|       |            |           |        |          0 |     0.0 |              |
|-------+------------+-----------+--------+------------+---------+--------------|
| *Total* |            |           |        |          0 |      0. |              |
#+TBLFM: $5=($2/100)*$3;%.0f::$6=($2/100)*$4;%.1f::@>$5=vsum(@I..@II)::@>$6=vsum(@I..@II)


* Log
"
                                  ("Log"))
           :empty-lines-before 1
           :empty-lines-after 1)))

  ;; Show a heading node's parent context in completion. A heading with its
  ;; own :ID: is a first-class org-roam node, but by default it renders in
  ;; `org-roam-node-find' as just the heading text ("Deriving modes"), losing
  ;; which note it lives in. This custom accessor prefixes the file #+title and
  ;; any intermediate outline path, so the same node reads "Elisp modes >
  ;; Deriving modes". Adjacent duplicate segments are dropped so a top-level
  ;; heading whose text matches the file title is not shown twice.
  (cl-defmethod org-roam-node-rata-hierarchy ((node org-roam-node))
    "Return NODE's title prefixed with its file title and outline path.
File-level nodes (level 0) show only their title."
    (let* ((level (or (org-roam-node-level node) 0))
           (parts (if (zerop level)
                      (list (org-roam-node-title node))
                    (append (when (org-roam-node-file-title node)
                              (list (org-roam-node-file-title node)))
                            (org-roam-node-olp node)
                            (list (org-roam-node-title node))))))
      (string-join (delete-dups parts) " > ")))

  (setq org-roam-node-display-template
        (concat "${rata-hierarchy:*} "
                (propertize "${tags:20}" 'face 'org-tag)))

  (org-roam-db-autosync-mode))

;; --- org-roam buffer + Evil compatibility ---
;; Same trap as `org-super-agenda-header-map' above: magit-section puts each
;; section's keymap (`org-roam-preview-map', `-node-map', `-grep-map', all
;; children of `org-roam-mode-map') on the section text as a `keymap'
;; property, which outranks evil's state maps.  `magit-section-mode-map' binds
;; `n' to `magit-section-forward', so after `/foo' in the backlinks buffer `n'
;; stepped to the next section instead of the next match; `0', `-' and `^'
;; were shadowed the same way.  Each key below resolves to nil while evil
;; owns the buffer, so lookup falls through to evil, and to the magit command
;; in emacs state.  Section movement stays on evil-collection's C-j/C-k gj/gk gh.
(eval-when-compile (defvar org-roam-mode-map))
(declare-function evil-emacs-state-p "evil-states")

(defconst rata-org-roam-evil-unshadowed-keys
  '(("n" . magit-section-forward)
    ("0" . digit-argument)
    ("-" . negative-argument)
    ("^" . magit-section-up))
  "Keys in `org-roam-mode-map' handed back to evil outside emacs state.")

(defun rata-org-roam--defer-to-evil (cmd)
  "Return CMD unless evil is active in a non-emacs state, else nil."
  (unless (and (bound-and-true-p evil-local-mode)
               (not (evil-emacs-state-p)))
    cmd))

(with-eval-after-load 'org-roam-mode
  (pcase-dolist (`(,key . ,cmd) rata-org-roam-evil-unshadowed-keys)
    (define-key org-roam-mode-map key
                `(menu-item "" ,cmd :filter rata-org-roam--defer-to-evil))))

;; --- File tags and Roam node editing ---

(defun rata-org-add-file-tag (tag)
  "Add TAG to the current Org buffer's #+filetags, preserving existing tags.
Create a missing #+filetags line after the file's header metadata.
Operate on the whole file even when narrowed to a heading."
  (interactive
   (list (completing-read "File tag: "
                          (and (derived-mode-p 'org-mode)
                               (org-get-buffer-tags)))))
  (unless (derived-mode-p 'org-mode)
    (user-error "Not an Org buffer"))
  (unless (string-match-p "\\`[[:alnum:]_@#%]+\\'" tag)
    (user-error "Enter a single Org tag without colons or spaces"))
  (save-excursion
    (save-restriction
      (widen)
      (let* ((case-fold-search t)
             (values (cdr (assoc "FILETAGS" (org-collect-keywords '("FILETAGS")))))
             (tags (split-string (mapconcat #'identity values ":") "[: \t]+" t)))
        (unless (member tag tags)
          (goto-char (point-min))
          (if (re-search-forward "^#\\+filetags:[ \t]*\\(.*\\)$" nil t)
              (replace-match
               (save-match-data
                 (concat "#+filetags: "
                         (org-make-tag-string
                          (append (split-string (match-string 1) "[: \t]+" t)
                                  (list tag)))))
               t t)
            (goto-char (point-min))
            (when (looking-at org-property-drawer-re)
              (goto-char (match-end 0))
              (forward-line))
            (let ((header-end (point)))
              (while (and (not (eobp))
                          (looking-at-p "[ \t]*\\(?:$\\|#\\+[[:alnum:]_]+:\\)"))
                (let ((keyword (looking-at-p "[ \t]*#\\+")))
                  (forward-line)
                  (when keyword (setq header-end (point)))))
              (goto-char header-end))
            (unless (bolp) (insert "\n"))
            (insert-before-markers "#+filetags: :" tag ":\n")))
        (org-set-regexps-and-options)))))

(defun rata-roam-alias-add-to-file (alias)
  "Add ALIAS to the file-level org-roam node of the current buffer.

`org-roam-alias-add' targets the node *at point*, and in this config a
heading is frequently a node in its own right (`SPC i o p' promotes one).
Adding an alias for the note therefore has to widen and start from
`point-min' rather than trust wherever the cursor happens to sit."
  (interactive "sAlias: ")
  (unless (derived-mode-p 'org-mode)
    (user-error "Not an Org buffer"))
  (save-excursion
    (save-restriction
      (widen)
      (goto-char (point-min))
      (org-roam-alias-add alias))))

;; --- Org Roam QL ---

(defun rata-roam-orphan-notes ()
  "Show org-roam notes with zero backlinks."
  (interactive)
  (org-roam-ql-search
   '(not (backlink-count > 0))
   "Orphan notes (no backlinks)"))

(defun rata-roam-recent-notes ()
  "Show org-roam notes modified in the last 7 days."
  (interactive)
  (org-roam-ql-search
   `(file-mtime > ,(- (float-time) (* 7 24 60 60)))
   "Notes modified this week"))

(defun rata-roam-work-notes ()
  "Show all org-roam notes tagged :work:."
  (interactive)
  (org-roam-ql-search
   '(tags "work")
   "Work notes"))

(defun rata-roam-stale-todos ()
  "Show org-roam notes with TODOs older than 2 weeks."
  (interactive)
  (org-roam-ql-search
   `(and (todo) (file-mtime < ,(- (float-time) (* 14 24 60 60))))
   "Stale TODOs (>2 weeks)"))

(use-package org-roam-ql
  :after (org-roam general)
  :commands (org-roam-ql-search))

;; --- Org Super Agenda ---
(use-package org-super-agenda
  :after org
  :config
  (setq org-agenda-custom-commands
        '(("d" "Dashboard"
           ((agenda ""
                    ((org-agenda-overriding-header "Agenda")
                     (org-super-agenda-groups
                      '((:name "Overdue" :deadline past :face 'error :order 1)
                        (:name "Today" :scheduled today :time-grid t :deadline today :order 2)
                        (:name "Important" :priority "A" :order 3)
                        (:habit t)
                        (:name "Emacs" :tag "emacs"  :order 6)
                        (:name "Dotfiles" :tag "dotfiles" :order 7)
                        (:name "Home Lab" :tag "homelab" :order 8)
                        (:name "Curriculum" :tag "curriculum" :order 9)
                        (:name "Blog Posts" :tag "blog" :order 9)
                        (:name "Projects" :auto-property "PROJECT" :order 10)
                        (:name "Work" :tag "work" :order 11)))))
            (todo ""
                  ((org-agenda-overriding-header "Dashboard")
                   (org-super-agenda-groups
                    '((:name "Emacs" :tag "emacs"  :order 1)
                      (:name "Dotfiles" :tag "dotfiles" :order 2)
                      (:name "Home Lab" :tag "homelab" :order 3)
                      (:name "Curriculum" :tag "curriculum" :order 4)
                      (:name "Blog Posts" :tag "blog" :order 5)
                      (:name "Reading list" :tag "reading" :order 8)
                      (:name "Project ideas" :tag "project" :order 9)
                      (:name "Projects" :auto-property "PROJECT" :order 10)))))))

          ;; A `tags-todo' block has no date axis, so the best it could do was a
          ;; "Due Soon" bucket.  The dated `agenda' block below is what prints the
          ;; day headers; the tag search underneath is now the undated backlog.
          ("w" "Work Focus"
           ((agenda ""
                    ((org-agenda-overriding-header "Work Agenda")
                     (org-agenda-span rata-org-work-agenda-span)
                     (org-agenda-start-day nil)          ; start on today...
                     (org-agenda-start-on-weekday nil)   ; ...not on the week's Monday
                     (org-agenda-show-all-dates t)       ; print every date, even empty ones
                     ;; Each deadline already appears on its own day inside the span;
                     ;; the default 14-day prewarning would repeat it under today too.
                     (org-deadline-warning-days 0)
                     ;; No super-agenda grouping here - the plain date blocks are the point.
                     (org-super-agenda-groups nil)))
            (tags-todo "work"
                       ((org-agenda-overriding-header "Work Backlog")
                        (org-super-agenda-groups
                         ;; Groups are applied in list order, so "Due later" must
                         ;; claim its items before :discard removes everything dated.
                         ;; Selectors inside one group are OR'ed, so the :discard
                         ;; drops an item with either a SCHEDULED or a DEADLINE.
                         ;; Backquoted because block settings are evaluated at
                         ;; agenda-build time (org-agenda-run-series), so `g' in the
                         ;; agenda recomputes the horizon.
                         `((:name "Due later"
                                  :deadline (after ,(rata-org-work-agenda-horizon))
                                  :order 1)
                           (:discard (:scheduled t :deadline t))
                           (:name "Important" :priority "A" :order 2)
                           ;; `:anything' is what names the catch-all.  A group
                           ;; carrying only :name and :order selects nothing, so
                           ;; the leftovers would fall into org-super-agenda's own
                           ;; "Other items" section instead.
                           (:name "Other Projects & Tasks" :anything t :order 99))))))
           ;; Global settings.  A tag filter is a property of the whole view and is
           ;; documented as unreliable when defined for a single block of a block
           ;; agenda.  It matches the :work: tag work_tasks.org supplies by
           ;; inheritance (its #+filetags and the `* Tasks :work:' parent), which
           ;; agenda lines carry only because `org-agenda-use-tag-inheritance'
           ;; includes `agenda' - setting that to nil would silently empty this view.
           ((org-agenda-tag-filter-preset '("+work"))))

          ("p" "Project Dashboard"
           ((tags "project+level=1"
                  ((org-agenda-overriding-header "Projects Overview")
                   (org-super-agenda-groups
                    '((:name "In Progress" :todo "STRT" :order 1)
                      (:name "Planning" :todo "TODO" :order 2)
                      (:name "On Hold" :todo "WAIT" :order 3)
                      (:name "Finished" :todo "DONE" :order 4)
                      (:name "Inbox / Uncategorized" :order 99)))))))

          ("h" "High Speed Habits"
           ((agenda ""
                    ((org-agenda-span 'day)
                     (org-agenda-start-day nil)
                     (org-agenda-files (list (expand-file-name "habits.org" rata-org-roam-dir)))
                     (org-agenda-start-with-log-mode t)
                     (org-agenda-log-mode-items '(closed state))
                     (org-habit-graph-column 50)
                     (org-agenda-overriding-header " ")
                     (org-super-agenda-groups
                      '((:name "Critical / Overdue" :scheduled past :order 1)
                        (:name "Morning Routine" :time-grid t :order 2)
                        (:name "Daily Goals" :scheduled today :order 3)
                        (:name "Completed Today" :log t :order 4)))))))

          ("r" "Weekly Review"
           ((tags-todo "+TIMESTAMP_IA<\"<-2w>\""
                       ((org-agenda-overriding-header "Stale TODOs (>2 weeks old)")
                        (org-super-agenda-groups
                         '((:auto-tags t)))))
            (tags "+TIMESTAMP_IA>=\"<-7d>\""
                  ((org-agenda-overriding-header "Notes Modified This Week")
                   (org-super-agenda-groups
                    '((:auto-tags t))))))))))

;; --- Org Kanban ---
(use-package org-kanban
  :after org)

;; --- Org Modern (visual enhancements) ---
(use-package org-modern
  :after org
  :custom
  ;; Default 'fold style uses ⯈/⯆ (U+2BC8/U+2BC6) for level 3, which no
  ;; installed font covers — level-3 headings rendered as tofu.
  (org-modern-star 'replace)
  :config
  (global-org-modern-mode)
  (setq org-modern-agenda t))

;; --- Org Appear (reveal markup at point) ---
(use-package org-appear
  :after org
  :hook (org-mode . org-appear-mode)
  :custom
  (org-appear-autolinks t)
  (org-appear-autosubmarkers t))

;; --- LaTeX math preview ---
;; Built-in org-latex-preview renders $...$ / $$...$$ fragments to images.
;; Requires a system LaTeX install + dvisvgm (e.g. Arch: texlive-* packages).
(with-eval-after-load 'org
  (when (and (executable-find "latex")
             (executable-find "dvisvgm"))
    ;; Crisp, resolution-independent SVG output (scales with font size / HiDPI).
    (setq org-preview-latex-default-process 'dvisvgm)
    ;; Render all math fragments to images automatically on file open, so you
    ;; don't have to invoke `SPC o m' manually.  org-fragtog still toggles the
    ;; fragment around point back to source as you edit.
    (setq org-startup-with-latex-preview t)
    ;; Slightly larger so rendered math matches body text on HiDPI.
    (setq org-format-latex-options
          (plist-put org-format-latex-options :scale 1.3))
    ;; Derive colors from the `default' face so SVGs are legible on
    ;; gruvbox-dark-medium instead of black-on-transparent.  Use `default'
    ;; rather than `auto': `auto' reads `face-at-point', which can be nil and
    ;; raises "Invalid face" during in-buffer preview.
    (setq org-format-latex-options
          (plist-put org-format-latex-options :foreground 'default))
    (setq org-format-latex-options
          (plist-put org-format-latex-options :background 'default))
    ;; The dvisvgm preview process compiles with pdfTeX `latex', but org's
    ;; default package list includes `fontspec' (lualatex/xetex only), which
    ;; aborts compilation ("fontspec requires either XeTeX or LuaTeX").  The
    ;; preview pipeline does not honor the per-package compiler restriction,
    ;; so strip fontspec from the snippet preamble.
    (setq org-latex-default-packages-alist
          (seq-remove (lambda (pkg) (equal (nth 1 pkg) "fontspec"))
                      org-latex-default-packages-alist))))

;; --- Org Fragtog (auto-toggle LaTeX previews around point) ---
(use-package org-fragtog
  :after org
  :hook (org-mode . org-fragtog-mode))

;; --- Consult Org Roam ---

(defun rata-roam-search-work ()
  "Search org-roam notes filtered to :work: tag."
  (interactive)
  (consult-org-roam-search nil "work"))

(defun rata-roam-search-personal ()
  "Search org-roam notes excluding :work: tag."
  (interactive)
  (consult-org-roam-search))

(use-package consult-org-roam
  :after (org-roam consult general)
  :commands (consult-org-roam-search consult-org-roam-backlinks
				     consult-org-roam-file-find)
  :config
  (consult-org-roam-mode 1))

;; --- simple-httpd (explicit recipe to disambiguate from eschulte/emacs-web-server) ---
(use-package simple-httpd
  :ensure (simple-httpd :host github
                        ;; Current Elpaca uses (REMOTE . LOCAL), not :local-repo.
                        ;; Keep the existing checkout name; no reclone needed.
                        :repo ("skeeto/emacs-httpd" . "emacs-web-server.github.skeeto")
                        :main "simple-httpd.el")
  :defer t)
;; (use-package simple-httpd
;;   :ensure (simple-httpd :host github :repo "skeeto/emacs-httpd"
;;                         :local-repo "emacs-httpd.github.skeeto"
;;                         :main "simple-httpd.el")
;; :defer t)

;; --- Org Roam UI (graph visualization) ---
(use-package org-roam-ui
  :after (org-roam general)
  :commands (org-roam-ui-mode))

;; --- Org Download (paste/drag images) ---
(use-package org-download
  :after org
  :hook (org-mode . org-download-enable)
  :config
  (setq org-download-image-dir "./images"
        org-download-heading-lvl nil
        org-download-method 'directory))

;; --- Org Transclusion (live embedding of content) ---
(dolist (cmd '(org-transclusion-add org-transclusion-add-all
				    org-transclusion-remove org-transclusion-remove-all
				    org-transclusion-live-sync-start org-transclusion-mode))
  (autoload cmd "org-transclusion" nil t))

(use-package org-transclusion
  :after (org general))

;; --- Writegood Mode ---
(use-package writegood-mode
  :hook ((org-mode      . writegood-mode)
         (markdown-mode . writegood-mode))
  :commands (writegood-mode))

;; --- All org/roam leader keys, hoisted to top level so they are live
;; from startup rather than only after each package's :config runs (FAIL-0009 /
;; L-011). Every command autoloads from its package via :commands / autoload. ---
(with-eval-after-load 'general
  (rata-leader
    :states '(normal visual motion)
    "o"  '(:ignore t :which-key "org")
    "oc" '(org-capture :which-key "org capture")
    "oa" '(org-agenda :which-key "org agenda")
    "ot" '(org-todo-list :which-key "list all TODOs")
    "od" '(org-deadline :which-key "deadline")
    "om" '(org-latex-preview :which-key "toggle math preview")
    "of" '(rata-org-capture-fleeting :which-key "fleeting note")
    "oh" '(rata-toggle-hastodo-filetag :which-key "toggle agenda inclusion")
    "os" '(rata-org-sort-tasks :which-key "sort tasks by state"))
  (rata-leader
    :states '(normal visual)
    "or"  '(:ignore t :which-key "Org roam")
    "orl" '(org-roam-buffer-toggle :which-key "toggle buffer")
    "ora" '(rata-agent-task-start-org :which-key "agent from task")
    "orf" '(org-roam-node-find :which-key "find node")
    "org" '(org-roam-graph :which-key "show graph")
    "ori" '(org-roam-node-insert :which-key "insert node")
    "orc" '(org-roam-capture :which-key "capture node")
    "oru" '(org-roam-ui-mode :which-key "roam graph UI")
    "ors" '(consult-org-roam-search      :which-key "search roam")
    "orb" '(consult-org-roam-backlinks   :which-key "backlinks consult")
    "orF" '(consult-org-roam-file-find   :which-key "find file consult")
    "orw" '(rata-roam-search-work        :which-key "search work notes")
    "orP" '(rata-roam-search-personal    :which-key "search personal notes")
    "ord"  '(:ignore t :which-key "Org roam dailies")
    "ordc" '(org-roam-dailies-capture-today :which-key "capture today")
    "ordt" '(org-roam-dailies-goto-today :which-key "goto today")
    "ordy" '(org-roam-dailies-goto-yesterday :which-key "goto yesterday")
    "ordm" '(org-roam-dailies-goto-tomorrow :which-key "goto tomorrow")
    "ordd" '(org-roam-dailies-goto-date :which-key "goto date")
    "orq"  '(:ignore t :which-key "roam queries")
    "orqo" '(rata-roam-orphan-notes  :which-key "orphan notes")
    "orqr" '(rata-roam-recent-notes  :which-key "recent notes")
    "orqw" '(rata-roam-work-notes    :which-key "work notes")
    "orqt" '(rata-roam-stale-todos   :which-key "stale TODOs")
    "ort"  '(:ignore t :which-key "transclusion")
    "orta" '(org-transclusion-add            :which-key "add transclusion")
    "ortA" '(org-transclusion-add-all        :which-key "add all transclusions")
    "ortr" '(org-transclusion-remove         :which-key "remove transclusion")
    "ortR" '(org-transclusion-remove-all     :which-key "remove all")
    "orte" '(org-transclusion-live-sync-start :which-key "edit source")
    "ortm" '(org-transclusion-mode           :which-key "toggle mode")
    "ob"  '(:ignore t :which-key "blog/hugo")
    "obe" '(org-hugo-export-wim-to-md :which-key "export to hugo")
    "obp" '(rata-hugo-preview         :which-key "preview post")
    "tw"  '(writegood-mode :which-key "writegood"))
  ;; Insert org content under the "insert" group (parent declared in
  ;; init-snippets.el). `org-id-get-create' adds the :PROPERTIES: drawer with an
  ;; :ID:, which is what promotes the current heading to a first-class org-roam
  ;; node (autosync indexes it on save).
  (rata-leader
    :states '(normal visual)
    "io"  '(:ignore t :which-key "org")
    "iop" '(org-id-get-create :which-key "id property (roam node)")
    "iot" '(rata-org-add-file-tag :which-key "file tag")
    "ioa" '(rata-roam-alias-add-to-file :which-key "roam alias")))

(with-eval-after-load 'org
  (with-eval-after-load 'general
    (general-define-key :states '(normal visual) :keymaps 'org-mode-map :prefix ","
                        "a" '(rata-agent-task-start-org :which-key "agent from task"))))

(provide 'init-org)
