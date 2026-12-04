# Changelog

All notable changes to this project will be documented in this file.

The format is based on [Keep a Changelog](https://keepachangelog.com/en/1.0.0/).

## Unreleased

### Added

- Add a `start-beads-task` prompt to pick and work on an unblocked
  `in_progress` or `open` Beads task.

- Add `SPC i o t` to add a tag to the current Org file's `#+filetags`,
  creating the tag line at the end of the header metadata.

### Changed

- Replace the external `mcp-server-lib` Emacs transport with the owned
  `rata-emacs-mcp` stdio bridge, preserving session/project scope and helper
  confirmations. Interactive agent-shell sessions automatically reuse or create
  a local socket. Reload the configuration and reconnect sessions after upgrading.

### Removed

- Remove the Claude Code checklist loop, CLI/ACP backends, `SPC a i s l`
  commands and dedicated test recipes. Use Beads for task tracking; interactive
  Claude Code, Codex and Antigravity sessions remain available. Remove obsolete
  `rata-claude-loop-*` overrides from private settings manually.

- Remove built-in time and Org-roam MCP servers, Org-roam project config export
  (`SPC a m g`), toggle (`SPC a m t`) and owned-launcher activation (`SPC a m u`).
  Manage these MCPs in c-stack or standalone harness configuration. The optional
  additional-server registry now defaults to empty; private/client files are
  unchanged and obsolete local overrides should be removed manually.
