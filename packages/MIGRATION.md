# Emacs MCP migration

The only owned MCP server in this repository is now `rata-emacs-mcp`. Its
`rata-mcp-core` sibling supplies the protocol. Time and Org-roam MCPs, including
existing standalone harness configuration, belong in c-stack or the client.
Their packages, built-in registration, Org-roam export/toggle and launcher
activation commands have been removed here. Ordinary Org-roam is unchanged.

## Apply the updated configuration

Restart Emacs normally, or reload `lisp/init-mcp.el` and `lisp/rata-agent-api.el`
with `M-x load-file`, then reconnect/open an interactive agent-shell session.
Existing ACP sessions retain the server list received during initialization.
A full restart also removes old keybindings and definitions from memory.

The `emacs` server is generated per interactive session. It uses an absolute
owned Python script path, explicit emacsclient, this Emacs's local socket and
an opaque scope. Never copy this dynamic entry to persistent client config.
Terminal/vterm agents and standalone applications do not receive it. Loop/team
shells retain their local exclusions. No daemon or extra Emacs instance starts.
Existing local servers are reused; an existing TCP server is preserved while
a separate unique local listener is created. Configuration loading is inert.

`SPC a m s` shows the declared registry and whether Emacs tools are enabled.
`rata-agent-api-enabled` defaults to t; set it to nil to omit the entry from
new sessions. Missing prerequisites warn once and leave agent-shell usable.

## Retire obsolete settings

Private `local.el`, `custom.el`, installed packages and external client files
are never edited by this migration. Remove old `rata-mcp-org-roam-*` overrides
and old time/Org-roam entries from `rata-mcp-servers` manually. Additional
explicit registry entries are preserved; the new default list is empty.
Manage standalone time/Org-roam launchers in c-stack.

Remove any operator-installed mcp-server-lib declaration/start hook from your
private settings if desired. The new provider neither requires nor starts
that library. Removing its installed files or stopping a separate existing
service remains an operator action. No external runtime fallback exists.

## Verification

Run `just lint`, `just compile`, `just test`, `just test-agent-api`,
`just test-claude-loop-acp` and `just test-agent-team` using existing installed
dependencies. Run configuration gates serially: compilation artifacts can affect
concurrent startup. Package tests use temporary sockets and synthetic sessions;
helper integration uses a fake ACP adapter and no paid model.

In your running Emacs, open a fresh interactive agent-shell in a project and
check the `emacs` tools: project buffers/tails, cached diagnostics and xrefs.
Other-project buffers and another lead's helpers must be refused. Spend tools
still require the existing confirmation and ownership checks. No live paid
helper calls or private-note checks are part of automated validation.
