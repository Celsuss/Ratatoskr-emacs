;;; -*- lexical-binding: t; -*-
;;; agent-api-e2e.el --- Helper orchestration through real ACP, without a model
(let ((root (or (getenv "RATA_ROOT") default-directory)))
  (add-to-list 'load-path (expand-file-name "lisp" root))
  (dolist (package '("agent-shell" "acp" "shell-maker"))
    (add-to-list 'load-path (expand-file-name (concat "elpaca/builds/" package) root))))
(defconst rata-api-e2e--root
  (file-name-as-directory (expand-file-name (or (getenv "RATA_ROOT") default-directory))))
(require 'ert)
(require 'agent-shell)
(require 'agent-shell-anthropic)
(require 'rata-agent-api)
(require 'init-agent-worktree)

(defun rata-api-e2e--wait (predicate)
  "Pump local processes until PREDICATE, at most ten seconds."
  (let ((deadline (+ (float-time) 10)))
    (while (and (not (funcall predicate)) (< (float-time) deadline))
      (accept-process-output nil 0.03))
    (should (funcall predicate))))

(ert-deftest rata-api-e2e-spawn-and-send ()
  (let* ((root (file-name-as-directory (make-temp-file "rata-api-acp-" t)))
         (log (expand-file-name "wire.jsonl" root))
         (default-directory root)
         (user-emacs-directory root)
         (shell-maker-root-path root)
         (process-environment (copy-sequence process-environment))
         (rata-agent-api--instances (make-hash-table :test #'equal))
         (rata-agent-api--children (make-hash-table :test #'equal))
         (rata-agent-center--registry (make-hash-table :test #'eq))
         (rata-agent-center--render-timer nil)
         (rata-agent-center--stall-timer nil)
         (rata-agent-center--state-changes nil)
         (rata-agent-api-spawn-confirm nil)
         (agent-shell-mcp-servers nil)
         (agent-shell-persistent-prompt-enabled t)
         (agent-shell-anthropic-default-session-mode-id "acceptEdits")
         (agent-shell-anthropic-claude-acp-command
          (list (expand-file-name "tests/fake-claude-acp" rata-api-e2e--root)))
         (agent-shell-agent-configs '(agent-shell-anthropic-make-claude-code-config))
         lead child context)
    (setenv "GIT_CONFIG_GLOBAL" "/dev/null")
    (setenv "FAKE_ACP_LOG" log)
    (setenv "FAKE_ACP_SCRIPT" nil)
    (unwind-protect
        (progn
          (rata-agent-worktree--git! root "init" "-q" "-b" "main")
          (rata-agent-worktree--git! root "-c" "user.name=Fixture" "-c" "user.email=fixture@example.invalid"
                                   "commit" "--allow-empty" "-qm" "fixture")
          (add-hook 'agent-shell-mode-hook #'rata-agent-center--on-mode-hook)
          (setq lead (agent-shell--start :config (agent-shell-anthropic-make-claude-code-config)
                                        :no-focus t :new-session t :session-strategy 'new))
          (rata-api-e2e--wait
           (lambda () (map-nested-elt (rata-agent-center--shell-state lead) '(:session :id))))
          (setq context (list :id "e2e" :buffer lead :root root :active t
                              :client (map-elt (rata-agent-center--shell-state lead) :client)
                              :session-id (map-nested-elt (rata-agent-center--shell-state lead) '(:session :id))))
          (puthash "e2e" context rata-agent-api--instances)
          (let* ((window (selected-window))
                 (result (rata-agent-api-agent-spawn context "fake helper" "initial instructions"))
                 (id (alist-get 'id (alist-get 'agent result))))
            (setq child (plist-get (gethash id rata-agent-api--children) :buffer))
            (should (eq window (selected-window)))
            (rata-api-e2e--wait
             (lambda () (with-temp-buffer
                          (when (file-exists-p log) (insert-file-contents log))
                          (string-match-p "initial instructions" (buffer-string)))))
            (rata-api-e2e--wait (lambda () (not (with-current-buffer child (shell-maker-busy)))))
            (with-current-buffer child
              (should-not (funcall (map-nested-elt agent-shell--state '(:agent-config :default-session-mode-id))))
              (goto-char (point-max))
              (insert "operator draft"))
            (rata-agent-api-agent-send context id "followup instructions")
            (rata-api-e2e--wait
             (lambda () (with-temp-buffer
                          (insert-file-contents log)
                          (string-match-p "followup instructions" (buffer-string)))))
            (with-current-buffer child (should (equal (agent-shell--prompt-input) "operator draft")))
            (let ((json-array-type 'list) (json-object-type 'alist))
              (with-temp-buffer
                (insert-file-contents log)
                (let* ((messages (mapcar #'json-read-from-string (split-string (buffer-string) "\n" t)))
                       (prompts (seq-filter (lambda (row) (equal (alist-get 'method row) "session/prompt")) messages)))
                  (should (= (length prompts) 2))
                  ;; The lead selects acceptEdits, the helper never does.
                  (should (= (length (seq-filter
                                      (lambda (row) (equal (alist-get 'method row) "session/set_mode"))
                                      messages)) 1))
                  (let ((news (seq-filter (lambda (row) (equal (alist-get 'method row) "session/new")) messages)))
                    (should (= (length news) 2))
                    (should-not (alist-get '_meta (alist-get 'params (cadr news)))))
                  (dolist (row prompts)
                    (should-not (string-match-p "operator draft" (json-encode row)))))))))
      (remove-hook 'agent-shell-mode-hook #'rata-agent-center--on-mode-hook)
      (dolist (buffer (list child lead))
        (when (buffer-live-p buffer)
          (with-current-buffer buffer (set-buffer-modified-p nil))
          (let ((kill-buffer-query-functions nil)) (kill-buffer buffer)))))))

(ert-run-tests-batch-and-exit "rata-api-e2e-")
