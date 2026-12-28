;;; -*- lexical-binding: t; -*-
;;; tests.el --- Standalone owned endpoint tests
(require 'ert)
(require 'rata-emacs-mcp)

(ert-deftest rata-emacs-mcp-closure-revocation-and-input ()
  (let ((rata-emacs-mcp--servers (make-hash-table :test #'equal)) (owner "captured"))
    (rata-emacs-mcp-register-server
     :id "fixture" :tools (list (list (lambda (text) (concat owner text)) :id "echo" :description "Fixture")))
    (let* ((request (json-parse-string "{\"method\":\"tools/call\",\"name\":\"echo\",\"arguments\":{\"text\":\"räv\"}}"))
           (result (rata-emacs-mcp-dispatch "fixture" request)))
      (should (equal (alist-get 'text (aref (alist-get 'content result) 0)) "capturedräv"))
      (should (eq (alist-get 'isError (rata-emacs-mcp-dispatch "foreign" request)) t))
      (rata-emacs-mcp-unregister-server "fixture")
      (should (eq (alist-get 'isError (rata-emacs-mcp-dispatch "fixture" request)) t)))
    (dolist (payload (list "%%%" (make-string 87385 ?x) (base64-encode-string "#.(error \"evaluated\")" t)))
      (let* ((reply (rata-emacs-mcp-request "fixture" payload))
             (data (json-read-from-string (decode-coding-string (base64-decode-string reply) 'utf-8))))
        (should (eq (alist-get 'isError data) t))))))

(ert-deftest rata-emacs-mcp-schema-types ()
  (let ((spec (list (lambda (id &optional states worktree) (list id states worktree)) :id "fixture"
                    :param-schemas '(("states" (type . "array") (items (type . "string")))
                                     ("worktree" (type . "boolean"))))))
    (should (equal (rata-emacs-mcp--arguments spec (json-parse-string "{\"id\":\"one\",\"states\":[\"done\"],\"worktree\":false}" :false-object :json-false))
                   '("one" ("done") nil)))
    (dolist (json '("{}" "{\"id\":2}" "{\"id\":\"one\",\"scope\":\"foreign\"}"))
      (should-error (rata-emacs-mcp--arguments spec (json-parse-string json))))))

(ert-deftest rata-emacs-mcp-wire-unicode-booleans-and-byte-limit ()
  "Native reply encoding preserves the existing framed JSON contract."
  (let ((rata-emacs-mcp--servers (make-hash-table :test #'equal)))
    (rata-emacs-mcp-register-server
     :id "wire" :tools (list (list (lambda (text) text) :id "echo" :description "Unicode rävar"
                                   :read-only nil)))
    (cl-labels ((request (json)
                 (json-parse-string
                  (decode-coding-string
                   (base64-decode-string
                    (rata-emacs-mcp-request "wire" (base64-encode-string (encode-coding-string json 'utf-8) t)))
                   'utf-8) :object-type 'alist :false-object :json-false :null-object :json-null)))
      (let* ((text "räv\n\"🚀\"")
             (reply (request (json-encode `((method . "tools/call") (name . "echo") (arguments . ((text . ,text))))))))
        (should (eq (alist-get 'isError reply) :json-false))
        (should (equal text (alist-get 'text (aref (alist-get 'content reply) 0)))))
      (let* ((reply (request "{\"method\":\"tools/list\"}"))
             (tool (aref (alist-get 'tools reply) 0)))
        (should (eq (alist-get 'readOnlyHint (alist-get 'annotations tool)) :json-false))
        (should (eq (alist-get 'additionalProperties (alist-get 'inputSchema tool)) :json-false)))
      ;; Keep the request below its own input cap; the tool creates a Unicode
      ;; reply over the BYTE limit, which must become a bounded error reply.
      (rata-emacs-mcp-register-server
       :id "wire" :tools (list (list (lambda () (make-string 400000 ?狐)) :id "large")))
      (let ((reply (request "{\"method\":\"tools/call\",\"name\":\"large\",\"arguments\":{}}")))
        (should (eq (alist-get 'isError reply) t))
        (should (equal "Reply exceeds limit" (alist-get 'text (aref (alist-get 'content reply) 0))))))))

(ert-run-tests-batch-and-exit)
