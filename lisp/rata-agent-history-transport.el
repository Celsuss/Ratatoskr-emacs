;;; -*- lexical-binding: t; -*-
;;; rata-agent-history-transport.el --- Bounded ACP ingress

;; The start-client implementation below is adapted from xenodium/acp.el
;; 0.17.1, commit 5b3abb2956d16f39ed76bc53fe31d3c2ee7fecfd.
;; Copyright (C) 2024 Alvaro Ramirez.  GPL-3.0-or-later.
;; https://github.com/xenodium/acp.el
;;
;; This program is free software: you can redistribute it and/or modify
;; it under the terms of the GNU General Public License as published by
;; the Free Software Foundation, either version 3 of the License, or
;; (at your option) any later version.
;; This program is distributed in the hope that it will be useful,
;; but WITHOUT ANY WARRANTY; without even the implied warranty of
;; MERCHANTABILITY or FITNESS FOR A PARTICULAR PURPOSE.  See the
;; GNU General Public License for more details.
;; You should have received a copy of the GNU General Public License
;; along with this program.  If not, see <https://www.gnu.org/licenses/>.
;;
;; Only two changes to the pinned start-client: an O(1) FIFO tail instead of
;; copying the pending queue on every event, and pacing the process filter.
;; Keep routing, error containment, stderr, TRAMP and protocol handling upstream's.

