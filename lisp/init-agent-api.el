;;; -*- lexical-binding: t; -*-
;;; init-agent-api.el --- Lazy, session-scoped Emacs MCP entry

(defcustom rata-agent-api-enabled t
  "Offer scoped Emacs tools to interactive agent shells when transport is ready.
No package, Emacs server or MCP subprocess is installed or started at init."
  :type 'boolean :group 'rata)

(defcustom rata-agent-api-max-children 3
  "Maximum concurrent helpers per lead, including pending starts."
  :type 'natnum :group 'rata)

(defcustom rata-agent-api-spawn-confirm t
  "Ask the operator before starting a helper that can spend money."
  :type 'boolean :group 'rata)

(autoload 'rata-agent-api--mcp-provider "rata-agent-api")
(with-eval-after-load 'init-mcp
  (add-hook 'rata-mcp-server-functions #'rata-agent-api--mcp-provider))

(provide 'init-agent-api)
