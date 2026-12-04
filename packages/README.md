# Owned MCP packages

This repository maintains the Emacs MCP used by interactive agent-shell
sessions. Time and Org-roam MCPs are managed externally in c-stack or client
configuration. Existing Org-roam/Khoj features in Emacs are independent of MCP.

- `rata-emacs-mcp/`: standalone Emacs closure endpoint and Python stdio bridge.
- `rata-mcp-core/`: Python JSON-RPC/MCP framing, handshake and argument validation
  used by that bridge. Keep both sibling directories together.

Requires Python 3.10+ (standard library only), Emacs 28.1+ and matching
emacsclient. No MCP SDK, package manager or runtime download. New implementation
code is MIT licensed; see [LICENSE](LICENSE). It replaces the GPL-licensed
external mcp-server-lib and shell wrapper without copying their implementation.
Configuration under `lisp/` still owns tool behavior, permissions and lifecycle.
The package itself does not depend on Ratatoskr, ACP or agent-shell.

## Protocol and lifecycle

One UTF-8 newline-delimited stdio connection owns one MCP protocol session.
Supported revisions: 2024-11-05, 2025-03-26, 2025-06-18 and 2025-11-25; unknown
revisions negotiate 2025-11-25. Complete initialize and initialized notification
before tools/list or tools/call. Ping is supported; resources, prompts and HTTP
are not. Older revisions accept bounded batches; June 2025 and later refuse them.
Frames are limited to 64 KiB, replies to 1 MiB. Calls run sequentially.

The bridge passes base64 JSON to one fixed endpoint through an explicit local
emacsclient socket. Tool arguments are never read as Lisp or shell commands.
Only registered tools in the supplied opaque scope are callable. A stdio
reconnect retains the scope; lead replacement or closure revokes it. Closing
the bridge does not close Emacs or unregister another session's tools.

The local socket is a trusted operator boundary: emacsclient itself can evaluate
Lisp, while the MCP tool surface exposes no arbitrary eval or buffer-write tool.
A bridge timeout terminates its emacsclient, but cannot undo a dispatched action;
do not automatically retry a spending operation that timed out.

## Validation

`just test-owned-mcp` exercises protocol, endpoint schemas and real disposable
Emacs sockets. `just test-agent-api-mcp` checks the ten configured tool closures
through the encoded endpoint against fixture buffers. `just test-agent-api`
exercises helper orchestration against a fake ACP adapter. `just test` includes
the package and endpoint suites, alongside the normal configuration gates.
No test needs private notes, credentials, package installs or paid model calls.

See [migration instructions](MIGRATION.md) and the component READMEs.
