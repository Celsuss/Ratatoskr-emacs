;;; -*- lexical-binding: t; -*-
;;; rata-agent-history.el --- Cooperative agent-shell history restoration

;; agent-shell 0.87.4 buffers history, then renders it in one callback.  Keep
;; upstream's initialization and finalization (including its prompt/undo fixes),
;; but defer its completion callback while we dispatch the buffered events.
;; Do not edit Elpaca's ignored sources: this integration is version guarded.

(require 'cl-lib)
(require 'map)
(require 'subr-x)

(defgroup rata-agent-history nil
  "Responsive agent-shell history restoration."
  :group 'tools)

(defcustom rata-agent-history-slice-seconds 0.01
  "Soft time budget for one history rendering slice, in seconds."
  :group 'rata-agent-history
  :type 'number)

(defcustom rata-agent-history-chunk-characters 4096
  "Maximum characters in a replayed text chunk.
Large text messages are split; adjacent compatible chunks are combined."
  :group 'rata-agent-history
  :type 'integer)

(defvar rata-agent-history--replaying nil
  "Non-nil while historical notifications are being dispatched.")
(defvar rata-agent-history--inhibit-chat nil
  "Non-nil when completion must not schedule a full-buffer chat rescan.")
(defvar rata-agent-history--transcript-parts nil
  "Transcript pieces collected within one rendering slice.")
(defvar-local rata-agent-history--job nil
  "Current history job, or nil.  Its identity invalidates stale timers.")
(defvar-local rata-agent-history--status nil
  "History progress shown in the shell mode line.")

(cl-defstruct (rata-agent-history--job
               (:constructor rata-agent-history--make-job))
  state client session turns events deferred label-start (offset 0) callback timer (rendered 0))

(declare-function agent-shell--pop-pending-restore "agent-shell")
(declare-function agent-shell--create-bootstrapping-placeholders "agent-shell")
(declare-function agent-shell--on-notification "agent-shell")
(declare-function agent-shell--state "agent-shell")
(declare-function agent-shell--append-transcript "agent-shell")
(declare-function agent-shell--update-bootstrapping-fragment "agent-shell")
(declare-function agent-shell--make-boxed-message "agent-shell")
(declare-function rata-agent-history-transport-install "rata-agent-history-transport")
(declare-function agent-shell-chat--relabel "agent-shell-chat-mode")
(defvar comint-last-prompt)
(defvar agent-shell--state)
(defvar agent-shell--version)
(defvar agent-shell-session-restore-verbosity)
(defvar agent-shell-activity-group-expand-by-default)
(defvar agent-shell-tool-use-expand-by-default)
(defvar agent-shell-thought-process-expand-by-default)
(defvar shell-maker-inhibit-auto-scroll)
(defvar agent-shell-chat--relabel-timer)

(defun rata-agent-history--valid-p (job)
  "Whether JOB still belongs to this shell and session."
  (and (eq job rata-agent-history--job)
       (eq (rata-agent-history--job-state job) agent-shell--state)
       (eq (rata-agent-history--job-client job)
           (map-elt agent-shell--state :client))
       (equal (rata-agent-history--job-session job)
              (map-nested-elt agent-shell--state '(:session :id)))))

(defun rata-agent-history--dispose ()
  "Invalidate this buffer's replay and release its queued history."
  (when rata-agent-history--job
    (let ((job rata-agent-history--job))
      (when-let* ((timer (rata-agent-history--job-timer job)))
	(cancel-timer timer))
      (when-let* ((marker (rata-agent-history--job-label-start job)))
        (set-marker marker nil))
      (setf (rata-agent-history--job-turns job) nil
            (rata-agent-history--job-events job) nil
            (rata-agent-history--job-deferred job) nil
            (rata-agent-history--job-callback job) nil
            (rata-agent-history--job-timer job) nil))
    (setq rata-agent-history--job nil
          rata-agent-history--status nil)
    (force-mode-line-update)))

(defun rata-agent-history--text-key (event)
  "Return a compatibility key for a plain text EVENT, or nil."
  (let* ((params (map-elt event 'params))
         (update (map-elt params 'update))
         (content (map-elt update 'content)))
    (when (and (equal (map-elt event 'method) "session/update")
               (member (map-elt update 'sessionUpdate)
                       '("user_message_chunk" "agent_message_chunk" "agent_thought_chunk"))
               (equal (map-elt content 'type) "text")
               (stringp (map-elt content 'text)))
      ;; Preserve every field except the text, including messageId and sessionId.
      (list (assq-delete-all 'update (copy-sequence params))
            (assq-delete-all 'content (copy-sequence update))
            (assq-delete-all 'text (copy-sequence content))))))

(defun rata-agent-history--next (job)
  "Take one bounded notification from JOB, preserving turn boundaries."
  (unless (rata-agent-history--job-events job)
    (setf (rata-agent-history--job-events job)
          (pop (rata-agent-history--job-turns job))))
  (when-let* ((event (car (rata-agent-history--job-events job))))
    (let ((key (rata-agent-history--text-key event)))
      (if (not key)
          (pop (rata-agent-history--job-events job))
        (let ((remaining (max 1 rata-agent-history-chunk-characters))
              (count 0) parts)
          ;; Never merge across a turn, tool event, message ID or content type.
          (while (and (> remaining 0) (< count 64)
                      (rata-agent-history--job-events job)
                      (equal key (rata-agent-history--text-key
                                  (car (rata-agent-history--job-events job)))))
            (let* ((text (map-nested-elt
                          (car (rata-agent-history--job-events job))
                          '(params update content text)))
                   (offset (rata-agent-history--job-offset job))
                   (end (min (length text) (+ offset remaining))))
              (push (substring text offset end) parts)
              (cl-incf count)
              (cl-decf remaining (- end offset))
              (if (= end (length text))
                  (progn
                    (pop (rata-agent-history--job-events job))
                    (setf (rata-agent-history--job-offset job) 0))
                (setf (rata-agent-history--job-offset job) end))))
          (let ((copy (copy-tree event)))
            (setcdr (assq 'text (map-nested-elt copy '(params update content)))
                    (apply #'concat (nreverse parts)))
            copy))))))

(defun rata-agent-history--transcript (original &rest args)
  "Batch historical transcript ARGS; otherwise call ORIGINAL normally."
  (if rata-agent-history--replaying
      (when (plist-get args :file-path)
        (push args rata-agent-history--transcript-parts))
    (apply original args)))

(defun rata-agent-history--flush-transcript ()
  "Write this slice's transcript pieces once, in their original order."
  (when rata-agent-history--transcript-parts
    (let* ((parts (nreverse rata-agent-history--transcript-parts))
           (rata-agent-history--replaying nil))
      (agent-shell--append-transcript
       :text (mapconcat (lambda (args) (plist-get args :text)) parts "")
       :file-path (plist-get (car parts) :file-path)))))

(defun rata-agent-history--emit (original &rest args)
  "Keep historical activity from observers; call ORIGINAL for live ARGS."
  (unless rata-agent-history--replaying
    (apply original args)))

(defun rata-agent-history--notification (original &rest args)
  "Hold new notifications while replay runs, preserving ARGS for ORIGINAL."
  (if (and rata-agent-history--job (not rata-agent-history--replaying)
           (eq (plist-get args :state)
               (rata-agent-history--job-state rata-agent-history--job)))
      (push args (rata-agent-history--job-deferred rata-agent-history--job))
    (apply original args)))

(defun rata-agent-history--chat-schedule (original &rest args)
  "Avoid rescanning the entire growing history for every rendering slice."
  (unless (or rata-agent-history--job rata-agent-history--inhibit-chat)
    (apply original args)))

(defun rata-agent-history--chat-relabel (original buffer)
  "Defer an already scheduled chat relabel of BUFFER until history settles."
  (if (and (buffer-live-p buffer)
           (buffer-local-value 'rata-agent-history--job buffer))
      (with-current-buffer buffer (setq agent-shell-chat--relabel-timer nil))
    (funcall original buffer)))

(defun rata-agent-history--label-through (job end)
  "Label the completed history in JOB up to END, without rescanning old turns."
  (let ((start (rata-agent-history--job-label-start job)))
    (when (and start (< start end) (bound-and-true-p agent-shell-chat--labeled))
      (save-restriction
        (narrow-to-region start end)
        (agent-shell-chat--relabel)))
    (when start (set-marker start (rata-agent-history--label-context-start end)))))

(defun rata-agent-history--label-context-start (end)
  "Include whitespace and its preceding character when labeling after END."
  (save-excursion
    (goto-char end)
    (skip-chars-backward " \t\n")
    (max (point-min) (1- (point)))))

(defun rata-agent-history--new-fragment (original model &rest args)
  "Restrict a new ungrouped fragment's lookup to its insertion boundary.
Upstream searches the entire buffer even with CREATE-NEW.  A new ungrouped
fragment only needs the preceding newlines; its returned positions and cache
markers remain absolute.  Grouped and existing fragments retain normal lookup."
  (if (and rata-agent-history--replaying (plist-get args :create-new)
           (not (map-elt model :group-id)) (not (map-elt model :group-qualified-id)))
      (save-restriction
        (narrow-to-region (rata-agent-history--insertion-start) (point-max))
        (apply original model args))
    (apply original model args)))

(defun rata-agent-history--new-text (original &rest args)
  "Restrict an explicitly new plain text entry's lookup to its boundary."
  (if (and rata-agent-history--replaying (plist-get args :create-new))
      (save-restriction
        (narrow-to-region (rata-agent-history--insertion-start) (point-max))
        (apply original args))
    (apply original args)))

(defun rata-agent-history--insertion-start ()
  "Keep the three lines upstream's visible-newline calculation inspects.
Two characters are insufficient: an invisible prompt terminator can cover
those characters, and omitting its preceding newline adds unwanted padding."
  (save-excursion
    (goto-char (point-max))
    (forward-line -3)
    (point)))

(defun rata-agent-history--finish (job &optional reason)
  "Finish JOB using upstream's finalizer.  REASON marks partial history."
  (let ((callback (rata-agent-history--job-callback job))
        (deferred (rata-agent-history--job-deferred job))
        (label-start (copy-marker (rata-agent-history--job-label-start job)))
        (state (rata-agent-history--job-state job)))
    (rata-agent-history--dispose)
    ;; The upstream callback renders pending history and then continues session
    ;; initialization.  History is already dispatched: supply one nonempty turn
    ;; and skip its dispatch, retaining upstream's trailing-user marker, folds,
    ;; deferred markup, undo reset and exactly-once session-restored event.
    (map-put! state :pending-restore
              (list (cons :prompt-turns (list (list t)))))
    (unwind-protect
        (let ((rata-agent-history--inhibit-chat t))
          (cl-letf (((symbol-function 'agent-shell--replay-turn) #'ignore))
            (funcall callback))
          ;; Only the last turn and live prompt remain to be labeled.  Earlier
          ;; turns were labeled once at their boundaries, during rendering.
          (when (bound-and-true-p agent-shell-chat--labeled)
            (save-restriction
              (narrow-to-region label-start (point-max))
              (agent-shell-chat--relabel))))
      (set-marker label-start nil))
    (dolist (args (nreverse deferred))
      (apply #'agent-shell--on-notification args))
    (when reason
      (agent-shell--update-bootstrapping-fragment
       :state state :block-id "rata_history_partial"
       :body (agent-shell--make-boxed-message
              :text (concat "Partial conversation history: " reason)))
      (message "Agent history: %s" reason))))

(defun rata-agent-history--step (buffer job)
  "Render one slice of JOB in BUFFER, then return to the command loop."
  (when (buffer-live-p buffer)
    (with-current-buffer buffer
      (if (not (rata-agent-history--valid-p job))
          (when (eq job rata-agent-history--job)
            (rata-agent-history--dispose))
        (condition-case err
            (progn
              (let* ((state (rata-agent-history--job-state job))
                     (saved-requests (map-elt state :active-requests))
                     (deadline (+ (float-time) (max 0.001 rata-agent-history-slice-seconds)))
                     (rata-agent-history--replaying t)
                     (rata-agent-history--transcript-parts nil)
                     (shell-maker-inhibit-auto-scroll t)
                     ;; Old tool calls are finished.  Leave bodies folded and let
                     ;; upstream render them when the user expands them.
                     (agent-shell-activity-group-expand-by-default nil)
                     (agent-shell-tool-use-expand-by-default nil)
                     (agent-shell-thought-process-expand-by-default nil)
                     (buffer-undo-list t)
                     (count 0))
		(map-put! state :active-requests
                          (cons (list (cons :method "session/load")) saved-requests))
		(unwind-protect
                    (save-mark-and-excursion
                      (save-restriction
			(widen)
			(when (and comint-last-prompt
                                   (marker-position (car comint-last-prompt)))
                          (set-marker-insertion-type (car comint-last-prompt) t)
                          (narrow-to-region (point-min) (car comint-last-prompt)))
			(while (and (< count 32) (< (float-time) deadline)
                                    (or (rata-agent-history--job-events job)
					(rata-agent-history--job-turns job)))
                          (when-let* ((event (rata-agent-history--next job)))
                            (when (and (equal (map-nested-elt event '(params update sessionUpdate))
                                              "user_message_chunk")
                                       (not (equal (map-elt state :last-entry-type) "user_message_chunk")))
                              (rata-agent-history--label-through job (point-max)))
                            (agent-shell--on-notification :state state :acp-notification event)
                            (cl-incf count)
                            (cl-incf (rata-agent-history--job-rendered job))))))
                  (map-put! state :active-requests saved-requests)
                  (rata-agent-history--flush-transcript))
		(setq rata-agent-history--status
                      (format " History: %d" (rata-agent-history--job-rendered job)))
		(force-mode-line-update))
              (if (or (rata-agent-history--job-events job)
                      (rata-agent-history--job-turns job))
                  (setf (rata-agent-history--job-timer job)
                        (run-at-time 0.01 nil #'rata-agent-history--step buffer job))
                ;; Complete outside undo inhibition: upstream must rebuild the
                ;; undo positions for type-ahead shifted by these insertions.
                (rata-agent-history--finish job)))
          ((error quit)
           (if (eq job rata-agent-history--job)
               (rata-agent-history--finish job (error-message-string err))
             (display-warning 'rata-agent-history (error-message-string err)))))))))

(defun rata-agent-history--finalize (original &rest args)
  "Defer ORIGINAL's initialization callback until full history is replayed."
  (if (not (and (eq agent-shell-session-restore-verbosity 'full)
                (map-elt agent-shell--state :pending-restore)))
      (apply original args)
    (let ((callback (plist-get args :on-session-init))
          (buffer (current-buffer)))
      (apply original
             (plist-put args :on-session-init
                        (lambda ()
                          (rata-agent-history--dispose)
                          (let ((job (rata-agent-history--make-job
                                      :state agent-shell--state
                                      :client (map-elt agent-shell--state :client)
                                      :session (map-nested-elt agent-shell--state '(:session :id))
                                      :turns (agent-shell--pop-pending-restore agent-shell--state)
                                      :callback callback)))
                            (setq rata-agent-history--job job
                                  rata-agent-history--status " History: loading")
                            (agent-shell--create-bootstrapping-placeholders agent-shell--state)
                            (setf (rata-agent-history--job-label-start job)
                                  (copy-marker (rata-agent-history--label-context-start
                                                (if (and comint-last-prompt
                                                         (marker-position (car comint-last-prompt)))
                                                    (car comint-last-prompt)
                                                  (point-max)))))
                            (add-hook 'kill-buffer-hook #'rata-agent-history--dispose nil t)
                            (add-hook 'change-major-mode-hook #'rata-agent-history--dispose nil t)
                            (unless (and (listp mode-line-process)
                                         (memq 'rata-agent-history--status mode-line-process))
                              (setq-local mode-line-process
                                          (list mode-line-process 'rata-agent-history--status)))
                            (setf (rata-agent-history--job-timer job)
                                  (run-at-time 0.01 nil #'rata-agent-history--step buffer job)))))))))

(defun rata-agent-history--submit (original &rest args)
  "Keep editable input intact while history loads; otherwise call ORIGINAL."
  (when rata-agent-history--job
    (user-error "Loading conversation history; wait or M-x rata-agent-history-cancel"))
  (apply original args))

(defun rata-agent-history--handle (original &rest args)
  "Hold programmatic prompts during restoration, then call ORIGINAL."
  (if rata-agent-history--job
      (when (plist-get args :command)
        (user-error "Loading conversation history; prompt was not submitted"))
    (apply original args)))

(defun rata-agent-history--shutdown (original &rest args)
  "Invalidate history timers before ORIGINAL shuts down or restarts a shell."
  (rata-agent-history--dispose)
  (apply original args))

(defun rata-agent-history--interrupt (original &rest args)
  "Cancel a local replay, or let ORIGINAL interrupt a live agent turn."
  (if rata-agent-history--job
      (rata-agent-history-cancel)
    (apply original args)))

(defun rata-agent-history-cancel ()
  "Stop rendering older history and leave the resumed session usable.
The displayed history is partial; resume again to restore all of it."
  (interactive)
  (unless rata-agent-history--job
    (user-error "No conversation history is loading"))
  (rata-agent-history--finish rata-agent-history--job "loading cancelled"))

(defun rata-agent-history-install ()
  "Install the tested integration, degrading to a short restore on drift."
  (if (and (equal agent-shell--version "0.87.4")
           (cl-every #'fboundp '(agent-shell--finalize-session-init
                                 agent-shell--pop-pending-restore
                                 agent-shell--replay-turn agent-shell--render-pending-restore)))
      (progn
        (require 'rata-agent-history-transport)
        (rata-agent-history-transport-install)
        (dolist (entry '((agent-shell--finalize-session-init . rata-agent-history--finalize)
			 (agent-shell-submit . rata-agent-history--submit)
			 (agent-shell--handle . rata-agent-history--handle)
                         (agent-shell--shutdown . rata-agent-history--shutdown)
                         (agent-shell-interrupt . rata-agent-history--interrupt)
			 (agent-shell--append-transcript . rata-agent-history--transcript)
                         (agent-shell--on-notification . rata-agent-history--notification)
                         (agent-shell-chat--schedule-relabel . rata-agent-history--chat-schedule)
                         (agent-shell-chat--relabel-buffer . rata-agent-history--chat-relabel)
                         (agent-shell-ui-update-fragment . rata-agent-history--new-fragment)
                         (agent-shell-ui-update-text . rata-agent-history--new-text)
			 (agent-shell--emit-event . rata-agent-history--emit)))
          (advice-add (car entry) :around (cdr entry))))
    (setq agent-shell-session-restore-verbosity 'first-last)
    (display-warning 'rata-agent-history
                     "agent-shell changed; using first-last history until the responsive restore integration is verified")))

(provide 'rata-agent-history)
;;; rata-agent-history.el ends here
