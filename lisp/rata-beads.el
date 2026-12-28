;;; -*- lexical-binding: t; -*-
;;; rata-beads.el --- Beads dashboard using Magit sections

;;; Commentary:
;; Inspect the current project's tasks through bd's JSON interface.  The CLI
;; owns database discovery (including .beads/redirect); never read its store.
;; Rows name their unfinished blockers, and the `blocked' view filters the
;; open list to them, so an open task that cannot start yet is visible as such.
;; Every query is `--readonly'.  The one write is `rata-beads-close' (`c'),
;; which runs `bd close' only after confirmation.

;;; Code:
(require 'cl-lib)
(require 'json)
(require 'subr-x)
(require 'magit-section)

(declare-function evil-define-key* "evil-core")

(defgroup rata-beads nil
  "Inspect Beads tasks."
  :group 'tools :prefix "rata-beads-")

(defface rata-beads-status-open
  '((t :foreground "#83a598"))
  "Blue for open tasks." :group 'rata-beads)
(defface rata-beads-status-in-progress
  '((t :foreground "#fabd2f"))
  "Yellow for tasks in progress." :group 'rata-beads)
(defface rata-beads-status-blocked
  '((t :foreground "#fb4934"))
  "Red for blocked tasks." :group 'rata-beads)
(defface rata-beads-status-deferred
  '((t :foreground "#d3869b"))
  "Purple for deferred tasks." :group 'rata-beads)
(defface rata-beads-status-closed
  '((t :foreground "#b8bb26"))
  "Green for closed tasks." :group 'rata-beads)

(defface rata-beads-blocked-by
  '((t :foreground "#fb4934" :slant italic))
  "Red marker naming a task's open blockers." :group 'rata-beads)

(defface rata-beads-priority-0
  '((t :foreground "#fb4934" :weight bold))
  "Bold red for critical priority." :group 'rata-beads)
(defface rata-beads-priority-1
  '((t :foreground "#fe8019"))
  "Orange for high priority." :group 'rata-beads)
(defface rata-beads-priority-2
  '((t :foreground "#fabd2f"))
  "Yellow for medium priority." :group 'rata-beads)
(defface rata-beads-priority-3
  '((t :foreground "#83a598"))
  "Blue for low priority." :group 'rata-beads)
(defface rata-beads-priority-4
  '((t :foreground "#928374"))
  "Muted gray for backlog priority." :group 'rata-beads)

(defconst rata-beads--status-faces
  '(("open" . rata-beads-status-open)
    ("in_progress" . rata-beads-status-in-progress)
    ("blocked" . rata-beads-status-blocked)
    ("deferred" . rata-beads-status-deferred)
    ("closed" . rata-beads-status-closed))
  "Faces used for Beads status values.")

(defconst rata-beads--priority-faces
  '((0 . rata-beads-priority-0) (1 . rata-beads-priority-1)
    (2 . rata-beads-priority-2) (3 . rata-beads-priority-3)
    (4 . rata-beads-priority-4))
  "Faces used for Beads priority levels.")

(defconst rata-beads--blocking-types
  '("blocks" "conditional-blocks" "waits-for")
  "Dependency types that keep an issue from being ready.
`parent-child' and `related' links never block on their own.")

(defcustom rata-beads-executable "bd"
  "Beads executable, resolved when opening or refreshing the dashboard."
  :type 'string :group 'rata-beads)

(defcustom rata-beads-timeout 30
  "Seconds before a Beads query is stopped."
  :type 'natnum :group 'rata-beads)

(defvar-local rata-beads--view "open")
(defvar-local rata-beads--id nil)
(defvar-local rata-beads--process nil)
(defvar-local rata-beads--generation 0)
(defvar-local rata-beads--detail-buffer nil
  "Task detail buffer opened by this dashboard.")
(defvar-local rata-beads--issues nil
  "Issues from the last successful render, used to find an epic's children.")
(defvar-local rata-beads--close-process nil
  "Running `bd close' started from this buffer.")

(defclass rata-beads-root (magit-section) ())
(defclass rata-beads-issue (magit-section) ())
(defclass rata-beads-relations (magit-section) ())
(defclass rata-beads-group (magit-section) ())

(defun rata-beads--arguments ()
  "Return query arguments for the current buffer."
  (append '("--readonly" "--json")
          (if rata-beads--id
              (list "show" (concat "--id=" rata-beads--id))
            (append '("list" "--limit" "0")
                    ;; The blocked view filters the open list locally, so
                    ;; its blockers' statuses and epic groups stay known.
                    (pcase rata-beads--view
                      ("ready" '("--ready"))
                      ("closed" '("--status" "closed"))
                      ("all" '("--all"))
                      (_ nil))))))

(defun rata-beads--parse (text)
  "Parse and validate a Beads JSON array from TEXT."
  (let ((rows (json-parse-string text :object-type 'alist :array-type 'list
                                 :null-object nil :false-object nil)))
    ;; Check the source shape too: JSON null is not an empty task list.
    (unless (and (string-prefix-p "[" (string-trim-left text))
                 (listp rows)
                 (cl-every (lambda (row)
                             (and (listp row)
                                  (stringp (alist-get 'id row))
                                  (stringp (alist-get 'title row))))
                           rows))
      (error "Expected a Beads issue array"))
    rows))

(defun rata-beads--line (value)
  "Make VALUE safe for a single heading line."
  (replace-regexp-in-string "[\n\r\t]+" " " (format "%s" (or value ""))))

(defun rata-beads--status-text (status)
  "Format STATUS with its face, leaving unknown values uncolored."
  (let ((text (rata-beads--line status)))
    (if-let* ((face (cdr (assoc status rata-beads--status-faces))))
        ;; Font lock clears `face' on redisplay.  Like Magit's headings, keep
        ;; directly rendered colors in `font-lock-face' so they survive it.
        (propertize text 'font-lock-face face)
      text)))

(defun rata-beads--priority-text (priority)
  "Format PRIORITY with its face, leaving unknown levels uncolored."
  (let ((text (format "P%s" (or priority "?"))))
    (if-let* ((face (cdr (assq priority rata-beads--priority-faces))))
        (propertize text 'font-lock-face face)
      text)))

(defun rata-beads--row-format (issues)
  "Return a column format wide enough for the metadata in ISSUES."
  (let ((widths
         (mapcar (lambda (column)
                   (apply #'max (length (cdr column))
                          (mapcar (lambda (issue)
                                    (string-width
                                     (rata-beads--line (alist-get (car column) issue))))
                                  issues)))
                 '((id . "ID") (status . "Status") (priority . "Pri")
                   (issue_type . "Type")))))
    (concat (mapconcat (lambda (width) (format "%%-%ds" width)) widths "  ")
            "  %s")))

(defun rata-beads--open-blockers (issue index)
  "Return the IDs of ISSUE's unfinished blockers, in dependency order.
A blocker counts when INDEX (ID to issue) holds it with a status other than
closed: the open view lists every unfinished issue, so a blocker missing
from it is finished.  An issue from `bd blocked' carries bd's own answer in
`blocked_by', which wins."
  (if-let* ((computed (alist-get 'blocked_by issue)))
      computed
    (let (ids)
      (dolist (dep (alist-get 'dependencies issue))
        (let* ((id (alist-get 'depends_on_id dep))
               (blocker (and id (gethash id index))))
          (when (and blocker
                     (member (or (alist-get 'type dep)
                                 (alist-get 'dependency_type dep))
                             rata-beads--blocking-types)
                     (not (equal (alist-get 'status blocker) "closed"))
                     (not (member id ids)))
            (push id ids))))
      (nreverse ids))))

(defun rata-beads--blocker-text (blockers)
  "Return the row suffix naming BLOCKERS, or the empty string."
  (if blockers
      (propertize (concat "  ⊘ blocked by " (string-join blockers ", "))
                  'font-lock-face 'rata-beads-blocked-by)
    ""))

(defun rata-beads--insert-issue (issue row-format &optional blockers)
  "Insert exactly one row for ISSUE using ROW-FORMAT.
BLOCKERS, the IDs of its unfinished blockers, are named after the title."
  (magit-insert-section (rata-beads-issue (alist-get 'id issue))
    (let ((start (point)))
      (insert (format row-format
                      (rata-beads--line (alist-get 'id issue))
                      (rata-beads--status-text (alist-get 'status issue))
                      (rata-beads--priority-text (alist-get 'priority issue))
                      (rata-beads--line (alist-get 'issue_type issue))
                      (rata-beads--line (alist-get 'title issue)))
              (rata-beads--blocker-text blockers)
              "\n")
      (add-text-properties start (point)
                           '(mouse-face highlight help-echo "Show task details")))))

(defun rata-beads--insert-details (issue)
  "Insert the full text and metadata of ISSUE."
  (magit-insert-section (rata-beads-issue (alist-get 'id issue))
    (magit-insert-heading
      (rata-beads--line (alist-get 'title issue)))
    (insert (format "ID: %s\nStatus: %s   Pri: %s   Type: %s\n"
                    (alist-get 'id issue)
                    (rata-beads--status-text (alist-get 'status issue))
                    (rata-beads--priority-text (alist-get 'priority issue))
                    (or (alist-get 'issue_type issue) "")))
    (dolist (field '(assignee created_at updated_at))
      (when-let* ((text (alist-get field issue)))
        (insert (format "%s: %s\n" field text))))
    (dolist (field '(description design acceptance_criteria notes))
      (when-let* ((text (alist-get field issue))
                  ((not (equal text ""))))
        (insert (format "\n%s:\n%s\n" field text))))
    (when-let* ((labels (alist-get 'labels issue)))
      (insert (format "\nLabels: %s\n" (string-join labels ", "))))
    (insert "\n")))

(defun rata-beads--parent (issue)
  "Return ISSUE's explicit parent ID, ignoring blocking dependencies."
  (or (alist-get 'parent issue)
      (alist-get 'depends_on_id
                 (cl-find "parent-child" (alist-get 'dependencies issue)
                          :key (lambda (dep) (alist-get 'type dep))
                          :test #'equal))))

(defun rata-beads--group-id (issue index)
  "Find ISSUE's epic in INDEX, or a parent absent from the current view.
Follow explicit parents only, never infer ancestry from an issue ID.
Malformed cycles and chains without an epic have no group."
  (let (seen result)
    (while (and issue (not result)
                (not (member (alist-get 'id issue) seen)))
      (push (alist-get 'id issue) seen)
      (if (equal (alist-get 'issue_type issue) "epic")
          (setq result (alist-get 'id issue))
        (let ((parent (rata-beads--parent issue)))
          (setq issue (gethash parent index))
          (when (and parent (not issue)) (setq result parent)))))
    result))

(defun rata-beads--index (issues)
  "Return a hash table from ID to issue for ISSUES."
  (let ((index (make-hash-table :test #'equal)))
    (dolist (issue issues)
      (puthash (alist-get 'id issue) issue index))
    index))

(defun rata-beads--insert-groups (issues row-format &optional known)
  "Insert ISSUES grouped by epic using ROW-FORMAT for task rows.
Keep priority order within each group and between epic rows.  A parent
outside the filtered view is identified by ID without adding hidden tasks.
KNOWN, a superset of ISSUES defaulting to them, decides which blockers are
still unfinished."
  (let ((index (rata-beads--index issues))
        (known-index (if known (rata-beads--index known) nil))
        (groups (make-hash-table :test #'equal))
        order)
    (unless known-index (setq known-index index))
    (dolist (issue (cl-stable-sort
                   (copy-sequence issues) #'<
                   :key (lambda (i) (or (alist-get 'priority i) 5))))
      (let ((id (rata-beads--group-id issue known-index)))
        (unless (gethash id groups) (push id order))
        (push issue (gethash id groups))))
    ;; Epic groups follow their own priority, not their most urgent child's.
    (setq order
          (cl-stable-sort
           (nreverse order) #'<
           :key (lambda (id)
                  (if id (or (alist-get 'priority (gethash id known-index)) 5) 6))))
    (dolist (id order)
      ;; A filtered view still names a hidden epic, but never adds its row.
      (let* ((epic (gethash id known-index))
             (rows (nreverse (gethash id groups)))
             (heading (cond
                       (epic (format "Epic: %s — %s" id
                                     (rata-beads--line (alist-get 'title epic))))
                       (id (format "Parent: %s (outside this view)" id))
                       (t "Other tasks"))))
        (if (and (null id) (= (hash-table-count groups) 1))
            ;; Preserve the compact flat list for projects without epics.
            (dolist (issue rows)
              (rata-beads--insert-issue
               issue row-format (rata-beads--open-blockers issue known-index)))
          (insert "\n")
          (magit-insert-section (rata-beads-group id)
            (magit-insert-heading (concat "── " heading " ──"))
            ;; Keep the epic itself selectable and ahead of its children.
            (when (and epic (gethash id index))
              (rata-beads--insert-issue
               epic row-format (rata-beads--open-blockers epic known-index)))
            (dolist (issue rows)
              (unless (eq issue epic)
                (rata-beads--insert-issue
                 issue row-format
                 (rata-beads--open-blockers issue known-index))))))))))

(defun rata-beads--relation-heading (field type)
  "Return the detail heading for relations in FIELD of dependency TYPE."
  (let ((blocking (member type rata-beads--blocking-types)))
    (pcase field
      ('dependencies
       (cond (blocking (if (equal type "blocks") "Blocked by"
                         (format "Blocked by (%s)" type)))
             ((equal type "parent-child") "Parent")
             (t (format "Depends on (%s)" (or type "untyped")))))
      (_
       (cond (blocking (if (equal type "blocks") "Blocks"
                         (format "Blocks (%s)" type)))
             ((equal type "parent-child") "Children")
             (t (format "Dependents (%s)" (or type "untyped"))))))))

(defun rata-beads--insert-relations (issue)
  "Insert ISSUE's dependencies and dependents, one section per relation type.
Blocking links come first, because they decide whether ISSUE can start."
  (let (any)
    (dolist (field '(dependencies dependents))
      (let (types)
        (dolist (relation (alist-get field issue))
          (let ((type (alist-get 'dependency_type relation)))
            (unless (member type types) (setq types (append types (list type))))))
        (setq types (cl-stable-sort
                     types #'<
                     :key (lambda (type)
                            (cond ((member type rata-beads--blocking-types) 0)
                                  ((equal type "parent-child") 1)
                                  (t 2)))))
        (dolist (type types)
          (let ((relations (cl-remove-if-not
                            (lambda (relation)
                              (equal (alist-get 'dependency_type relation) type))
                            (alist-get field issue))))
            (setq any t)
            (magit-insert-section (rata-beads-relations (cons field type))
              (magit-insert-heading (rata-beads--relation-heading field type))
              (let ((row-format (rata-beads--row-format relations)))
                (dolist (relation relations)
                  (rata-beads--insert-issue relation row-format)))
              (insert "\n"))))))
    (unless any (insert "No dependencies or dependents.\n"))))

(defun rata-beads--visible (issues)
  "Return the ISSUES this dashboard's view shows.
Only the blocked view filters locally: to tasks with an unfinished blocker."
  (if (equal rata-beads--view "blocked")
      (let ((index (rata-beads--index issues)))
        (cl-remove-if-not (lambda (issue) (rata-beads--open-blockers issue index))
                          issues))
    issues))

(defun rata-beads--render (issues)
  "Render ISSUES in the current dashboard or detail buffer."
  (let ((inhibit-read-only t)
        (position (point)))
    (setq rata-beads--issues issues)
    (erase-buffer)
    (magit-insert-section (rata-beads-root)
      (magit-insert-heading
        (format "Beads: %s" (or rata-beads--id rata-beads--view)))
      (insert default-directory "\n\n"
              "RET/click details   g r refresh   f view   c close   y copy ID   q quit\n\n")
      (if rata-beads--id
          (dolist (issue issues)
            (rata-beads--insert-details issue)
            (rata-beads--insert-relations issue))
        (let* ((shown (rata-beads--visible issues))
               (row-format (rata-beads--row-format shown)))
          (insert (propertize (format row-format "ID" "Status" "Pri" "Type" "Title")
                              'font-lock-face 'magit-section-heading)
                  "\n")
          (rata-beads--insert-groups shown row-format issues)
          (unless shown
            (insert (if issues "No blocked tasks.\n" "No tasks in this view.\n")))))
      (when (and rata-beads--id (null issues))
        (insert "No tasks in this view.\n")))
    (goto-char (min position (point-max)))))

(defun rata-beads--cancel ()
  "Invalidate pending callbacks and stop this buffer's query."
  (cl-incf rata-beads--generation)
  (when (process-live-p rata-beads--process)
    (delete-process rata-beads--process))
  (setq rata-beads--process nil))

(defun rata-beads-refresh ()
  "Refresh tasks asynchronously, preserving the previous display on failure."
  (interactive)
  (when (file-remote-p default-directory)
    (user-error "Beads dashboard currently supports local projects only"))
  (unless (executable-find rata-beads-executable)
    (user-error "Beads CLI `%s' is missing; install bd or set rata-beads-executable"
                rata-beads-executable))
  (rata-beads--cancel)
  (let ((target (current-buffer))
        (generation rata-beads--generation)
        (output (generate-new-buffer " *beads-output*"))
        (stderr (generate-new-buffer " *beads-stderr*"))
        timer)
    (setq mode-line-process ": loading")
    (condition-case err
        (progn
          (setq rata-beads--process
                (make-process
                 :name "beads" :buffer output :stderr stderr :noquery t
                 :connection-type 'pipe :coding 'utf-8-unix
                 :command (cons rata-beads-executable (rata-beads--arguments))
                 :sentinel
                 (lambda (process _event)
                   (when (memq (process-status process) '(exit signal))
                     (when timer (cancel-timer timer))
                     (unwind-protect
                         (when (buffer-live-p target)
                           (with-current-buffer target
                             (when (= generation rata-beads--generation)
                               (setq rata-beads--process nil)
                               (condition-case failure
                                   (progn
                                     (unless (and (eq (process-status process) 'exit)
                                                  (= (process-exit-status process) 0))
                                       (error "%s" (if (process-get process 'timed-out)
                                                       "Query timed out"
                                                     (with-current-buffer stderr
                                                       (string-trim (buffer-string))))))
                                     (rata-beads--render
                                      (rata-beads--parse
                                       (with-current-buffer output (buffer-string))))
                                     (setq mode-line-process nil))
                                 (error
                                  (setq mode-line-process ": failed (see *Messages*)")
                                  (message "Beads: %s" (error-message-string failure)))))))
                       (kill-buffer output)
                       (kill-buffer stderr))))))
          (setq timer
                (run-at-time
                 rata-beads-timeout nil
                 (lambda (process)
                   (when (process-live-p process)
                     (process-put process 'timed-out t)
                     (delete-process process)))
                 rata-beads--process)))
      (error
       (kill-buffer output)
       (kill-buffer stderr)
       (setq mode-line-process ": failed")
       (user-error "Beads: %s" (error-message-string err))))))

(defun rata-beads-filter (view)
  "Switch to VIEW and refresh."
  (interactive (list (completing-read "Beads view: "
                                     '("open" "ready" "blocked" "closed" "all")
                                     nil t)))
  (when rata-beads--id (user-error "Switch views in the task dashboard"))
  (setq rata-beads--view view)
  (rata-beads-refresh))

(defun rata-beads--current-id ()
  "Return the issue ID at point, or signal a user error."
  (or (magit-section-value-if 'rata-beads-issue) rata-beads--id
      (user-error "No Beads task at point")))

(defun rata-beads-copy-id ()
  "Copy the current task's ID.
On an epic (or outside parent) group heading, copy that epic's ID."
  (interactive)
  (kill-new (or (magit-section-value-if 'rata-beads-issue)
                ;; Only copying falls back to the heading; RET and `c' on a
                ;; heading keep refusing rather than act on a whole group.
                (magit-section-value-if 'rata-beads-group)
                (rata-beads--current-id)))
  (message "Copied %s" (current-kill 0)))

(defun rata-beads-show ()
  "Show and focus the task at point in the project's right side window."
  (interactive)
  (let ((directory default-directory)
        (id (rata-beads--current-id)))
    (let ((buffer (get-buffer-create (format "*Beads details: %s*" directory))))
      (unless rata-beads--id
        (setq rata-beads--detail-buffer buffer))
      (with-current-buffer buffer
        (unless (derived-mode-p 'rata-beads-mode) (rata-beads-mode))
        (unless (equal rata-beads--id id)
          ;; Never show the previous task's text while the new query is pending.
          (let ((inhibit-read-only t))
            (erase-buffer)
            (setq magit-root-section nil)
            (insert (format "Loading task %s…\n" id))))
        (setq default-directory directory rata-beads--id id)
        (setq-local truncate-lines nil)
        (rata-beads-refresh))
      ;; Call the side-window function directly so Shackle cannot replace the
      ;; dashboard's window.  One slot also keeps repeated selections in place.
      (let ((window (display-buffer-in-side-window
                     buffer '((side . right) (slot . 1) (window-width . 0.45)))))
        (set-window-point window (with-current-buffer buffer (point-min)))
        (select-window window)))))

(defun rata-beads-quit ()
  "Quit this window, also closing this dashboard's task windows.
In a task detail buffer, quit only that window to return to the dashboard."
  (interactive)
  (let ((window (selected-window)))
    (when (and (not rata-beads--id) (buffer-live-p rata-beads--detail-buffer))
      (dolist (detail-window (get-buffer-window-list rata-beads--detail-buffer))
        (quit-window nil detail-window)))
    (quit-window nil window)))

(defun rata-beads-mouse-show (event)
  "Show the task clicked on by mouse EVENT."
  (interactive "e")
  (mouse-set-point event)
  (rata-beads-show))

(defun rata-beads--close-targets (ids issues)
  "Return the IDs to pass to `bd close' for closing IDS, and the extras.
The value is (TARGETS . EXTRA).  TARGETS adds every open descendant found in
ISSUES through explicit parent links, each before its ancestors, because bd
refuses to close an epic while a child is open.  EXTRA lists those added
descendants.  Selected IDs already closed in ISSUES are dropped; cycles are
visited once."
  (let ((children (make-hash-table :test #'equal))
        (status (make-hash-table :test #'equal))
        (seen (make-hash-table :test #'equal))
        targets extra)
    (dolist (issue issues)
      (puthash (alist-get 'id issue) (alist-get 'status issue) status)
      (when-let* ((parent (rata-beads--parent issue)))
        (push (alist-get 'id issue) (gethash parent children))))
    (cl-labels ((visit (id)
                  (unless (gethash id seen)
                    (puthash id t seen)
                    (dolist (child (reverse (gethash id children)))
                      (visit child))
                    (unless (equal (gethash id status) "closed")
                      (push id targets)
                      (unless (member id ids) (push id extra))))))
      (mapc #'visit ids))
    (cons (nreverse targets) (nreverse extra))))

(defun rata-beads--close-arguments (ids reason)
  "Return `bd close' arguments for IDS with optional REASON.
IDs follow `--', so one beginning with a dash is never read as a flag."
  (append '("close")
          (unless (string-empty-p (string-trim (or reason "")))
            (list "--reason" (string-trim reason)))
          '("--") ids))

(defun rata-beads--selected-ids ()
  "Return the task IDs selected by the region, else the one at point."
  (if (use-region-p)
      (or (magit-region-values 'rata-beads-issue)
          (user-error "Select task rows within a single group"))
    (list (rata-beads--current-id))))

(defun rata-beads--project-issues ()
  "Return the issues known for this project, preferring its dashboard's."
  (let ((dashboard (get-buffer (format "*Beads: %s*" default-directory))))
    (append (and (buffer-live-p dashboard)
                 (buffer-local-value 'rata-beads--issues dashboard))
            rata-beads--issues)))

(defun rata-beads--refresh-project (directory)
  "Refresh every live Beads buffer showing DIRECTORY."
  (dolist (buffer (buffer-list))
    (with-current-buffer buffer
      (when (and (derived-mode-p 'rata-beads-mode)
                 (equal default-directory directory))
        (condition-case err
            (rata-beads-refresh)
          (error (message "Beads: %s" (error-message-string err))))))))

(defun rata-beads--run-close (ids reason)
  "Run `bd close' asynchronously for IDS with REASON, then refresh."
  (let ((directory default-directory)
        (source (current-buffer))
        (output (generate-new-buffer " *beads-close-output*"))
        timer process)
    (condition-case err
        (setq process
              (make-process
               :name "beads-close" :buffer output :noquery t
               :connection-type 'pipe :coding 'utf-8-unix
               :command (cons rata-beads-executable
                              (rata-beads--close-arguments ids reason))
               :sentinel
               (lambda (process _event)
                 (when (memq (process-status process) '(exit signal))
                   (when timer (cancel-timer timer))
                   (let ((text (with-current-buffer output
                                 (string-trim (buffer-string)))))
                     (kill-buffer output)
                     (when (buffer-live-p source)
                       (with-current-buffer source
                         (setq rata-beads--close-process nil)))
                     (cond
                      ((process-get process 'timed-out)
                       (message "Beads: close timed out; refreshing to show what changed"))
                      ((and (eq (process-status process) 'exit)
                            (= (process-exit-status process) 0))
                       (message "Beads: closed %s" (string-join ids ", ")))
                      (t (message "Beads: close failed: %s" text)))
                     ;; A partial failure may still have closed some tasks.
                     (rata-beads--refresh-project directory))))))
      (error
       (kill-buffer output)
       (user-error "Beads: %s" (error-message-string err))))
    (setq rata-beads--close-process process)
    (setq timer (run-at-time rata-beads-timeout nil
                             (lambda ()
                               (when (process-live-p process)
                                 (process-put process 'timed-out t)
                                 (delete-process process)))))
    process))

(defun rata-beads-close (ids reason)
  "Close the Beads tasks IDS with optional REASON, after confirmation.
Interactively, close the task at point or every task row in the region.
Closing an epic also closes its open children shown in the dashboard,
children first; bd still refuses if one outside the view remains open."
  (interactive
   (progn
     (when (file-remote-p default-directory)
       (user-error "Beads dashboard currently supports local projects only"))
     (unless (executable-find rata-beads-executable)
       (user-error "Beads CLI `%s' is missing; install bd or set rata-beads-executable"
                   rata-beads-executable))
     (when (process-live-p rata-beads--close-process)
       (user-error "A Beads close is already running"))
     (let* ((selected (rata-beads--selected-ids))
            (plan (rata-beads--close-targets selected (rata-beads--project-issues)))
            (targets (car plan))
            (extra (cdr plan)))
       (unless targets (user-error "Already closed: %s" (string-join selected ", ")))
       (unless (y-or-n-p
                (format "Close %s%s? "
                        (string-join (cl-remove-if (lambda (id) (member id extra)) targets)
                                     ", ")
                        (if extra
                            (format " and %d open child task%s (%s)"
                                    (length extra) (if (cdr extra) "s" "")
                                    (string-join extra ", "))
                          "")))
         (user-error "Cancelled"))
       (list targets (read-string "Close reason (empty for none): ")))))
  (rata-beads--run-close ids reason))

(defvar rata-beads-mode-map
  (let ((map (make-sparse-keymap)))
    (set-keymap-parent map magit-section-mode-map)
    (define-key map (kbd "RET") #'rata-beads-show)
    (define-key map [mouse-1] #'rata-beads-mouse-show)
    (define-key map (kbd "g") #'rata-beads-refresh)
    (define-key map (kbd "f") #'rata-beads-filter)
    (define-key map (kbd "y") #'rata-beads-copy-id)
    (define-key map (kbd "c") #'rata-beads-close)
    (define-key map (kbd "q") #'rata-beads-quit)
    map))

(define-derived-mode rata-beads-mode magit-section-mode "Beads"
  "Inspect Beads tasks in single rows with details in a side window."
  (setq-local truncate-lines t)
  (setq-local revert-buffer-function (lambda (&rest _) (rata-beads-refresh)))
  (add-hook 'kill-buffer-hook #'rata-beads--cancel nil t)
  (add-hook 'change-major-mode-hook #'rata-beads--cancel nil t))

(with-eval-after-load 'evil
  (evil-define-key* 'normal rata-beads-mode-map
    (kbd "RET") #'rata-beads-show
    (kbd "TAB") #'magit-section-toggle
    (kbd "gr") #'rata-beads-refresh
    (kbd "f") #'rata-beads-filter
    (kbd "y") #'rata-beads-copy-id
    (kbd "c") #'rata-beads-close
    (kbd "q") #'rata-beads-quit)
  ;; Visual state closes every selected row.
  (evil-define-key* 'visual rata-beads-mode-map
    (kbd "c") #'rata-beads-close))

;;;###autoload
(defun rata-beads (&optional directory)
  "Inspect Beads tasks in DIRECTORY or the nearest enclosing .beads project.
With a prefix argument, prompt for DIRECTORY.  All queries are read-only;
`c' closes tasks through `bd close' after confirmation."
  (interactive (list (when current-prefix-arg
                       (read-directory-name "Beads project: "))))
  (when (file-remote-p (or directory default-directory))
    (user-error "Beads dashboard supports local projects only"))
  (let* ((start (or directory default-directory))
         (root (or directory (locate-dominating-file start ".beads"))))
    (unless root (user-error "No .beads project here; use C-u SPC g t to select one"))
    (setq root (file-name-as-directory (expand-file-name root)))
    (when (file-remote-p root) (user-error "Beads dashboard supports local projects only"))
    (pop-to-buffer-same-window (get-buffer-create (format "*Beads: %s*" root)))
    (unless (derived-mode-p 'rata-beads-mode) (rata-beads-mode))
    (setq default-directory root)
    (rata-beads-refresh)))

(provide 'rata-beads)
;;; rata-beads.el ends here
