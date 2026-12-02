;;; -*- lexical-binding: t; -*-
;;; agent-api-mcp-tests.el --- Installed MCP dispatcher against fixture buffers
;; Explicit integration test: no server socket, private buffers or model calls.
(require 'mcp-server-lib)
(load (expand-file-name "agent-api-tests.el" (file-name-directory load-file-name)) nil t)

(defun rata-test-api-mcp--call (id name arguments)
  "Dispatch a real MCP tool call for server ID, NAME and ARGUMENTS."
  (json-read-from-string
   (mcp-server-lib-process-jsonrpc
    (json-encode `((jsonrpc . "2.0") (id . 1) (method . "tools/call")
                   (params . ((name . ,name) (arguments . ,arguments))))) id)))

(ert-deftest rata-test-agent-api-mcp-dispatch ()
  (rata-test-api--with-context
    (let ((id (plist-get context :id)) (mcp-server-lib--running t) handlers)
      (unwind-protect
          (progn
            (mcp-server-lib-register-server
             :id id :name "Fixture" :version "1"
             :tools (rata-agent-api--bound-tool-specs context))
            (setq handlers (copy-sequence (plist-get context :handlers)))
            (setf (plist-get context :registered) t)
            (let* ((response (rata-test-api-mcp--call id "buffers_project" (make-hash-table)))
                   (result (alist-get 'result response)))
              (should-not (alist-get 'error response))
              (should (eq (alist-get 'isError result) :json-false))
              (let ((text (alist-get 'text (aref (alist-get 'content result) 0))))
                (should (equal (alist-get 'name (aref (alist-get 'buffers (json-read-from-string text)) 0))
                               (buffer-name source)))))
            (let* ((response (rata-test-api-mcp--call id "buffer_tail"
                             `((name . ,(buffer-name source)) (lines . 2))))
                   (result (alist-get 'result response)))
              (should (eq (alist-get 'isError result) :json-false))
              (should (equal (alist-get 'text (json-read-from-string
                              (alist-get 'text (aref (alist-get 'content result) 0)))) "two\nthree\n")))
            (let ((result (alist-get 'result (rata-test-api-mcp--call id "buffer_tail"
                                               `((name . ,(buffer-name foreign)))))))
              (should (eq (alist-get 'isError result) t))))
        (rata-agent-api--retire context))
      (should (= (length handlers) 10))
      (should (cl-every (lambda (handler) (not (fboundp handler))) handlers)))))

(ert-run-tests-batch-and-exit "rata-test-agent-api-mcp-")