(require 'cl-lib)
(require 'map)

(defvar acp-drain-time-budget)
(defvar acp-package-version)
(declare-function acp--client-started-p "acp")
(declare-function acp--log "acp")
(declare-function acp--parse-stderr-api-error "acp")
(declare-function acp--make-internal-error "acp")
(declare-function acp--route-incoming-message "acp")
(declare-function acp--parse-json "acp")
(declare-function acp--make-message "acp")
(declare-function acp--fail-pending-requests "acp")

(cl-defun rata-agent-history-transport--start-client (&key client)
  "Start CLIENT."
  (unless client
    (error ":client is required"))
  (unless (map-elt client :command)
    (error ":command is required"))
  (unless (executable-find (map-elt client :command)
                           (file-remote-p default-directory))
    (error "\"%s\" command line utility not found.  Please install it" (map-elt client :command)))
  (when (acp--client-started-p client)
    (error "Client already started"))
  (let* ((coding-system-for-read 'utf-8-unix)
         (coding-system-for-write 'utf-8-unix)
         (pending-input "")
         (message-queue nil)
         (message-queue-tail nil)
         (message-queue-busy nil)
         (drain-queue nil)
         (process-environment (append (map-elt client :environment-variables)
                                      process-environment))
         (stderr-buffer (get-buffer-create (format "acp-client-stderr(%s)-%s"
                                                   (map-elt client :command)
                                                   (map-elt client :instance-count)))))
    (with-current-buffer stderr-buffer
      (add-hook 'after-change-functions
                (lambda (beg end _len)
                  (let ((raw-output (buffer-substring-no-properties beg end)))
                    (acp--log client "STDERR" "%s" (string-trim raw-output))
                    (when-let* ((std-error (cond
                                            ((acp--parse-stderr-api-error raw-output)
                                             (acp--parse-stderr-api-error raw-output))
                                            ((not (string-empty-p raw-output))
                                             ;; Preserve whitespace-only chunks: consumers
                                             ;; append messages to reconstruct stderr.
                                             (acp--make-internal-error raw-output)))))
                      (acp--log client "API-ERROR" "%s" (string-trim raw-output))
                      (dolist (handler (map-elt client :error-handlers))
                        (funcall handler std-error)))))
                nil t))
    ;; Drains the queue in order, resetting the busy flag via
    ;; `unwind-protect' and rescheduling itself when messages are left
    ;; behind.  A non-local exit would otherwise unwind out of the timer
    ;; with the queue still flagged busy, so no later message is ever
    ;; routed and the client silently stops responding.
    ;;
    ;; Timers run with `inhibit-quit' bound to t, so a bare C-g cannot
    ;; interrupt a drain.  Exits still arrive from a handler reading
    ;; input (aborting a minibuffer prompt signals `quit'), from
    ;; quitting the debugger when `debug-on-error' is set, and from any
    ;; error signalled outside the contained handler calls below.
    ;;
    ;; Each drain stops once `acp-drain-time-budget' is spent, leaving
    ;; the rest to the reschedule below.
    (setq drain-queue
          (lambda ()
            (let ((deadline (when acp-drain-time-budget
                              (+ (float-time) acp-drain-time-budget)))
                  ;; Checked after routing, so every drain routes at
                  ;; least one message and a tiny budget can't spin.
                  (within-budget t))
              (unwind-protect
                  (while (and message-queue within-budget)
                    ;; Bind print variables so the debugger
                    ;; can safely print the client alist
                    ;; without infinite recursion (#360).
                    (let ((message (car message-queue))
                          ;; Handle circular refs in client alist.
                          (print-circle t)
                          ;; Cap nesting depth.
                          (print-level 25)
                          ;; Cap list elements printed.
                          (print-length 200))
                      (setq message-queue (cdr message-queue))
                      (unless message-queue (setq message-queue-tail nil))
                      (acp--route-incoming-message
                       :message message
                       :client client
                       :on-notification
                       (lambda (notification)
                         (dolist (handler (map-elt client :notification-handlers))
                           (condition-case-unless-debug err
                               (funcall handler notification)
                             (error
                              (acp--log client "NOTIFICATION HANDLER ERROR"
                                        "Failed with error: %S" err)))))
                       :on-request
                       (lambda (request)
                         (dolist (handler (map-elt client :request-handlers))
                           (condition-case-unless-debug err
                               (funcall handler request)
                             (error
                              (acp--log client "REQUEST HANDLER ERROR"
                                        "Failed with error: %S" err))))))
                      (setq within-budget (or (null deadline)
                                              (< (float-time) deadline)))))
                ;; Keep the busy flag raised while a drain is still
                ;; pending, so the filter doesn't schedule a second one.
                (if message-queue
                    (run-at-time 0 nil drain-queue)
                  (setq message-queue-busy nil))))))
    (let ((process (make-process
                    :name (format "acp-client(%s)-%s"
                                  (map-elt client :command)
                                  (map-elt client :instance-count))
                    :command (cons (map-elt client :command)
                                   (map-elt client :command-params))
                    :stderr stderr-buffer
                    :connection-type 'pipe
                    :noquery t
                    ;; Start the process with TRAMP if `default-directory' is remote
                    :file-handler (file-remote-p default-directory)
                    :filter (lambda (_proc input)
                              (acp--log client "INCOMING TEXT" "%s" input)
                              (setq pending-input (concat pending-input input))
                              (let ((start 0) pos)
                                (while (setq pos (string-search "\n" pending-input start))
                                  (let ((json (substring pending-input start pos)))
                                    (acp--log client "INCOMING LINE" "%s" json)
                                    (when-let* ((object (condition-case nil
                                                            (acp--parse-json json)
                                                          (error
                                                           (acp--log client "JSON PARSE ERROR" "Invalid JSON: %s" json)
                                                           nil))))
                                      (let ((cell (list (acp--make-message :json json :object object))))
                                        (if message-queue-tail
                                            (setcdr message-queue-tail cell)
                                          (setq message-queue cell))
                                        (setq message-queue-tail cell))
                                      (unless message-queue-busy
                                        (setq message-queue-busy t)
                                        (run-at-time 0 nil drain-queue))))
                                  (setq start (1+ pos)))
                                (setq pending-input (substring pending-input start))))
                    :sentinel (lambda (process event)
                                (when (buffer-live-p stderr-buffer)
                                  (kill-buffer stderr-buffer))
                                (when (memq (process-status process) '(exit signal))
                                  (acp--fail-pending-requests :client client :event event))))))
      (map-put! client :process process)
      (rata-agent-history-transport--pace process (lambda () (not message-queue-busy))))))


;; Pacing helpers follow.

(cl-defstruct (rata-agent-history-transport--ingress
               (:constructor rata-agent-history-transport--make-ingress))
  process buffer filter sentinel ready-p timer ending)

(defun rata-agent-history-transport--dispose (ingress)
  "Release INGRESS and invalidate its pending timers."
  (when-let* ((timer (rata-agent-history-transport--ingress-timer ingress)))
    (cancel-timer timer))
  (when (buffer-live-p (rata-agent-history-transport--ingress-buffer ingress))
    (kill-buffer (rata-agent-history-transport--ingress-buffer ingress)))
  (let ((process (rata-agent-history-transport--ingress-process ingress)))
    (when (eq ingress (process-get process 'rata-history-ingress))
      (process-put process 'rata-history-ingress nil)
      (set-process-filter process (rata-agent-history-transport--ingress-filter ingress))
      (set-process-sentinel process (rata-agent-history-transport--ingress-sentinel ingress)))))

(defun rata-agent-history-transport--schedule (ingress)
  "Schedule one bounded parse pass for INGRESS."
  (unless (rata-agent-history-transport--ingress-timer ingress)
    (setf (rata-agent-history-transport--ingress-timer ingress)
          (run-at-time 0.001 nil #'rata-agent-history-transport--drain ingress))))

(defun rata-agent-history-transport--drain (ingress)
  "Pass a bounded number of complete lines from INGRESS to ACP.
ACP still owns JSON parsing and routing.  A single JSON value remains an
indivisible parse; a burst of many values returns to Emacs between batches."
  (let ((process (rata-agent-history-transport--ingress-process ingress))
        (buffer (rata-agent-history-transport--ingress-buffer ingress)))
    (when (and (eq ingress (process-get process 'rata-history-ingress))
               (buffer-live-p buffer))
      (setf (rata-agent-history-transport--ingress-timer ingress) nil)
      (let ((deadline (+ (float-time) 0.01)) (count 0) line)
        (while (and (< count 16) (< (float-time) deadline)
                    (setq line
                          (with-current-buffer buffer
                            (goto-char (point-min))
                            (when (search-forward "\n" nil t)
                              (prog1 (buffer-substring-no-properties (point-min) (point))
                                (delete-region (point-min) (point)))))))
          (funcall (rata-agent-history-transport--ingress-filter ingress) process line)
          (cl-incf count)))
      (let ((complete (with-current-buffer buffer
                        (save-excursion
                          (goto-char (point-min))
                          (search-forward "\n" nil t))))
            (ending (rata-agent-history-transport--ingress-ending ingress)))
        (cond
         ((or complete
              (and ending (not (funcall (rata-agent-history-transport--ingress-ready-p ingress)))))
          (rata-agent-history-transport--schedule ingress))
         (ending
          ;; Upstream drops unterminated JSON too.  More importantly, a process
          ;; exit must not fail pending requests before queued replies are routed.
          (rata-agent-history-transport--dispose ingress)
          (funcall (rata-agent-history-transport--ingress-sentinel ingress) process ending)))))))

(defun rata-agent-history-transport--pace (process ready-p)
  "Pace PROCESS input; READY-P says ACP has routed its pending replies."
  (let ((ingress (rata-agent-history-transport--make-ingress
                  :process process
                  :buffer (generate-new-buffer " *rata-acp-ingress*")
                  :filter (process-filter process)
                  :sentinel (process-sentinel process)
                  :ready-p ready-p)))
    (process-put process 'rata-history-ingress ingress)
    (set-process-filter
     process (lambda (_process input)
               (when (buffer-live-p (rata-agent-history-transport--ingress-buffer ingress))
                 (with-current-buffer (rata-agent-history-transport--ingress-buffer ingress)
                   (goto-char (point-max))
                   (insert input))
                 (rata-agent-history-transport--schedule ingress))))
    (set-process-sentinel
     process (lambda (proc event)
               (if (memq (process-status proc) '(exit signal closed failed))
                   (progn
                     (setf (rata-agent-history-transport--ingress-ending ingress) event)
                     (rata-agent-history-transport--schedule ingress))
                 (funcall (rata-agent-history-transport--ingress-sentinel ingress) proc event))))))

(defun rata-agent-history-transport--shutdown (&rest args)
  "Discard buffered input before shutting down the client in ARGS."
  (when-let* ((process (map-elt (plist-get args :client) :process))
              (ingress (process-get process 'rata-history-ingress)))
    (rata-agent-history-transport--dispose ingress)))

(defun rata-agent-history-transport-install ()
  "Install the transport shim only for the ACP implementation tested here."
  (if (equal acp-package-version "0.17.1")
      (progn
        (advice-add 'acp--start-client :override #'rata-agent-history-transport--start-client)
        (advice-add 'acp-shutdown :before #'rata-agent-history-transport--shutdown))
    (display-warning 'rata-agent-history
                     "ACP changed; bounded ingress integration was not installed")))

(provide 'rata-agent-history-transport)
;;; rata-agent-history-transport.el ends here
