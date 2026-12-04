# rata-emacs-mcp

Requires Emacs 28.1+, matching emacsclient, Python 3.10+ and sibling
`rata-mcp-core`. Add this directory to `load-path`, require `rata-emacs-mcp`,
and explicitly register tools with `rata-emacs-mcp-register-server`. It accepts
`:id` (opaque scope), `:tools` (list of `(FUNCTION :id NAME :description TEXT
:param-schemas OVERRIDES)`). Functions accept named positional/optional
arguments; default type is string, with explicit schemas for other types.
Closures work directly. Unregister the scope on owner/session teardown.

Start an Emacs local server explicitly, then configure the MCP client with:

```
python3 /absolute/path/packages/rata-emacs-mcp/stdio.py \
  --socket=/absolute/path/to/socket --server-id=registered-scope \
  --emacsclient=/absolute/path/to/emacsclient
```

Ratatoskr's session-time provider handles that local socket automatically:
it reuses this Emacs's local server or creates a unique socket in the running
process. It never starts a daemon or another Emacs, replaces an existing TCP
server, or touches another instance's default socket. Configuration loading
and batch startup do not create sockets.

The launcher never starts Emacs or evaluates client-provided Lisp. It calls a
fixed endpoint with base64 JSON; only tools/list and tools/call dispatch. It
does not load Ratatoskr or add any tools itself. Ratatoskr configuration supplies
the existing ten scoped tools and all confirmations/ownership/spend policies.
Reconnect retains the registered scope; retirement revokes it. EOF releases the
bridge process without stopping other Emacs registrations. A 40-second
emacsclient timeout reports failure; a dispatched action may still be awaiting
confirmation in Emacs. Do not blindly retry a timed-out spending operation.
The local Emacs socket remains a trusted operator boundary (emacsclient itself
has eval authority); this bridge exposes no eval tool to its MCP client.

Ratatoskr's approved registration contract is unchanged. Parameters below are
strings unless specified; `?` marks optional parameters. No argument selects
the owning lead, session, client or project:

| Tool | Parameters |
| --- | --- |
| diagnostics | file?, scope? (`file` or `project`) |
| xref_definitions / xref_references | symbol, file? |
| buffers_project | none |
| buffer_tail | name, lines? (integer 1–200) |
| agents_list | none |
| agent_read | id, lines? (integer 1–200) |
| agent_wait | id, states? (array of state names), timeout_s? (number 0–30) |
| agent_spawn | task, prompt (max 50000 characters), worktree? (boolean) |
| agent_send | id, prompt (max 50000 characters) |

The enclosing 64 KiB frame limit also applies to JSON-encoded arguments. Project
reads use existing open buffers/cached diagnostics, never arbitrary file visits;
helper reads/waits require ownership. Spawn/send use the existing confirmation,
three-helper cap, fresh adapter defaults, spend limits and draft-safe queue.
Read-only annotations are retained; spawn/send are explicitly not read-only.

Test with `just test-agent-api-mcp`, `just test-agent-api`, and
`just test-owned-mcp`. Standalone tests live here in `tests.el` and
`test_bridge.py`; the latter starts only an isolated temporary Emacs server.
License: MIT; independently implemented, no upstream code copied.
