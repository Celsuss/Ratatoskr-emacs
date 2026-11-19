;;; -*- lexical-binding: t; -*-
;;; init-agent-sessions.el --- Saved sessions, transcript history and closed rows

;; Distinct from rata-agent-history.el's cooperative replay: this module owns
;; discovery and selection, never replay, prompt submission or agent permissions.
;; Persist identifiers and display metadata, never configs, closures or secrets.

(require 'cl-lib)
(require 'json)
(require 'map)
(require 'subr-x)
(require 'init-agent-center)

(declare-function agent-shell-resume-session "agent-shell")
(declare-function agent-shell-buffers "agent-shell")
(declare-function agent-shell--resolved-agent-configs "agent-shell")
(declare-function agent-shell-select-config "agent-shell")
(declare-function project-known-project-roots "project")
(declare-function consult--read "consult")
(declare-function embark--targets "embark")
(declare-function persp-add-new "persp-mode")
(declare-function persp-names "persp-mode")
(declare-function rata-leader "init-evil")
(eval-when-compile
  (defvar agent-shell-preferred-agent-config)
  (defvar projectile-known-projects)
  (defvar savehist-additional-variables)
  (defvar embark-keymap-alist)
  (defvar embark-default-action-overrides))

(defcustom rata-agent-session-file
  (expand-file-name "var/agent-sessions.json" user-emacs-directory)
  "Local JSON file of live interactive sessions at the last Emacs shutdown.
Read only by the explicit restore command; never automatically start sessions."
  :type 'file :group 'rata-agent-center)

(defvar rata-agent-session-recently-closed nil
  "Last ten closed interactive sessions, newest first, persisted by savehist.")

(defconst rata-agent-session-closed-group :rata-recently-closed)
(add-to-list 'rata-agent-center--folded rata-agent-session-closed-group)
(with-eval-after-load 'savehist
  (add-to-list 'savehist-additional-variables 'rata-agent-session-recently-closed))

(defun rata-agent-session--nonempty-string-p (value)
  "Whether VALUE is a nonempty string."
  (and (stringp value) (not (string-empty-p value))))

(defun rata-agent-session--valid-record-p (record)
  "Whether RECORD contains only supported session metadata."
  (and (listp record)
       (rata-agent-session--nonempty-string-p (plist-get record :session-id))
       (rata-agent-session--nonempty-string-p (plist-get record :agent))
       (seq-every-p
        (lambda (key)
          (let ((value (plist-get record key)))
            (and (rata-agent-session--nonempty-string-p value)
                 (file-name-absolute-p value) (not (file-remote-p value)))))
        '(:directory :project))
       (seq-every-p (lambda (key)
                     (let ((value (plist-get record key)))
                       (or (null value) (stringp value))))
                   '(:agent-id :layout :title :transcript :started :first-prompt :owner
                     :original-directory))))

(defun rata-agent-session-record (entry)
  "Return serializable session metadata from ENTRY, or nil without an identity."
  (unless (or (plist-get entry :loop-owned) (eq (plist-get entry :backend) 'vterm)
              (not (equal (plist-get entry :owner) "interactive")))
    (let* ((directory (plist-get entry :directory))
           (record (and directory
                        (list :session-id (plist-get entry :session-id)
                              :agent-id (plist-get entry :agent-id)
                              :owner "interactive"
                              :agent (or (plist-get entry :agent-display)
                                         (plist-get entry :agent))
                              :directory (expand-file-name directory)
                              :project (expand-file-name (or (plist-get entry :project) directory))
                              :layout (plist-get entry :layout)
                              :title (plist-get entry :title)
                              :transcript (plist-get entry :transcript)))))
      (when (rata-agent-session--valid-record-p record) record))))

(defun rata-agent-session-serialize (records)
  "Serialize valid RECORDS as versioned JSON data."
  (unless (seq-every-p #'rata-agent-session--valid-record-p records)
    (user-error "Invalid session metadata"))
  (json-serialize (list :version 1 :sessions (vconcat records))))

(defun rata-agent-session-deserialize (text)
  "Decode session TEXT as data, rejecting unknown versions and malformed records."
  (let* ((data (json-parse-string text :object-type 'plist :array-type 'list
                                  :null-object nil :false-object nil))
         (records (plist-get data :sessions)))
    (unless (and (equal (plist-get data :version) 1) (plist-member data :sessions)
                 (listp records) (seq-every-p #'rata-agent-session--valid-record-p records))
      (user-error "Unsupported or malformed saved-session data"))
    records))

(defun rata-agent-session-write (records file)
  "Atomically write RECORDS to local FILE, without executable Lisp."
  (when (file-remote-p file) (user-error "Session storage must be local"))
  (let* ((text (rata-agent-session-serialize records))
         (directory (file-name-directory (expand-file-name file)))
         (temporary nil))
    (make-directory directory t)
    (unwind-protect
        (progn
          (setq temporary (make-temp-file (expand-file-name ".agent-sessions-" directory)))
          (let ((coding-system-for-write 'utf-8-unix))
            (write-region text nil temporary nil 'silent))
          (set-file-modes temporary #o600)
          (rename-file temporary file t))
      (when (and temporary (file-exists-p temporary)) (delete-file temporary)))))

(defun rata-agent-session--read-text (file)
  "Read at most 1 MiB from local FILE; never visit it or run mode hooks."
  (when (file-remote-p file) (user-error "Session history must be local"))
  (when (> (file-attribute-size (file-attributes file)) (* 1024 1024))
    (user-error "Session metadata file is too large: %s" file))
  (with-temp-buffer
    (insert-file-contents file)
    (buffer-string)))

(defun rata-agent-session-read (file)
  "Read saved session data from FILE without evaluating forms."
  (rata-agent-session-deserialize (rata-agent-session--read-text file)))

(defun rata-agent-session--transcript-text (file)
  "Read FILE's frontmatter and first prompt without loading a whole long session."
  (when (file-remote-p file) (user-error "Session history must be local"))
  (with-temp-buffer
    (insert-file-contents file nil 0 (* 64 1024))
    (buffer-string)))

(defun rata-agent-session-save-live ()
  "Save live interactive shells at interactive Emacs shutdown, without prompts.
Batch verification never overwrites the operator's saved sessions."
  (unless noninteractive
    (condition-case err
        (let ((buffers (hash-table-keys rata-agent-center--registry)) records)
          (rata-agent-center--sweep)
          (rata-agent-center--dispatch-removed)
          ;; Disabling panel tracking must not lose still-open sessions. The
          ;; feature guard avoids triggering agent-shell's autoload at shutdown.
          (when (featurep 'agent-shell)
            (setq buffers (delete-dups (append buffers (agent-shell-buffers)))))
          (dolist (buffer buffers)
            (when (rata-agent-center--shell-p buffer)
              (when-let* ((record (rata-agent-session-record
                                  (rata-agent-session--live-entry buffer))))
                (push record records))))
          (rata-agent-session-write (nreverse records) rata-agent-session-file))
      (error (display-warning 'rata-agent-session
                              (format "Sessions not saved: %s" (error-message-string err)))))))

(defun rata-agent-session--live-entry (buffer)
  "Selected, current BUFFER metadata even when panel tracking is disabled."
  (let* ((old (rata-agent-center--entry buffer))
         (state (rata-agent-center--shell-state buffer))
         (directory (buffer-local-value 'default-directory buffer))
         (identifier (map-nested-elt state '(:agent-config :identifier))))
    (list :session-id (map-nested-elt state '(:session :id))
          :agent-id (and identifier (format "%s" identifier))
          :agent-display (map-nested-elt state '(:agent-config :mode-line-name))
          :agent (map-nested-elt state '(:agent-config :buffer-name))
          :owner (rata-agent-center--session-owner buffer)
          :directory directory :project (or (plist-get old :project) directory)
          :layout (if old (plist-get old :layout) (rata-agent-center--layout-for buffer 'adopted))
          :title (or (map-nested-elt state '(:session :title)) (plist-get old :title))
          :transcript (and (boundp 'agent-shell--transcript-file)
                           (buffer-local-value 'agent-shell--transcript-file buffer)))))

(defun rata-agent-session--config (record)
  "Resolve RECORD against current configs, refusing ambiguity or another agent."
  (let* ((id (plist-get record :agent-id))
         (agent (plist-get record :agent))
         (matches
          (seq-filter (lambda (config)
                        (if id
                            (equal id (format "%s" (map-elt config :identifier)))
                          (member agent (list (map-elt config :mode-line-name)
                                              (map-elt config :buffer-name)))))
                      (agent-shell--resolved-agent-configs))))
    (cond ((= (length matches) 1) (car matches))
          (id (user-error "Cannot uniquely resolve saved agent %s" id))
          (t (or (agent-shell-select-config
                  :prompt (format "Agent for transcript labelled %s: " agent))
                 (user-error "No agent selected"))))))

(defun rata-agent-session-resume-record (record)
  "Resume RECORD explicitly, in its directory and layout using its own agent.
Never reuse a saved permission mode, model override or MCP configuration."
  (unless (rata-agent-session--valid-record-p record) (user-error "No resumable session identity"))
  (when (and (plist-get record :owner) (not (equal (plist-get record :owner) "interactive")))
    (user-error "This session belongs to %s; resume it through its owner"
                (plist-get record :owner)))
  (let ((directory (plist-get record :directory))
        (layout (plist-get record :layout)))
    (unless (file-directory-p directory) (user-error "Session checkout no longer exists: %s" directory))
    (when-let* ((original (plist-get record :original-directory))
                ((not (equal (file-name-as-directory (expand-file-name original))
                             (file-name-as-directory (expand-file-name directory))))))
      (unless (yes-or-no-p (format "Recorded checkout was %s. Resume instead in %s? "
                                   (abbreviate-file-name original) (abbreviate-file-name directory)))
        (user-error "Session not resumed")))
    (require 'agent-shell)
    (let ((default-directory (file-name-as-directory directory))
          (agent-shell-preferred-agent-config (cons 'auto (rata-agent-session--config record))))
      (when (and layout (bound-and-true-p persp-mode) (fboundp 'persp-add-new)
                 (not (member layout (persp-names))))
        (persp-add-new layout))
      (rata-agent-center--switch-layout layout)
      ;; Public API only accepts ID; its dynamic preference resolves the config
      ;; synchronously before starting the asynchronous client.
      (agent-shell-resume-session (plist-get record :session-id)))))

(defun rata-agent-session-restore ()
  "Offer saved sessions for explicit resumption, preserving their layouts."
  (interactive)
  (unless (file-exists-p rata-agent-session-file) (user-error "No saved agent sessions"))
  (let* ((records (rata-agent-session-read rata-agent-session-file))
         (choices (mapcar (lambda (record)
                            (cons (format "%s | %s | %s | %s"
                                          (plist-get record :agent) (plist-get record :title)
                                          (plist-get record :directory) (plist-get record :session-id))
                                  record)) records)))
    (unless choices (user-error "No saved agent sessions"))
    (dolist (choice (completing-read-multiple "Resume saved session(s): " choices nil t))
      (rata-agent-session-resume-record (cdr (assoc choice choices))))))

(defun rata-agent-session-transcript-record (text file)
  "Parse upstream transcript TEXT and FILE into metadata without accessing disk."
  (let ((fields nil) (first nil)
        (header-end (and (string-prefix-p "---\n" text) (string-search "\n---\n" text 4))))
    (when header-end
      (dolist (line (split-string (substring text 4 header-end) "\n"))
        (when (string-match "\\`\\([a-z_]+\\): \\(.*\\)\\'" line)
          (let ((key (match-string 1 line)) (value (match-string 2 line)))
            (when (member key '("agent" "session_id" "working_directory" "started" "rata_owner"))
              (condition-case nil
                  (let ((decoded (json-parse-string value)))
                    (when (stringp decoded) (push (cons key decoded) fields)))
                (error nil)))))))
    (when (string-match "^## User ([^\n]*)\n[ \t\n]*\\([^\n]+\\)" text)
      (setq first (match-string 1 text)))
    (list :transcript file :agent (cdr (assoc "agent" fields))
          :owner (cdr (assoc "rata_owner" fields))
          :session-id (cdr (assoc "session_id" fields))
          :directory (cdr (assoc "working_directory" fields))
          :original-directory (cdr (assoc "working_directory" fields))
          :started (cdr (assoc "started" fields)) :first-prompt first :title first)))

(defun rata-agent-session-transcripts (projects)
  "Read transcript metadata only under local PROJECTS; no recursive repo scans."
  (let (records)
    (dolist (project projects)
      (unless (file-remote-p project)
        (let* ((project (file-name-as-directory (expand-file-name project)))
               (directory (expand-file-name ".agent-shell/transcripts" project)))
          (when (file-directory-p directory)
            (dolist (file (directory-files directory t "\\.md\\'"))
              (condition-case err
                  (let* ((record (rata-agent-session-transcript-record
                                  (rata-agent-session--transcript-text file) file))
                         (cwd (plist-get record :directory)))
                    (setq record (plist-put record :project project))
                    ;; Copied transcripts can name a worktree that was finished.
                    (unless (and (stringp cwd) (not (file-remote-p cwd)) (file-directory-p cwd))
                      (setq record (plist-put record :directory project)))
                    (push record records))
                (error (message "Skipping transcript %s: %s" file (error-message-string err)))))))))
    (sort records (lambda (a b) (string> (or (plist-get a :started) "")
                                         (or (plist-get b :started) ""))))))

(defvar rata-agent-session--history-records nil
  "File/record pairs dynamically bound while the transcript picker is active.")

(defun rata-agent-session-history ()
  "Consult over transcripts in known projects; RET visits, Embark r resumes."
  (interactive)
  (require 'consult)
  (require 'project)
  (let* ((projects (delete-dups (append (and (boundp 'projectile-known-projects)
                                            (copy-sequence projectile-known-projects))
                                      (project-known-project-roots))))
         (records (rata-agent-session-transcripts projects))
         (rata-agent-session--history-records
          (mapcar (lambda (record) (cons (plist-get record :transcript) record)) records)))
    (unless records (user-error "No transcripts in known projects"))
    (find-file
     (consult--read (mapcar #'car rata-agent-session--history-records)
                    :prompt "Agent transcript: " :category 'rata-agent-transcript :require-match t
                    :annotate (lambda (file)
                                (let ((record (cdr (assoc file rata-agent-session--history-records))))
                                  (format "  %s  %s  %s" (plist-get record :project)
                                          (or (plist-get record :started) "unknown date")
                                          (truncate-string-to-width
                                           (or (plist-get record :first-prompt) "no prompt") 80))))))))

(defun rata-agent-session-resume-transcript (file)
  "Resume the session identified by transcript FILE, or explain missing metadata."
  (interactive "fTranscript: ")
  (let* ((record (or (cdr (assoc file rata-agent-session--history-records))
                     (rata-agent-session-transcript-record
                      (rata-agent-session--transcript-text file) file)))
         (directory (plist-get record :directory))
         (parent (file-name-directory (expand-file-name file)))
         (project (or (plist-get record :project)
                      (when (and (equal (file-name-nondirectory (directory-file-name parent))
                                        "transcripts")
                                 (equal (file-name-nondirectory
                                         (directory-file-name (expand-file-name ".." parent)))
                                        ".agent-shell"))
                        (expand-file-name "../.." parent))
                      default-directory)))
    (setq record (plist-put record :project project)
          record (plist-put record :directory
                            (if (and (stringp directory) (not (file-remote-p directory))
                                     (file-directory-p directory))
                                directory project)))
    (unless (rata-agent-session--nonempty-string-p (plist-get record :agent))
      (setq record (plist-put record :agent "Unknown agent")))
    (unless (plist-get record :owner)
      (unless (yes-or-no-p
               "This older transcript does not identify its workflow. Resume as a normal interactive agent? ")
        (user-error "Session not resumed"))
      (setq record (plist-put record :owner "interactive")))
    (rata-agent-session-resume-record record)))

(defun rata-agent-session--frontmatter-owner (args)
  "Add policy ownership to upstream transcript header ARGS, in memory only."
  (if (derived-mode-p 'agent-shell-mode)
      (list (cons (cons "rata_owner" (rata-agent-center--session-owner (current-buffer)))
                  (car args)))
    args))

(with-eval-after-load 'agent-shell
  (advice-add 'agent-shell--make-transcript-frontmatter :filter-args
              #'rata-agent-session--frontmatter-owner))

(defun rata-agent-session--resume-action-filter (command)
  "Expose Embark's COMMAND only for a transcript with a known session ID."
  (when (fboundp 'embark--targets)
    (when-let* ((target (seq-find (lambda (target) (eq (plist-get target :type) 'rata-agent-transcript))
                                 (embark--targets)))
                (file (plist-get target :target))
                (record (or (cdr (assoc file rata-agent-session--history-records))
                            (condition-case nil
                                (rata-agent-session-transcript-record
                                 (rata-agent-session--transcript-text file) file)
                              (error nil))))
                ((rata-agent-session--nonempty-string-p (plist-get record :session-id)))
                ((member (plist-get record :owner) '(nil "interactive"))))
      command)))

(defvar rata-agent-session-embark-map
  (let ((map (make-sparse-keymap)))
    (define-key map (kbd "RET") #'find-file)
    (define-key map (kbd "r") '(menu-item "Resume session" rata-agent-session-resume-transcript
                                         :filter rata-agent-session--resume-action-filter))
    map))
(with-eval-after-load 'embark
  (add-to-list 'embark-keymap-alist '(rata-agent-transcript . rata-agent-session-embark-map))
  (add-to-list 'embark-default-action-overrides '(rata-agent-transcript . find-file)))

(defun rata-agent-session-remember (record)
  "Remember valid RECORD once, capped at ten, newest first."
  (when (rata-agent-session--valid-record-p record)
    (setq rata-agent-session-recently-closed
          (seq-take
           (cons record
                 (seq-remove (lambda (old)
                               (and (equal (plist-get old :session-id) (plist-get record :session-id))
                                    (equal (plist-get old :agent-id) (plist-get record :agent-id))
                                    (equal (plist-get old :directory) (plist-get record :directory))))
                             rata-agent-session-recently-closed)) 10))))

(defun rata-agent-session--removed (entry)
  "Archive ENTRY after removal; batch fixture agents never enter real savehist."
  (unless noninteractive
    (when-let* ((record (rata-agent-session-record entry)))
      (rata-agent-session-remember record))))

(defun rata-agent-session--worktree-finished (directory _branch _base)
  "Keep closed sessions usable after DIRECTORY's transcripts are copied out.
The finish operation binds `default-directory' to the main checkout. Match
the session ID in a copy, including the collision suffix, before linking it."
  (let ((main (file-name-as-directory default-directory))
        (old (file-name-as-directory (expand-file-name directory))))
    (setq rata-agent-session-recently-closed
          (mapcar
           (lambda (record)
             (if (not (equal (file-name-as-directory (plist-get record :directory)) old))
                 record
               (let* ((file (plist-get record :transcript))
                      (name (and file (file-name-nondirectory file)))
                      (copies (expand-file-name ".agent-shell/transcripts" main))
                      (candidates
                       (when name
                         (list (expand-file-name name copies)
                               (expand-file-name
                                (format "%s-%s.%s" (file-name-base name)
                                        (file-name-nondirectory (directory-file-name directory))
                                        (or (file-name-extension name) "")) copies))))
                      (copy (seq-find
                             (lambda (candidate)
                               (and (file-exists-p candidate)
                                    (equal (plist-get record :session-id)
                                           (plist-get (rata-agent-session-transcript-record
                                                       (rata-agent-session--transcript-text candidate)
                                                       candidate) :session-id)))) candidates))
                      (updated (copy-sequence record)))
                 (setq updated (plist-put updated :directory main)
                       updated (plist-put updated :original-directory
                                          (or (plist-get record :original-directory)
                                              (plist-get record :directory)))
                       updated (plist-put updated :project main)
                       updated (plist-put updated :layout (rata-agent-center--current-layout)))
                 (plist-put updated :transcript copy))))
           rata-agent-session-recently-closed))))

(defun rata-agent-session-closed-groups (folded)
  "Recently closed rows for the panel, omitted while their group is FOLDED."
  (when rata-agent-session-recently-closed
    (let ((fold (member rata-agent-session-closed-group folded)))
      (list
       (cons (propertize (format "Recently closed%s" (if fold " [folded]" ""))
                         'face 'rata-agent-center-group-heading 'rata-agent-center-heading t
                         'rata-agent-center-layout rata-agent-session-closed-group)
             (unless fold
               (mapcar (lambda (record)
                         (list (append (list :session-record t :group-key rata-agent-session-closed-group)
                                       record)
                               (vector "closed" (or (plist-get record :agent) "?")
                                       (truncate-string-to-width
                                        (or (plist-get record :title) (plist-get record :session-id))
                                        rata-agent-center--title-width nil nil "…")
                                       "" (or (plist-get record :project) ""))))
                       rata-agent-session-recently-closed)))))))

(defun rata-agent-session-row-action (action id)
  "Handle closed row ID's ACTION, returning non-nil only for a session row."
  (when (and (listp id) (plist-get id :session-record))
    (pcase action
      ('resume (rata-agent-session-resume-record id))
      ('transcript
       (let ((file (plist-get id :transcript)))
         (unless (and file (file-exists-p file)) (user-error "Session transcript is unavailable"))
         (display-buffer (find-file-noselect file)))))
    t))

(add-hook 'rata-agent-removed-functions #'rata-agent-session--removed)
(add-hook 'rata-agent-worktree-finished-hook #'rata-agent-session--worktree-finished)
(add-hook 'kill-emacs-hook #'rata-agent-session-save-live)

(with-eval-after-load 'general
  (rata-leader :states '(normal visual)
    "aisO" '(rata-agent-session-restore :which-key "restore saved agents")
    "aish" '(rata-agent-session-history :which-key "agent transcript history")))

(provide 'init-agent-sessions)
