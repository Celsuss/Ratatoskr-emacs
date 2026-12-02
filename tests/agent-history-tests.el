;;; -*- lexical-binding: t; -*-
;;; agent-history-tests.el --- Synthetic history and lifecycle regressions

(require 'ert)
(require 'cl-lib)
(require 'rata-agent-history)

(defun rata-history-test-install ()
  "Load the installed packages only when a history test actually runs."
  (require 'agent-shell)
  (require 'agent-shell-anthropic)
  (rata-agent-history-install))

(defconst rata-history-test--root
  (file-name-directory (directory-file-name
                        (file-name-directory (or load-file-name buffer-file-name)))))

(defun rata-history-test--event (kind text &optional id)
  "Make a synthetic text event of KIND with TEXT and optional ID."
  `((method . "session/update")
    (params (sessionId . "history-test")
            (update (sessionUpdate . ,kind)
                    (messageId . ,id)
                    (content (type . "text") (text . ,text))))))

(ert-deftest rata-test-history-chunks-preserve-messages-and-turns ()
  (let* ((a (rata-history-test--event "agent_message_chunk" "abc" "one"))
         (b (rata-history-test--event "agent_message_chunk" "def" "one"))
         (c (rata-history-test--event "agent_message_chunk" "ghi" "two"))
         (job (rata-agent-history--make-job :turns (list (list a b c) (list a))))
         (rata-agent-history-chunk-characters 4)
         events)
    (while (or (rata-agent-history--job-turns job) (rata-agent-history--job-events job))
      (push (rata-agent-history--next job) events))
    (setq events (nreverse events))
    (should (equal (mapcar (lambda (e) (map-nested-elt e '(params update content text))) events)
                   '("abcd" "ef" "ghi" "abc")))
    (should (equal (mapcar (lambda (e) (map-nested-elt e '(params update messageId))) events)
                   '("one" "one" "two" "one")))
    ;; Source history is never edited or repeatedly copied into remainders.
    (should (equal (map-nested-elt a '(params update content text)) "abc"))))

(ert-deftest rata-test-history-large-single-text-event-is-bounded ()
  (let* ((text (make-string 100000 ?x))
         (job (rata-agent-history--make-job
               :turns (list (list (rata-history-test--event "agent_message_chunk" text)))))
         (rata-agent-history-chunk-characters 1024)
         parts)
    (while (or (rata-agent-history--job-turns job) (rata-agent-history--job-events job))
      (let ((part (map-nested-elt (rata-agent-history--next job) '(params update content text))))
        (should (<= (length part) 1024))
        (push part parts)))
    (should (equal (apply #'concat (nreverse parts)) text))))

(ert-deftest rata-test-history-coalescing-keeps-nontext-boundaries ()
  (let* ((a (rata-history-test--event "agent_message_chunk" "before"))
         (tool '((method . "session/update") (params (update (sessionUpdate . "tool_call")))))
         (b (rata-history-test--event "agent_message_chunk" "after"))
         (job (rata-agent-history--make-job :turns (list (list a tool b)))))
    (should (equal (map-nested-elt (rata-agent-history--next job) '(params update content text)) "before"))
    (should (eq (rata-agent-history--next job) tool))
    (should (equal (map-nested-elt (rata-agent-history--next job) '(params update content text)) "after"))))

(defun rata-history-test--wait (predicate &optional seconds)
  "Pump the event loop until PREDICATE succeeds, bounded by SECONDS."
  (let ((deadline (+ (float-time) (or seconds 20))))
    (while (and (not (funcall predicate)) (< (float-time) deadline))
      (accept-process-output nil 0.005)
      (sit-for 0.005))
    (should (funcall predicate))))

(defmacro rata-history-test--with-shell (turns chunks &rest body)
  "Start a fixture shell with TURNS and CHUNKS, then execute BODY."
  (declare (indent 2) (debug (form form body)))
  `(progn
     (require 'agent-shell)
     (require 'agent-shell-anthropic)
     (let* ((directory (make-temp-file "rata-history-" t))
            (default-directory directory)
            (process-environment (copy-sequence process-environment))
            (agent-shell-anthropic-claude-acp-command
             (list "python3" (expand-file-name "tests/fixtures/fake-history-acp"
                                               rata-history-test--root)))
            (agent-shell-session-restore-verbosity 'full)
            (agent-shell-header-style 'text)
            (agent-shell-show-welcome-message nil)
            (agent-shell-cache-directory (expand-file-name "cache" directory))
            (agent-shell-dot-subdir-function
             (lambda (subdir) (expand-file-name subdir directory)))
            (agent-shell-confirm-interrupt nil)
            (agent-shell-inhibit-system-sleep nil)
            (shell nil))
       (setenv "FAKE_HISTORY_TURNS" (number-to-string ,turns))
       (setenv "FAKE_HISTORY_CHUNKS" (number-to-string ,chunks))
       (unwind-protect
           (progn
             (setq shell (agent-shell--start
                          :config (agent-shell-anthropic-make-claude-code-config)
                          :no-focus t :new-session t :session-id "history-test"))
             ,@body)
         (when (buffer-live-p shell)
           (with-current-buffer shell
             (agent-shell--shutdown)
             (let ((kill-buffer-query-functions nil)) (kill-buffer shell))))
         (delete-directory directory t)))))

(ert-deftest rata-test-history-real-replay-yields-and-preserves-type-ahead ()
  (rata-history-test--with-shell 100 4
                                 (let ((restored 0) (historical-events 0) (ticks 0) timer)
                                   (agent-shell-subscribe-to :shell-buffer shell :event 'session-restored
                                                             :on-event (lambda (_) (cl-incf restored)))
                                   (agent-shell-subscribe-to :shell-buffer shell :event 'agent-message-chunk
                                                             :on-event (lambda (_) (cl-incf historical-events)))
                                   (rata-history-test--wait
                                    (lambda () (buffer-local-value 'rata-agent-history--job shell)))
                                   (with-current-buffer shell
                                     (goto-char (point-max))
                                     (insert "unsent text")
                                     (should-error (agent-shell-submit) :type 'user-error))
                                   (unwind-protect
                                       (progn
                                         (setq timer (run-at-time 0 0.005 (lambda () (cl-incf ticks))))
                                         (rata-history-test--wait (lambda () (= restored 1)))
                                         (should (> ticks 1)))
                                     (when timer (cancel-timer timer)))
                                   (should (= historical-events 0))
                                   (with-current-buffer shell
                                     (should-not rata-agent-history--job)
                                     (should (string-suffix-p "unsent text" (buffer-string)))
                                     (should (string-match-p "Question 0000" (buffer-string)))
                                     (should (string-match-p "Answer 0099/0003" (buffer-string)))
                                     (let* ((path agent-shell--transcript-file)
                                            (history (with-temp-buffer
                                                       (insert-file-contents path)
                                                       (buffer-string))))
                                       (should (= 400 (cl-count-if (lambda (s) (string-prefix-p "Answer " s))
                                                                   (split-string history "\n")))))
                                     ;; New live output still dispatches normal events and reaches the prompt.
                                     (agent-shell-submit))
                                   (rata-history-test--wait (lambda () (> historical-events 0)))
                                   (should (= restored 1)))))

(ert-deftest rata-test-history-single-huge-turn-yields ()
  (rata-history-test--with-shell 1 500
                                 (let ((rata-agent-history-chunk-characters 128) (seen-progress nil))
                                   (rata-history-test--wait (lambda () (buffer-local-value 'rata-agent-history--job shell)))
                                   (rata-history-test--wait
                                    (lambda ()
                                      (when-let* ((job (buffer-local-value 'rata-agent-history--job shell)))
                                        (when (> (rata-agent-history--job-rendered job) 0)
                                          (setq seen-progress t)))))
                                   (should seen-progress)
                                   (rata-history-test--wait (lambda () (not (buffer-local-value 'rata-agent-history--job shell))))
                                   (with-current-buffer shell
                                     (should (string-match-p "Answer 0000/0499" (buffer-string)))))))

(ert-deftest rata-test-history-cancel-leaves-live-prompt-and-invalidates-timer ()
  (rata-history-test--with-shell 200 4
                                 (rata-history-test--wait (lambda () (buffer-local-value 'rata-agent-history--job shell)))
                                 (with-current-buffer shell
                                   (let ((job rata-agent-history--job))
                                     (rata-agent-history-cancel)
                                     (should-not rata-agent-history--job)
                                     (should (string-match-p "Partial conversation history" (buffer-string)))
                                     (let ((before (buffer-string)))
                                       (rata-agent-history--step shell job)
                                       (should (equal before (buffer-string)))))
                                   (goto-char (point-max))
                                   (insert "continue")
                                   (agent-shell-submit))
                                 (rata-history-test--wait
                                  (lambda () (with-current-buffer shell (string-match-p "Fresh live answer" (buffer-string)))))))

(ert-deftest rata-test-history-shutdown-and-kill-discard-stale-work ()
  (rata-history-test--with-shell 200 4
                                 (rata-history-test--wait (lambda () (buffer-local-value 'rata-agent-history--job shell)))
                                 (let ((job (buffer-local-value 'rata-agent-history--job shell)))
                                   (with-current-buffer shell
                                     (agent-shell--shutdown)
                                     (should-not rata-agent-history--job)
                                     (let ((before (buffer-string)))
                                       (rata-agent-history--step shell job)
                                       (should (equal before (buffer-string)))))
                                   (kill-buffer shell)
                                   (rata-agent-history--step shell job))))

(ert-deftest rata-test-history-render-error-leaves-partial-usable-shell ()
  (rata-history-test--with-shell 20 4
                                 (rata-history-test--wait (lambda () (buffer-local-value 'rata-agent-history--job shell)))
                                 (let ((original (symbol-function 'agent-shell--on-notification))
                                       (failed nil))
                                   (cl-letf (((symbol-function 'agent-shell--on-notification)
                                              (lambda (&rest args)
                                                (if failed (apply original args)
                                                  (setq failed t)
                                                  (error "fixture rendering failed")))))
                                     (rata-history-test--wait
                                      (lambda () (not (buffer-local-value 'rata-agent-history--job shell)))))
                                   (should failed))
                                 (with-current-buffer shell
                                   (should (string-match-p "fixture rendering failed" (buffer-string)))
                                   (should-not (map-elt agent-shell--state :pending-restore))
                                   (should-not (map-elt agent-shell--state :active-requests))
                                   (goto-char (point-max))
                                   (insert "continue")
                                   (agent-shell-submit))
                                 (rata-history-test--wait
                                  (lambda () (with-current-buffer shell (string-match-p "Fresh live answer" (buffer-string)))))))

(ert-deftest rata-test-history-trailing-user-and-type-ahead-undo ()
  (let ((process-environment (copy-sequence process-environment)))
    (setenv "FAKE_HISTORY_TRAILING_USER" "1")
    (rata-history-test--with-shell 20 4
                                   (rata-history-test--wait (lambda () (buffer-local-value 'rata-agent-history--job shell)))
                                   (with-current-buffer shell
                                     (goto-char (point-max))
                                     (insert "editable text")
                                     (undo-boundary))
                                   (rata-history-test--wait (lambda () (not (buffer-local-value 'rata-agent-history--job shell))))
                                   (with-current-buffer shell
                                     (undo-boundary)
                                     (undo)
                                     (should-not (string-suffix-p "editable text" (buffer-string)))
                                     (should (string-match-p "Trailing unanswered question" (buffer-string)))
                                     (goto-char (point-max))
                                     (insert "next")
                                     (comint-kill-input)
                                     (should (string-match-p "Trailing unanswered question" (buffer-string)))
                                     (should-not (string-suffix-p "next" (buffer-string)))))))

(ert-deftest rata-test-history-version-drift-falls-back-without-breaking-load ()
  (let ((agent-shell--version "999.0")
        (agent-shell-session-restore-verbosity 'full)
        warned)
    (cl-letf (((symbol-function 'display-warning) (lambda (&rest _) (setq warned t))))
      (rata-agent-history-install))
    (should warned)
    (should (eq agent-shell-session-restore-verbosity 'first-last))))

(ert-deftest rata-test-history-output-and-chat-labels-match-upstream ()
  "Optimization must retain upstream spacing, text and chat decorations."
  (rata-history-test-install)
  (let ((process-environment (copy-sequence process-environment)) before after)
    (setenv "FAKE_HISTORY_RICH" "1")
    (unwind-protect
        (progn
          (advice-remove 'agent-shell--finalize-session-init #'rata-agent-history--finalize)
          (rata-history-test--with-shell 4 3
                                         (let ((restored nil))
                                           (agent-shell-subscribe-to :shell-buffer shell :event 'session-restored
                                                                     :on-event (lambda (_) (setq restored t)))
                                           (rata-history-test--wait
                                            (lambda () (and restored (not (buffer-local-value 'agent-shell-chat--relabel-timer shell)))))
                                           (setq before (with-current-buffer shell (rata-history-test--snapshot))))))
      (advice-add 'agent-shell--finalize-session-init :around #'rata-agent-history--finalize))
    (rata-history-test--with-shell 4 3
                                   (let ((restored nil))
                                     (agent-shell-subscribe-to :shell-buffer shell :event 'session-restored
                                                               :on-event (lambda (_) (setq restored t)))
                                     (rata-history-test--wait (lambda () restored))
                                     (setq after (with-current-buffer shell (rata-history-test--snapshot)))))
    (should (equal (car before) (car after)))
    (should (equal (cdr before) (cdr after)))))

(ert-deftest rata-test-history-large-wire-event-is-complete-and-chunked ()
  (let ((process-environment (copy-sequence process-environment)))
    (setenv "FAKE_HISTORY_LARGE" "1")
    (rata-history-test--with-shell 1 1
                                   (let ((restored nil) (rata-agent-history-chunk-characters 1024))
                                     (agent-shell-subscribe-to :shell-buffer shell :event 'session-restored
                                                               :on-event (lambda (_) (setq restored t)))
                                     (rata-history-test--wait (lambda () restored))
                                     (with-current-buffer shell
                                       (goto-char (point-min))
                                       (should (search-forward (make-string 100000 ?x) nil t)))))))

(ert-deftest rata-test-history-live-notifications-wait-for-history ()
  (rata-history-test--with-shell 100 4
                                 (rata-history-test--wait (lambda () (buffer-local-value 'rata-agent-history--job shell)))
                                 (with-current-buffer shell
                                   (agent-shell--on-notification
                                    :state agent-shell--state
                                    :acp-notification (rata-history-test--event "agent_message_chunk" "Deferred live message\n" "late"))
                                   (should-not (string-match-p "Deferred live message" (buffer-string)))
                                   (should-error (agent-shell--handle :command "new prompt" :shell-buffer shell) :type 'user-error))
                                 (rata-history-test--wait (lambda () (not (buffer-local-value 'rata-agent-history--job shell))))
                                 (with-current-buffer shell
                                   (should (string-match-p "Deferred live message" (buffer-string))))))

(defun rata-history-test--snapshot ()
  "Return rendered text and chat overlay coordinates/properties."
  (cons (buffer-substring-no-properties (point-min) (point-max))
        (sort (delq nil (mapcar
                         (lambda (overlay)
                           (when (overlay-get overlay 'agent-shell-chat--tag)
                             (list (overlay-start overlay) (overlay-end overlay)
                                   (overlay-get overlay 'agent-shell-chat--tag)
                                   (overlay-get overlay 'display)
                                   (overlay-get overlay 'before-string))))
                         (overlays-in (point-min) (point-max))))
              (lambda (a b) (string-lessp (prin1-to-string a) (prin1-to-string b))))))

(ert-deftest rata-test-history-transport-routes-burst-before-process-exit ()
  "An exited adapter's final reply must survive deferred input parsing."
  (rata-history-test-install)
  (let* ((script (concat
                  "import json,sys\n"
                  "r=json.loads(sys.stdin.readline())\n"
                  "for i in range(1000):\n"
                  " print(json.dumps({'jsonrpc':'2.0','method':'probe','params':{'n':i}}))\n"
                  "print(json.dumps({'jsonrpc':'2.0','id':r['id'],'result':{'ok':True}}))\n"))
         (client (acp-make-client :command "python3" :command-params (list "-c" script)))
         (seen nil) (success nil) (failure nil) process)
    (unwind-protect
        (progn
          (acp-subscribe-to-notifications
           :client client :on-notification (lambda (event) (push (map-nested-elt event '(params n)) seen)))
          (acp-send-request :client client :request '((:method . "probe") (:params))
                            :on-success (lambda (_) (setq success t))
                            :on-failure (lambda (&rest _) (setq failure t)))
          (setq process (map-elt client :process))
          (rata-history-test--wait (lambda () (or success failure)))
          (should success)
          (should-not failure)
          (should (equal (nreverse seen) (number-sequence 0 999)))
          (rata-history-test--wait (lambda () (not (process-get process 'rata-history-ingress)))))
      (acp-shutdown :client client))))

(ert-deftest rata-test-history-transport-handles-fragmented-lines-and-shutdown ()
  (rata-history-test-install)
  (let* ((client (acp-make-client :command "cat"))
         process ingress seen)
    (unwind-protect
        (progn
          (acp-subscribe-to-notifications :client client
                                          :on-notification (lambda (event) (push event seen)))
          (acp--start-client :client client)
          (setq process (map-elt client :process)
                ingress (process-get process 'rata-history-ingress))
          (let ((filter (process-filter process)))
            (funcall filter process "{\"jsonrpc\":\"2.0\",\"meth")
            (funcall filter process "od\":\"probe\",\"params\":{\"text\":\"åäö\"}}\n"))
          (rata-history-test--wait (lambda () seen))
          (should (= 1 (length seen)))
          (should (equal (map-nested-elt (car seen) '(params text)) "åäö"))
          ;; Queued input must not outlive shutdown, even if its timer fires.
          (funcall (process-filter process) process "{\"method\":\"probe\"}\n")
          (acp-shutdown :client client)
          (rata-agent-history-transport--drain ingress)
          (should (= 1 (length seen)))
          (should-not (buffer-live-p (rata-agent-history-transport--ingress-buffer ingress))))
      (acp-shutdown :client client))))

(provide 'agent-history-tests)
;;; agent-history-tests.el ends here
