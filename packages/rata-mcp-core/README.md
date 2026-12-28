# rata-mcp-core

Python 3.10+ standard library only. `Server(backend).serve()` serves one MCP
connection over binary stdin/stdout. A backend supplies `name`, `tools()` (tool
schemas) and `call(name, arguments)` (MCP tool result). `ToolError` represents
expected tool failure. No configuration or process starts on import.

See [the package inventory](../README.md) for versions, lifecycle and limits.
The validator supports the packages' object properties, required arguments,
strings/maxLength, numbers/bounds, booleans, enums and bounded string arrays.
It is deliberately not a general JSON Schema engine. Extra arguments, nulls,
duplicate keys, nonfinite numbers and non-object parameters fail. Old protocol
revisions accept bounded batches; newer revisions refuse them.
Schema additions require extending the validator and tests together.

Run `python3 packages/rata-mcp-core/test_core.py` from the repository root.
License: MIT; no upstream implementation code reused.
