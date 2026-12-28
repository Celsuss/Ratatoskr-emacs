# ADR-0001: Maintain only the session-scoped Emacs MCP here

- Date: 2026-12-04
- Status: Accepted

## Context and decision drivers

Uncommitted work introduced owned time, Org-roam and Emacs MCP components,
but the live configuration code still used external mcp-server-lib for Emacs.
The operator uses standalone harnesses as well as agent-shell, and has chosen
c-stack for general MCP configuration. They explicitly requested removal of
time/Org-roam MCPs here and completion of the owned Emacs transport. Concern
about upstream support is an operator motivation, not an independently measured
maintenance assessment.

## Decision

Keep the standalone `packages/rata-emacs-mcp` endpoint/stdio bridge and its
`rata-mcp-core` protocol module. Connect the existing scoped Emacs tool closures
to this endpoint directly. Configuration owns session/project identity,
confirmations and helper policy. Interactive agent-shell generates each Emacs
entry at session time; loop/team shells remain excluded. Reuse/create only a
local socket in the current Emacs. Initialization starts no socket or server.

Remove owned time/Org-roam packages, defaults, dedicated tests and commands.
Keep the optional generic registry, defaulting to empty, for explicit local
servers. Do not edit c-stack, private settings or external harness config.

## Alternatives considered

- Retain mcp-server-lib: less protocol code to maintain, but does not satisfy
  the explicit request for a repository-owned Emacs bridge.
- Keep all three owned servers: duplicates the operator's chosen responsibility
  in c-stack and broadens this repository's maintenance scope.
- Export a global Emacs MCP: loses the session-bound ownership model; the
  existing tools depend on a particular lead/client/project.

## Consequences

The repository owns protocol compatibility, validation and socket lifecycle,
covered by package tests and fixture integration. Python stdlib and emacsclient
remain prerequisites. Existing project/helper permissions stay in configuration.
Users reconnect sessions after upgrades and manually remove obsolete private
settings. Existing installed libraries and client files are left untouched.

## Acceptance

Accepted by the operator's explicit instruction in this session on 2026-12-04.
Implementation tracking: Beads `emacs-wzh`; supersedes the earlier three-server
scope recorded in closed epic `emacs-cho` and historical roadmap MCP phases.
