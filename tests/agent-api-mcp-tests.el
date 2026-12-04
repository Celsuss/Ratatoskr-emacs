;;; -*- lexical-binding: t; -*-
;;; agent-api-mcp-tests.el --- Owned MCP dispatcher against fixture buffers
;; Explicit integration test: no private buffers or model calls.
(require 'rata-emacs-mcp)
(load (expand-file-name "agent-api-tests.el" (file-name-directory load-file-name)) nil t)

(defun rata-test-api-mcp--call (id name arguments)
  "Exercise the encoded endpoint for ID, NAME and JSON ARGUMENTS."
  (json-parse-string
   (decode-coding-string
    (base64-decode-string
     (rata-emacs-mcp-request
      id (base64-encode-string
          (encode-coding-string
           (json-encode `((method . "tools/call") (name . ,name) (arguments . ,arguments))) 'utf-8) t)))
    'utf-8) :object-type 'alist :false-object :json-false))

(ert-deftest rata-test-agent-api-mcp-dispatch ()
  (rata-test-api--with-context
    (let ((id (plist-get context :id))
          (rata-emacs-mcp--servers (make-hash-table :test #'equal)))
      (unwind-protect
          (progn
            (rata-emacs-mcp-register-server :id id :tools (rata-agent-api--tool-specs context))
            (setf (plist-get context :registered) t)
            (let* ((result (rata-test-api-mcp--call id "buffers_project" (make-hash-table)))
                   (text (alist-get 'text (aref (alist-get 'content result) 0))))
              (should (eq (alist-get 'isError result) :json-false))
              (should (equal (alist-get 'name (aref (alist-get 'buffers (json-read-from-string text)) 0))
                             (buffer-name source))))
            (let ((result (rata-test-api-mcp--call id "buffer_tail"
                           `((name . ,(buffer-name source)) (lines . 2)))))
              (should (eq (alist-get 'isError result) :json-false))
              (should (equal (alist-get 'text (json-read-from-string
                              (alist-get 'text (aref (alist-get 'content result) 0)))) "two\nthree\n")))
            (dolist (arguments (list `((name . ,(buffer-name foreign)))
                                    `((name . ,(buffer-name source)) (lines . 201))
                                    `((name . ,(buffer-name source)) (owner . "foreign"))))
              (should (eq (alist-get 'isError (rata-test-api-mcp--call id "buffer_tail" arguments)) t))))
        (rata-agent-api--retire context))
      (should-not (gethash id rata-emacs-mcp--servers))
      (should (eq (alist-get 'isError (rata-test-api-mcp--call id "buffers_project" (make-hash-table))) t)))))

(ert-run-tests-batch-and-exit "rata-test-agent-api-mcp-")
