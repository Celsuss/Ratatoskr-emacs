;;; -*- lexical-binding: t; -*-
;;; agent-history-benchmark.el --- Reproducible synthetic restore benchmark

(let ((root (or (getenv "RATA_ROOT") default-directory)))
  (add-to-list 'load-path (expand-file-name "lisp" root))
  (dolist (package '("agent-shell" "acp" "shell-maker"))
    (add-to-list 'load-path (expand-file-name (concat "elpaca/builds/" package) root)))
  (load (expand-file-name "tests/agent-history-tests.el" root) nil t))

(require 'agent-shell)
(require 'agent-shell-anthropic)
(unless (getenv "RATA_HISTORY_BASELINE") (rata-agent-history-install))

(when (getenv "RATA_HISTORY_PROFILE")
  (require 'profiler)
  (profiler-start 'cpu)
  (run-at-time 5 nil
               (lambda ()
                 (profiler-stop)
                 (let ((totals (make-hash-table :test #'eq)) rows)
                   (maphash
                    (lambda (stack count)
                      (dolist (symbol (delete-dups (seq-filter #'symbolp (append stack nil))))
                        (puthash symbol (+ count (gethash symbol totals 0)) totals)))
                    (profiler-profile-log (profiler-cpu-profile)))
                   (maphash (lambda (key value) (push (cons key value) rows)) totals)
                   (with-temp-file "/tmp/rata-history-cpu-profile.el"
                     (prin1 (seq-take (sort rows (lambda (a b) (> (cdr a) (cdr b)))) 30)
                            (current-buffer)))))))

(let* ((turns (string-to-number (or (getenv "RATA_HISTORY_TURNS") "1000")))
       (chunks (string-to-number (or (getenv "RATA_HISTORY_CHUNKS") "4")))
       (start (float-time))
       (last start) (gap 0.0) (ticks 0) (restored nil) (bytes 0)
       (timer (run-at-time 0 0.005
                           (lambda ()
                             (let ((now (float-time)))
                               (setq gap (max gap (- now last)) last now)
                               (cl-incf ticks))))))
  (unwind-protect
      (rata-history-test--with-shell turns chunks
                                     (agent-shell-subscribe-to :shell-buffer shell :event 'session-restored
                                                               :on-event (lambda (_) (setq restored t)))
                                     (rata-history-test--wait
                                      (lambda () (and restored (not (buffer-local-value 'agent-shell-chat--relabel-timer shell)))) 120)
                                     (setq gap (max gap (- (float-time) last))
                                           bytes (with-current-buffer shell (buffer-size)))
                                     (princ (format "mode=%s turns=%d chunks=%d wall=%.3fs heartbeat-max=%.3fs ticks=%d chars=%d gc=%d\n"
                                                    (if (getenv "RATA_HISTORY_BASELINE") "upstream" "cooperative")
                                                    turns chunks (- (float-time) start) gap ticks bytes gcs-done)))
    (cancel-timer timer)))
