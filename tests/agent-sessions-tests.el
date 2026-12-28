;;; -*- lexical-binding: t; -*-
;;; agent-sessions-tests.el --- Fixture-only session history coverage

(require 'ert)
(require 'cl-lib)

(defun rata-test-session-record (id &optional directory)
  "A serializable fixture record for ID in DIRECTORY."
  (list :session-id id :agent-id "codex" :agent "Codex"
        :directory (or directory temporary-file-directory)
        :project (or directory temporary-file-directory)
        :layout "fixture" :title "Fixture task" :transcript nil))

(ert-deftest rata-test-agent-session-serialization ()
  "Only data is serialized; malformed versions/records cannot start sessions."
  (let* ((records (list (rata-test-session-record "fixture-1")))
         (text (rata-agent-session-serialize records))
         (file (make-temp-file "rata-session-")))
    (unwind-protect
        (progn
          (should (equal (rata-agent-session-deserialize text) records))
          (rata-agent-session-write records file)
          (should (equal (rata-agent-session-read file) records))
          (should-error (rata-agent-session-deserialize "{\"version\":99,\"sessions\":[]}"))
          (should-error (rata-agent-session-deserialize
                         "{\"version\":1,\"sessions\":[{\"session-id\":3}]}"))
          (should-error (rata-agent-session-deserialize "#.(error \"do not eval\")")))
      (delete-file file))))

(ert-deftest rata-test-agent-session-transcript-parser-and-discovery ()
  "Parse upstream frontmatter and discover only fixture project transcripts."
  (require 'agent-shell)
  (let* ((root (make-temp-file "rata-session-project-" t))
         (dir (expand-file-name ".agent-shell/transcripts" root))
         (file (expand-file-name "fixture.md" dir))
         (text (concat (agent-shell--make-transcript-frontmatter
                        '(("agent" . "Codex") ("session_id" . "fixture-\"id")
                          ("working_directory" . "/does-not-exist/removed-worktree/")
                          ("started" . "2026-11-17T10:00:00+01:00")))
                       "# Agent Shell Transcript\n\n## User (2026-11-17)\n\nFix the fixture\n\n"
                       "## Agent (2026-11-17)\n\nAnswer\n")))
    (unwind-protect
        (progn
          (make-directory dir t)
          (write-region text nil file)
          (let ((record (rata-agent-session-transcript-record text file)))
            (should (equal (plist-get record :session-id) "fixture-\"id"))
            (should (equal (plist-get record :first-prompt) "Fix the fixture")))
          (let ((records (rata-agent-session-transcripts (list root))))
            (should (= (length records) 1))
            (should (equal (plist-get (car records) :transcript) file))
            ;; A finished worktree's transcript is still usable from its main copy.
            (should (file-equal-p (plist-get (car records) :directory) root)))
          (should-not (plist-get (rata-agent-session-transcript-record
                                  "No frontmatter\n" file) :session-id))
          ;; Long sessions remain discoverable: only their header is needed.
          (write-region (make-string (* 2 1024 1024) ?x) nil file t)
          (should (= (length (rata-agent-session-transcripts (list root))) 1)))
      (delete-directory root t))))

(ert-deftest rata-test-agent-session-resume-pins-agent-and-layout ()
  "The public resume command receives the saved config without a picker."
  (require 'agent-shell)
  (let* ((record (rata-test-session-record "fixture-session"))
         (config '((:identifier . codex) (:mode-line-name . "Codex")))
         (persp-mode nil)
         (started nil) (layouts nil))
    (cl-letf (((symbol-function 'agent-shell--resolved-agent-configs) (lambda () (list config)))
              ((symbol-function 'agent-shell-select-config)
               (lambda (&rest _) (ert-fail "Unexpected agent picker")))
              ((symbol-function 'rata-agent-center--switch-layout)
               (lambda (layout) (push layout layouts)))
              ((symbol-function 'agent-shell--start)
               (lambda (&rest args) (setq started (cons default-directory args)))))
      (rata-test-agent-center--with-registry
        (rata-agent-session-resume-record record))
      (should (equal layouts '("fixture")))
      (should (equal (plist-get (cdr started) :session-id) "fixture-session"))
      (should (equal (plist-get (cdr started) :config) config))
      (should (file-equal-p (car started) temporary-file-directory))
      (setq started nil)
      (should-error (rata-agent-session-resume-record
                     (plist-put (copy-sequence record) :agent-id "missing-agent"))
                    :type 'user-error)
      (should-not started))))

(ert-deftest rata-test-agent-session-fallback-directory-confirmation ()
  "A preserved transcript never silently moves a session into the main checkout."
  (let ((record (plist-put (rata-test-session-record "fixture-fallback")
                           :original-directory "/removed-fixture-worktree/"))
        (questions 0))
    (cl-letf (((symbol-function 'yes-or-no-p) (lambda (_) (cl-incf questions) nil))
              ((symbol-function 'agent-shell-resume-session)
               (lambda (_) (ert-fail "Declined fallback started a session"))))
      (should-error (rata-agent-session-resume-record record) :type 'user-error)
      (should (= questions 1)))))

(ert-deftest rata-test-agent-session-shutdown-isolation ()
  "Shutdown captures interactive identities, excludes loops, and skips batch writes."
  (rata-test-agent-center--with-registry
    (let* ((directory (make-temp-file "rata-session-state-" t))
           (rata-agent-session-file (expand-file-name "sessions.json" directory)))
      (unwind-protect
          (with-temp-buffer
            (setq-local default-directory (file-name-as-directory directory))
            (setq-local major-mode 'agent-shell-mode)
            (setq-local agent-shell--state
                        '((:agent-config (:identifier . codex) (:mode-line-name . "Codex"))
                          (:session (:id . "live-fixture"))))
            (rata-agent-center--add-entry (current-buffer) :layout "fixture" :state 'ready)
            (write-region "prior state" nil rata-agent-session-file)
            (let ((noninteractive t)) (rata-agent-session-save-live))
            (should (equal (rata-agent-session--read-text rata-agent-session-file) "prior state"))
            (let ((noninteractive nil)) (rata-agent-session-save-live))
            (let ((records (rata-agent-session-read rata-agent-session-file)))
              (should (= (length records) 1))
              (should (equal (plist-get (car records) :session-id) "live-fixture")))
            ;; Still record an open shell after panel tracking was disabled.
            (let ((shell (current-buffer)))
              (clrhash rata-agent-center--registry)
              (cl-letf (((symbol-function 'agent-shell-buffers) (lambda () (list shell))))
                (let ((noninteractive nil)) (rata-agent-session-save-live)))
              (should (= (length (rata-agent-session-read rata-agent-session-file)) 1)))
            (rata-agent-center--add-entry (current-buffer) :state 'ready)
            (setq-local agent-shell--state
                        (list (cons :agent-config
                                    (list (cons :buffer-name "Claude loop")
                                          (cons :identifier 'codex) (cons :mode-line-name "Codex")))
                              (cons :session '((:id . "loop-fixture")))))
            (let ((noninteractive nil)) (rata-agent-session-save-live))
            (should-not (rata-agent-session-read rata-agent-session-file))
            (should (memq #'rata-agent-session-save-live kill-emacs-hook)))
        (delete-directory directory t)))))

(ert-deftest rata-test-agent-session-recent-cap-and-panel ()
  "Cleanup is archived from render, capped at ten, and folded at the bottom."
  (rata-test-agent-center--with-registry
    (let ((rata-agent-session-recently-closed nil)
          (rata-agent-center--removed-entries nil)
          (rata-agent-center--folded (list rata-agent-session-closed-group))
          (noninteractive nil)
          (panel nil))
      (unwind-protect
          (with-temp-buffer
            (setq-local major-mode 'agent-shell-mode)
            (setq-local agent-shell--state
                        '((:agent-config (:identifier . codex) (:mode-line-name . "Codex"))
                          (:session (:id . "closed-fixture"))))
            (rata-agent-center--add-entry (current-buffer) :layout "fixture"
                                         :project temporary-file-directory :state 'ready)
            (rata-agent-center--handle-event
             (current-buffer) (rata-test-agent-center--ev 'clean-up))
            (should-not rata-agent-session-recently-closed)
            (cl-letf (((symbol-function 'rata-agent-center--panel-windows) #'ignore))
              (rata-agent-center--render))
            (should (equal (plist-get (car rata-agent-session-recently-closed) :session-id)
                           "closed-fixture"))
            (setq panel (rata-agent-center--refresh-buffer))
            (with-current-buffer panel
              (should (string-match-p "Recently closed" (buffer-string)))
              (should-not tabulated-list-entries)
              (goto-char (point-min))
              (rata-agent-center-toggle-group)
              (should (= (length tabulated-list-entries) 1))
              (forward-line 1)
              (let (resumed)
                (cl-letf (((symbol-function 'rata-agent-session-resume-record)
                           (lambda (record) (setq resumed record))))
                  (rata-agent-center-visit))
                (should (equal (plist-get resumed :session-id) "closed-fixture"))))
            (dotimes (n 12)
              (rata-agent-session-remember (rata-test-session-record (format "id-%d" n))))
            (should (= (length rata-agent-session-recently-closed) 10))
            (rata-agent-session-remember (rata-test-session-record "id-11"))
            (should (= (length rata-agent-session-recently-closed) 10)))
        (when (buffer-live-p panel) (kill-buffer panel))))))

(ert-deftest rata-test-agent-session-startup-keys ()
  "Restore/history coexist with the existing Codex key."
  (should (featurep 'init-agent-sessions))
  (should (eq (rata-test--leader-lookup "SPC a i s O") 'rata-agent-session-restore))
  (should (eq (rata-test--leader-lookup "SPC a i s h") 'rata-agent-session-history))
  (should (eq (rata-test--leader-lookup "SPC a i s o") 'agent-shell-openai-start-codex)))

(ert-deftest rata-test-agent-session-policy-ownership ()
  "Owned role/loop sessions cannot escape their tool policy through normal restore."
  (require 'agent-shell)
  (rata-test-agent-center--with-registry
    (with-temp-buffer
      (setq-local major-mode 'agent-shell-mode)
      (dolist (owner '("engineering-team" "claude-loop" "interactive"))
        (setq-local agent-shell--state
                    (list (cons :agent-config
                                (list (cons :identifier 'codex) (cons :mode-line-name "Codex")
                                      (cons :buffer-name
                                            (pcase owner
                                              ("engineering-team" "Team fixture reviewer run")
                                              ("claude-loop" "Claude loop")
                                              (_ "Codex")))))
                          (cons :session '((:id . "policy-fixture")))))
        (rata-agent-center--add-entry (current-buffer) :state 'ready)
        (let* ((header (agent-shell--make-transcript-frontmatter
                        '(("agent" . "Codex") ("session_id" . "policy-fixture"))))
               (record (rata-agent-session-transcript-record header "/tmp/fixture.md")))
          (should (equal (plist-get record :owner) owner))
          (when (equal owner "claude-loop")
            ;; A cosmetic setting change cannot turn a running owned shell
            ;; into a normal restore/broadcast target.
            (setf (alist-get :buffer-name (alist-get :agent-config agent-shell--state))
                  "Renamed loop")
            (should (rata-agent-center--loop-shell-p (current-buffer))))
          (if (equal owner "interactive")
              (should (rata-agent-session-record (rata-agent-center--entry (current-buffer))))
            (should-not (rata-agent-session-record (rata-agent-center--entry (current-buffer))))
            (should-error (rata-agent-center--require-interactive-shell (current-buffer))
                          :type 'user-error)
            (setq record (plist-put record :directory temporary-file-directory)
                  record (plist-put record :project temporary-file-directory))
            (cl-letf (((symbol-function 'agent-shell--start)
                       (lambda (&rest _) (ert-fail "Owned session escaped its owner"))))
              (should-error (rata-agent-session-resume-record record) :type 'user-error))))))))

(ert-deftest rata-test-agent-session-legacy-transcript-confirmation ()
  "Unknown ownership requires explicit runtime confirmation; decline starts nothing."
  (let ((file (make-temp-file "rata-session-legacy-")) (resumed nil) (questions 0))
    (unwind-protect
        (progn
          (write-region "---\nagent: \"Codex\"\nsession_id: \"legacy\"\nworking_directory: \"/tmp/\"\n---\n"
                        nil file)
          (cl-letf (((symbol-function 'rata-agent-session-resume-record)
                     (lambda (record) (push record resumed)))
                    ((symbol-function 'yes-or-no-p)
                     (lambda (_) (cl-incf questions) nil)))
            (should-error (rata-agent-session-resume-transcript file) :type 'user-error)
            (should-not resumed))
          (cl-letf (((symbol-function 'rata-agent-session-resume-record)
                     (lambda (record) (push record resumed)))
                    ((symbol-function 'yes-or-no-p)
                     (lambda (_) (cl-incf questions) t)))
            (rata-agent-session-resume-transcript file))
          (should (= questions 2))
          (should (= (length resumed) 1))
          (should (equal (plist-get (car resumed) :owner) "interactive")))
      (delete-file file))))

(ert-deftest rata-test-agent-session-consult-and-embark ()
  "Consult annotates fixture transcripts; resume is offered only for eligible identities."
  (require 'consult)
  (let* ((root (make-temp-file "rata-session-picker-" t))
         (directory (expand-file-name ".agent-shell/transcripts" root))
         (file (expand-file-name "fixture.md" directory))
         (projectile-known-projects nil)
         (visited nil))
    (unwind-protect
        (progn
          (make-directory directory t)
          (write-region "---\nagent: \"Codex\"\nsession_id: \"picker\"\n---\n\n## User (fixture)\n\nFix the fixture\n"
                        nil file)
          (cl-letf (((symbol-function 'project-known-project-roots) (lambda () (list root)))
                    ((symbol-function 'consult--read)
                     (lambda (candidates &rest args)
                       (should (equal candidates (list file)))
                       (should (eq (plist-get args :category) 'rata-agent-transcript))
                       (should (string-match-p "Fix the fixture"
                                               (funcall (plist-get args :annotate) file)))
                       file))
                    ((symbol-function 'find-file) (lambda (path) (setq visited path))))
            (rata-agent-session-history))
          (should (equal visited file))
          (let* ((record (plist-put (rata-test-session-record "picker" root) :owner "interactive"))
                 (rata-agent-session--history-records (list (cons file record))))
            (cl-letf (((symbol-function 'embark--targets)
                       (lambda () (list (list :type 'rata-agent-transcript :target file)))))
              (should (eq (rata-agent-session--resume-action-filter 'resume) 'resume))
              (setf (plist-get record :owner) "engineering-team")
              (should-not (rata-agent-session--resume-action-filter 'resume))
              (setf (plist-get record :owner) "interactive"
                    (plist-get record :session-id) nil)
              (should-not (rata-agent-session--resume-action-filter 'resume)))))
      (delete-directory root t))))

(ert-deftest rata-test-agent-session-module-deferred ()
  "The module loads alone without agent-shell, savehist or any session startup."
  (with-temp-buffer
    (should (zerop (process-file
                     (expand-file-name invocation-name invocation-directory) nil t nil
                     "-Q" "--batch" "-L" (expand-file-name "lisp" user-emacs-directory)
                     "-l" "init-agent-sessions"
                     "--eval" "(kill-emacs (if (featurep 'agent-shell) 1 0))")))))

(ert-deftest rata-test-agent-session-explicit-restore-picker ()
  "Reading saved state starts nothing until the user selects sessions."
  (let* ((rata-agent-session-file (make-temp-file "rata-session-restore-"))
         (records (list (rata-test-session-record "first") (rata-test-session-record "second")))
         (resumed nil))
    (unwind-protect
        (progn
          (rata-agent-session-write records rata-agent-session-file)
          (cl-letf (((symbol-function 'completing-read-multiple)
                     (lambda (_prompt choices &rest _)
                       (should-not resumed)
                       (should (= (length choices) 2))
                       (mapcar #'car choices)))
                    ((symbol-function 'rata-agent-session-resume-record)
                     (lambda (record) (push record resumed))))
            (rata-agent-session-restore))
          (should (equal (nreverse resumed) records)))
      (delete-file rata-agent-session-file))))

(ert-deftest rata-test-agent-session-closed-transcript-action ()
  "The panel's o action visits a closed transcript without opening an agent."
  (let* ((file (make-temp-file "rata-session-closed-"))
         (id (append (list :session-record t)
                     (plist-put (rata-test-session-record "closed") :transcript file)))
         (visited nil) (displayed nil))
    (unwind-protect
        (cl-letf (((symbol-function 'tabulated-list-get-id) (lambda () id))
                  ((symbol-function 'rata-agent-center--row-shell)
                   (lambda () (ert-fail "Closed row fell through to live shell action")))
                  ((symbol-function 'find-file-noselect)
                   (lambda (path) (setq visited path) (current-buffer)))
                  ((symbol-function 'display-buffer)
                   (lambda (buffer &rest _) (setq displayed buffer))))
          (rata-agent-center-show)
          (should (equal visited file))
          (should (eq displayed (current-buffer))))
      (delete-file file))))

(ert-deftest rata-test-agent-session-finished-worktree-transcript ()
  "Closed sessions follow preserved transcript copies without taking a name collision."
  (require 'agent-shell)
  (rata-test-agent-worktree--with-repo
    (rata-test-agent-worktree--answering '(t nil)
      (let* ((worktree (rata-agent-worktree-create repo "agent/session-history" t))
             (source (expand-file-name ".agent-shell/transcripts/chat.md" worktree))
             (other (expand-file-name ".agent-shell/transcripts/chat.md" repo))
             (record (rata-test-session-record "fixture-id" worktree))
             (rata-agent-session-recently-closed
              (list (plist-put record :transcript source))))
        (make-directory (file-name-directory source) t)
        (make-directory (file-name-directory other) t)
        (write-region "other transcript" nil other)
        (write-region (concat (agent-shell--make-transcript-frontmatter
                               '(("agent" . "Codex") ("session_id" . "fixture-id")))
                              "## User (fixture)\n\nTask\n") nil source)
        (rata-agent-worktree-finish-at worktree)
        (let* ((closed (car rata-agent-session-recently-closed))
               (copy (plist-get closed :transcript)))
          (should (file-equal-p (plist-get closed :directory) repo))
          (should (file-exists-p copy))
          (should-not (equal copy other))
          (should (equal (rata-agent-session--read-text other) "other transcript")))))))

(provide 'agent-sessions-tests)
