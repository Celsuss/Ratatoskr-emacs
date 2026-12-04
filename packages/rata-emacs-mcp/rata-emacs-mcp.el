;;; -*- lexical-binding: t; -*-
;;; rata-emacs-mcp.el --- Explicit scoped closure endpoint
;; Version: 1.0.0
;; Package-Requires: ((emacs "28.1"))
;; SPDX-License-Identifier: MIT
;;; Commentary:
;; Standalone endpoint for stdio.py.  Registration is explicit and does not
;; start a server.  Only registered closures are callable, through JSON data.
;;; Code:
(require 'cl-lib)
(require 'json)
(require 'subr-x)
(require 'seq)
(require 'help-fns)

(defvar rata-emacs-mcp--servers (make-hash-table :test #'equal)
  "Opaque scope IDs mapped to explicit tool registrations.")

(defun rata-emacs-mcp--signature (function)
  "Ordered argument names and required names of FUNCTION."
  (let (names required optional)
    (dolist (argument (help-function-arglist function t))
      (if (eq argument '&optional) (setq optional t)
        (unless (and (symbolp argument) (not (string-prefix-p "&" (symbol-name argument))))
          (error "Only positional and optional tool arguments are supported"))
        (push (symbol-name argument) names)
        (unless optional (push (symbol-name argument) required))))
    (list (nreverse names) (nreverse required))))

(defun rata-emacs-mcp--schema (spec)
  "Build an explicit JSON schema from registered SPEC's signature and metadata."
  (pcase-let* ((`(,names ,required) (rata-emacs-mcp--signature (car spec)))
               (overrides (plist-get (cdr spec) :param-schemas))
               (properties (make-hash-table :test #'equal)))
    (dolist (name names)
      (puthash name (or (cdr (assoc name overrides)) '((type . "string"))) properties))
    `((type . "object") (properties . ,properties) (required . ,(vconcat required))
      (additionalProperties . :json-false))))

(cl-defun rata-emacs-mcp-register-server (&key id name version instructions tools)
  "Register explicit TOOLS closures under opaque ID.
NAME, VERSION and INSTRUCTIONS document the caller; no global tools are added.
Each tool is (FUNCTION :id NAME :description TEXT :param-schemas OVERRIDES).
Retirement must call `rata-emacs-mcp-unregister-server'."
  (ignore name version instructions)
  (unless (and (stringp id) (string-match-p "\\`[A-Za-z0-9-]\\{1,128\\}\\'" id))
    (error "Invalid MCP scope"))
  (let ((seen (make-hash-table :test #'equal)))
    (dolist (spec tools)
      (let ((tool-id (plist-get (cdr spec) :id)))
        (unless (and (functionp (car spec)) (stringp tool-id) (not (gethash tool-id seen)))
          (error "Invalid or duplicate tool registration"))
        (puthash tool-id t seen)
        (rata-emacs-mcp--schema spec))))
  (puthash id tools rata-emacs-mcp--servers))

(defun rata-emacs-mcp-unregister-server (id)
  "Revoke scope ID without affecting other registrations or Emacs's server."
  (remhash id rata-emacs-mcp--servers))

(defun rata-emacs-mcp--result (text &optional error)
  "MCP text result with TEXT and optional ERROR."
  `((content . [((type . "text") (text . ,text))]) (isError . ,(if error t :json-false))))

(defun rata-emacs-mcp--arguments (spec arguments)
  "Validate JSON ARGUMENTS and return positional values for SPEC."
  (unless (hash-table-p arguments) (user-error "arguments must be an object"))
  (pcase-let* ((`(,names ,required) (rata-emacs-mcp--signature (car spec)))
               (properties (alist-get 'properties (rata-emacs-mcp--schema spec))))
    (dolist (name required)
      (when (eq (gethash name arguments :absent) :absent) (user-error "Missing argument: %s" name)))
    (maphash
     (lambda (name value)
       (unless (member name names) (user-error "Unknown argument"))
       (let* ((schema (gethash name properties)) (type (alist-get 'type schema)))
         (unless (pcase type
                   ("string" (and (stringp value) (<= (length value) (or (alist-get 'maxLength schema) 20000))))
                   ("integer" (integerp value))
                   ("number" (numberp value))
                   ("boolean" (memq value '(t :json-false)))
                   ("array" (and (vectorp value) (<= (length value) 100)
                                 (seq-every-p (lambda (v) (and (stringp v) (<= (length v) 200))) value))))
           (user-error "Invalid argument type: %s" name))
         (when (and (numberp value)
                    (or (and (alist-get 'minimum schema) (< value (alist-get 'minimum schema)))
                        (and (alist-get 'maximum schema) (> value (alist-get 'maximum schema)))))
           (user-error "Argument out of range: %s" name))))
     arguments)
    (mapcar (lambda (name)
              (let ((value (gethash name arguments)))
                (cond ((eq value :json-false) nil)
                      ((vectorp value) (append value nil))
                      (t value)))) names)))

(defun rata-emacs-mcp-dispatch (id request)
  "Dispatch JSON object REQUEST only within registered ID.
This endpoint supports tools/list and tools/call, never eval or registration."
  (condition-case err
      (let* ((tools (gethash id rata-emacs-mcp--servers))
             (method (and (hash-table-p request) (gethash "method" request))))
        (unless tools (user-error "Emacs MCP scope has ended"))
        (cond
         ((equal method "tools/list")
          `((tools . ,(vconcat
                       (mapcar (lambda (spec)
                                 `((name . ,(plist-get (cdr spec) :id))
                                   (description . ,(plist-get (cdr spec) :description))
                                   (annotations . ((readOnlyHint . ,(if (plist-get (cdr spec) :read-only) t :json-false))))
                                   (inputSchema . ,(rata-emacs-mcp--schema spec)))) tools)))))
         ((equal method "tools/call")
          (let ((spec (seq-find (lambda (spec) (equal (plist-get (cdr spec) :id)
                                                     (gethash "name" request))) tools)))
            (unless spec (user-error "Unknown tool"))
            (rata-emacs-mcp--result
             (apply (car spec) (rata-emacs-mcp--arguments spec (gethash "arguments" request))))))
         (t (user-error "Unsupported endpoint method"))))
    ((error quit) (rata-emacs-mcp--result (error-message-string err) t))))

(defun rata-emacs-mcp-request (id payload)
  "Decode bounded base64 JSON PAYLOAD, dispatch registered ID, encode reply.
No Lisp reader or evaluation of payload is used.  No library is loaded here."
  (let ((reply
         (condition-case nil
             (progn
               (unless (and (stringp payload) (<= (length payload) 87384))
                 (error "Input limit"))
               (let ((raw (base64-decode-string payload)))
                 (unless (<= (length raw) 65536) (error "Input limit"))
                 (rata-emacs-mcp-dispatch
                  id (json-parse-string (decode-coding-string raw 'utf-8)
                                        :object-type 'hash-table :array-type 'array
                                        :false-object :json-false :null-object :json-null))))
           (error (rata-emacs-mcp--result "Invalid endpoint input" t)))))
    (let ((encoded (encode-coding-string (json-serialize reply :null-object nil :false-object :json-false) 'utf-8)))
      (when (> (length encoded) 1048576)
        (setq encoded (json-serialize (rata-emacs-mcp--result "Reply exceeds limit" t)
                                      :null-object nil :false-object :json-false)))
      (base64-encode-string encoded t))))

(provide 'rata-emacs-mcp)
;;; rata-emacs-mcp.el ends here
