# Ratatoskr-emacs Agent Guidelines

This file contains build commands, code style guidelines, and architectural patterns for agentic coding agents working on this Emacs configuration.

## Working on this Codebase

### Core Guidelines
- **Verify with tests**: Always run tests before declaring changes complete (`just lint`, `just compile`, `just test`).
- **Preserve existing behavior**: Maintain existing comments, docstrings, and established architectural patterns.
- **Safety**: Never execute destructive operations autonomously (`just clean`, `just reset`, `just rebuild-packages`, `rm -rf`) or touch private data (`~/.authinfo.gpg`, `~/workspace/second-brain/`) without explicit user direction.
- **Degrade gracefully**: Modules in `lisp/` should fail gracefully if an external tool/binary is missing, disabling only the affected feature rather than breaking overall Emacs startup.

## Commands

### Just Commands (Preferred)

The recipes live in `just/*.just` (`emacs`, `test`, `deps`, `deps-arch`,
`deps-debian`, `tools`), imported **flat** by the root `justfile`. Every target is
still `just <name>` with no module prefix.

```bash
# Run with this config
just run

# Run with debug-init to catch startup errors
just debug

# Run in terminal (no GUI)
just cli

# Batch-load a single module to verify it parses
just load lisp/init-evil.el

# Byte-compile a single file for syntax checking
just check lisp/init-evil.el

# Full batch init (loads early-init + init; slow on first run due to elpaca)
just batch

# Run all tests (lint + compile + startup)
just test

# Run convention linting only (fast, no Emacs needed)
just lint

# Check startup-warning classification with fixture output (no Emacs needed)
just test-startup-check

# Byte-compile all files
just compile

# Rebuild every package's .elc/.eln with the Emacs installed now — the fix after an
# Emacs upgrade. Deletes only derived artifacts; sources, custom.el and
# var/ are untouched. Operator-run, like clean; stop a daemon on that checkout first.
just rebuild-packages

# Clean all generated artifacts (elpaca, eln-cache, etc.)
just clean

# Full reset: clean then run
just reset

# Find TODOs in .el files
just todos

# Install git pre-commit hook (one-time)
just install-hooks

# Install system dependencies. Dispatches on /etc/os-release: pacman+yay for the
# Arch family, apt-get + language toolchains for the Debian family. Force one with
# `just install-deps-arch' / `just install-deps-debian' on an odd derivative.
just install-deps

# Report which dependency BINARIES this host actually has, with resolved paths.
# The dependency lists in install-deps are statements about what should be present;
# this is the only one about this machine. Informational: always exits 0.
just check-deps
```

### Emacs Commands (Manual)
```bash
# Run with this config
emacs --init-directory ~/workspace/Ratatoskr-emacs

# Recommended alias
alias emacs-dev="emacs --init-directory ~/workspace/Ratatoskr-emacs"

# Test syntax by loading init file
emacs --batch --eval "(load-file \"~/workspace/Ratatoskr-emacs/init.el\")"

# Test specific module
emacs --batch --eval "(load-file \"~/workspace/Ratatoskr-emacs/lisp/init-evil.el\")"
```

## Repository Context & Navigation

- **`repomix-output.xml` is an optional, per-machine fallback.** It is a generated
  whole-repo pack (~133k tokens, 59 files) — useful when you genuinely need to see many
  files at once (a cross-cutting rename, an unfamiliar dependency web), never as a first
  read. It is gitignored, so it may simply be absent on a given checkout; do not assume it
  exists, and do not treat a missing pack as a fault.
  - Set it up once: `just install-repomix` (needs `node`/`npx`; no global install required).
  - Refresh after significant changes: `just repomix`.
  - Scope lives in `repomix.config.json`. It deliberately excludes `SPEC.md` (drifted —
    grep it), plus everything `.gitignore` already covers.

## Per-machine configuration

Two gitignored files, two different jobs. Do not merge them and do not hand-edit the wrong
one (two files with distinct roles):

| File | Written by | Contains |
|---|---|---|
| `custom.el` | Custom itself, on every `M-x customize` save | faces, `safe-local-variable-values`, theme trust. Disposable churn — never hand-edit, never sync. |
| `local.el` | you, by hand | per-machine values that must not reach the public remote: instance hostnames, corporate identity |

**`local.el.example` is committed and is the authoritative checklist** for what a fresh
checkout needs. A new machine is `cp local.el.example local.el` plus filling in the values.

- Loaded by `init.el` after `custom.el` (a hand-written value beats a stale Custom one) and
  before the modules, so their `defvar`s see it. Plain `setq` is correct there: `defvar` and
  `defcustom` both leave an already-bound value alone.
- **Adding a value that must stay private means adding a commented line to
  `local.el.example` in the same commit.**
- **A value the template names must not be the target of a use-package `:custom` clause.**
  `:custom` expands to `custom-theme-set-variables`, which runs when the *package* loads,
  after `local.el`, and overwrites a plain `setq` without a word. Route it through a
  `rata-` variable the clause reads from (`rata-khoj-server-url` is the worked example).
- Tokens and passwords do **not** go here. They live in `~/.authinfo.gpg`, read lazily
  through `rata-auth-get` (`lisp/init-system.el:50`) so that startup never blocks on GPG.
- `lisp/init-sql.el` is the worked example: its six Snowflake parameters are `nil` in git and
  `rata-sql-snowflake-uri` signals a `user-error` naming the unset ones rather than building
  a URI out of nils.

## Architecture

The config follows a modular structure: `early-init.el` → `init.el` → modules in `lisp/`.

**Startup sequence:**
1. `early-init.el` — disables package.el (elpaca replaces it), removes UI chrome, sets `gc-cons-threshold` to max
2. `init.el` — bootstraps elpaca, resets GC after startup, adds `lisp/` to load-path, loads `custom.el` then `local.el` (see **Per-machine configuration** below), then requires all modules via `rata-load-module`
3. Modules are loaded in strict order (dependencies matter):

```
init-pkg → init-system → init-net → init-ui → init-evil → init-completion →
init-dev → init-beads → init-lang → init-rust → init-go → init-python → init-cpp →
init-cmake → init-terraform → init-just → init-docker → init-markdown →
init-yaml → init-ansible → init-jupyter → init-helm → init-pkgbuild →
init-casual → init-sql → init-k8s → init-gamedev → init-snippets →
init-llm → init-mcp → init-claude-loop → init-claude-loop-acp → init-khoj → init-irc →
init-elfeed → init-elfeed-hn → init-mail → init-jira → init-persp →
init-agent-permissions → init-agent-center → init-agent-sessions → init-agent-worktree →
init-agent-api → init-agent-capture → init-agent-prompts → init-agent-review →
init-agent-artifacts → init-agent-team → init-org → init-blog → init-dialogic →
init-present → init-dashboard
```

**Key modules:**
- `init-pkg.el` — elpaca config, `use-package-always-ensure t`
- `init-system.el` — no-littering, exec-path-from-shell, savehist, recentf, ediff, TRAMP, shackle
  Also owns `rata-org-roam-dir` before Khoj/Org/MCP modules load. Khoj's
  index directories and Org's directory derive from this one setting; local.el
  may override it. Org-roam protocol loads only with org-roam. The simple-httpd
  recipe targets skeeto/emacs-httpd using Elpaca's `(REMOTE . LOCAL)` form to
  retain the installed checkout name; legacy `:local-repo` is ignored upstream.
- `init-net.el` — one function for fetching a URL (`rata-net-retrieve`) and the glue
  that makes `shr` use it for a page's images (`rata-net-with-shr-images`). Owns no
  package. It exists because **url.el does not race IPv6 against IPv4 the way curl
  does**: on a network that advertises an IPv6 address and a default route but carries
  no IPv6 traffic — an ordinary RA here, with or without the VPN — every host that
  publishes an AAAA record is unreachable from url.el, while curl has it in under a
  second (FAIL-0024, FAIL-0027). Three things are load-bearing. **It is the only
  function in the config that opens a connection**, so the test suite fences exactly one
  symbol: `rata-net-retrieve` is advised to fail any test that would reach the network.
  **Every reply is a result plist delivered from a timer**, `(:ok t :type T :body S)` or
  `(:error REASON)`, exactly once, never a signal — curl's exit code, a size cap and the
  backstop timeout all become the same shape. **Images are shr's, not ours**:
  `rata-net-with-shr-images` records the `url-queue-retrieve` calls shr makes instead of
  sending them (a five-second `url-queue-timeout` is what turned every picture into a
  permanent grey `shr-make-placeholder-image`), fetches them here, and hands each arrival
  back to `shr-replace-image`, so placeholders, sizing and image keys stay upstream's. A
  caller passes a guard (`rata-net-make-guard`) so a late image is dropped rather than
  drawn into a buffer that has moved on. Tests: `rata-test-net-*`, against
  `tests/fixtures/fake-curl`; nothing contacts the network.
- `init-elfeed.el` — elfeed itself: the `rata-elfeed-views` filter table behind the `f`
  prefix, `feeds.org` through elfeed-org, and `rata-elfeed-retag`. It also gives every
  entry its pictures: an `:around` advice on `elfeed-insert-html` — the single point the
  body, `elfeed-show-fetch-link` and readable mode all render through — wraps the render
  in `rata-net-with-shr-images`, with a guard keyed on `elfeed-show-entry`, because
  elfeed shows every entry in the one `*elfeed-entry*` buffer and a late image would
  otherwise land under the next story. The advice is at top level, not in the
  `use-package` `:config`.
- `init-ui.el` — gruvbox-dark-medium theme, relative line numbers, which-key, nerd-icons, golden-ratio
- `init-evil.el` — evil + evil-collection, `general.el` with `rata-leader` definer (`SPC`), winum; contains `(elpaca-wait)` to synchronize general + evil before downstream modules use them
- `init-completion.el` — orderless + vertico + marginalia + consult + embark + corfu
- `init-dev.el` — lsp-mode, apheleia (formatting), flycheck, magit, projectile, vterm, diff-hl
- `init-beads.el` — `SPC g t` opens a read-only, project-local Beads dashboard.
  Autoloads `rata-beads.el`, which uses Magit's existing `magit-section` dependency
  for single-row tasks (ID, Status, Pri, Type, Title), grouped under foldable epic
  dividers using explicit parent links, and task details in a
  reusable right side window. Every query is an asynchronous
  `bd --readonly --json` process, with a timeout and a generation guard; refresh
  failures preserve the previous display. No database files are read directly.
  Tests: `tests/beads-tests.el`, loaded by the main ERT suite, against
  `tests/fixtures/fake-bd`; no real database or network is used.
- `init-lang.el` — cross-cutting language infrastructure: tree-sitter (treesit-auto + grammar sources), dap-mode core, combobulate. Per-language config lives in dedicated `init-<lang>.el` files that load after this one.
- `init-<lang>.el` — one file per language: `init-rust`, `init-go`, `init-python`, `init-cpp`, `init-cmake`, `init-terraform`, `init-just`, `init-docker`, `init-markdown`, `init-yaml`, `init-ansible`, `init-jupyter`, `init-helm`, `init-pkgbuild`. Each contains the `use-package` forms, mode-local keybindings, and helper functions for that one language.
- `init-llm.el` — gptel, ellama, aidermacs and agent-shell under `SPC a i`. **The three
  model tools are configured from one list, `rata-llm-providers`**: each entry is a
  plist with a `:name`, a `:protocol` (`ollama`, or `openai` for any OpenAI-compatible
  chat-completions server such as LiteLLM), a base `:url`, a `:models` list whose first
  entry is the default, and optionally an `:embedding-model` and an `:auth-host`. Pure
  functions (`rata-llm-gptel-backend-spec`, `rata-llm-ellama-provider-spec`,
  `rata-llm-aider-model`, `rata-llm-aider-environment`) derive each tool's own shape from
  the same entry, and are tested against a fixture of each protocol. The tracked default
  is Ollama on localhost, which is not identity, so it stays in git; a work proxy is set
  in `local.el` (the template is in `local.el.example`). **No key is in either file:** an
  `openai` entry reads it from `~/.authinfo.gpg` via `rata-auth-get`, through a closure
  gptel and llm call at request time, and for aider from
  `aidermacs-before-run-backend-hook`, which upstream runs inside a `let` of
  `process-environment` so the key reaches the aider child and nothing else. gptel and
  ellama register every entry (switch with `gptel-menu` / `ellama-provider-select`);
  aider takes the first. A malformed entry is a `display-warning` at load naming the
  entry and the fault, which `just batch-strict` fails on. The agent-shell half (ACP
  adapters, the Enter/TAB keys) is unaffected by the provider list.
  **Enter in a shell buffer is the operator's contract, not upstream's:** normal state
  submits, insert state inserts a newline, and TAB folds a `> ...` section header
  (upstream's `RET` toggle on the chrome is removed). Pinned by
  `rata-test-agent-shell-enter-submits-and-tab-folds`.
  In a shell buffer the local leader `,` carries the session commands — `R` restart
  (clears the session), `S` permission mode, `m` model, `t` thought level, `p` latest
  permission prompt, `q` quote region, `y`/`c` copy last output / code block, `e`
  compose, `a` fold all, `f` fork, `u` usage, `o` shell↔viewport — from one table,
  `rata-agent-shell-local-keys`. Upstream ships no evil keys at all, and its own
  one-letter keys (`n p r TAB + - 0`) are shadowed by evil's normal state.
  `rata-test-agent-shell-local-leader-keys` reads the same table, so a key added there is
  tested and a command renamed upstream fails the suite.
  Restores show only the latest prompt and response by default (`last`). Optional
  `full` history is restored cooperatively by `rata-agent-history.el`,
  loaded only after agent-shell: per-buffer jobs dispatch bounded text chunks,
  batch transcript writes, label each completed turn once and gate submission
  until upstream's finalizer runs. Job/state/client/session identity invalidates
  stale timers. Interrupt cancels the local replay with a visible partial-history
  notice. `rata-agent-history-transport.el` carries a GPL-attributed, version-guarded
  ACP 0.17.1 start-client shim: an O(1) FIFO plus bounded input parsing, including
  draining replies before the process-exit sentinel. Guarded for agent-shell
  0.87.4; revalidate before enabling on a newer version. Do not edit Elpaca sources.
  Tests: `tests/agent-history-tests.el` in the main suite and `just test-agent-history`;
  `just benchmark-agent-history` compares synthetic restore latency without API calls.
- `init-mcp.el` — declared interactive MCP registry, loaded after `init-llm` and
  before the loop modules. `rata-mcp-servers` entries name stdio command/args/env
  or HTTP/SSE URL/type and targets (agent-shell; gptel reserved). Pure validation
  and ACP constructors never evaluate environment lambdas. Secrets may use
  `rata-auth-get` inside lambdas, evaluated by upstream only at session start.
  No package or server starts during init. Missing commands disable only that
  server and warn once; malformed entries name their field faults without
  printing env values. `just batch-strict` rejects invalid registry warnings;
  expected missing-executable warnings remain informational. Default server:
  time via uvx/mcp-server-time. Per-machine
  list belongs in local.el; checklist/example in local.el.example. Autonomous
  loop shells set `agent-shell-mcp-servers` buffer-locally nil for the async
  session handshake. Team shells retain their own local nil. Fixture ACP wire
  tests prove ordinary shells receive the registry and loop shells do not.
  This isolates Emacs's registry; standalone Claude configuration remains its
  own policy. Pure org-roam constructors derive expanded local paths and ACP
  environment pairs without filesystem access; standalone Claude config is data
  only. Command/enabled/database overrides are in local.el.example. The bridge
  command selects `aserranoni/org-roam-mcp` explicitly through `uvx --from`:
  bare `uvx org-roam-mcp` selects an unrelated Emacs-backed PyPI distribution.
  The command constrains MCP to SDK 1 and invokes `python -m org_roam_mcp.server`:
  SDK 2 removes its required API, and the upstream console script does not await
  async main. `just test-org-roam-mcp` exercises real MCP initialize/list/search
  against temporary notes/SQLite, with an explicitly provided existing Python
  environment (optional public source import root). It never installs packages
  or discovers personal corpus paths. No-littering's database is under var/org/org-roam.db; the template documents
  this override. The bridge registers only after agent-shell loads, when enabled and its
  executable is available. Missing/invalid commands warn once, never block
  shell startup; refresh is idempotent and retains local nil exclusions.
  Explicit registry entries win on name clashes. `SPC a m s` shows the readonly
  cockpit (command/path availability, database presence, registration), without
  starting servers or evaluating secrets. `SPC a m t` toggles new interactive
  sessions. `SPC a m g` explicitly exports the current project's .mcp.json:
  atomic write, unrelated servers/options/env and JSON false/null preserved,
  malformed input/symlinks/unsaved buffers refused. New files are mode 0600.
  Paths are probed only in the explicit cockpit, never at module load. Runtime
  live/time/org-roam checks remain operator verification under emacs-7xk.17.
- `init-claude-loop.el` — drives the `claude` CLI through a `- [ ]` checklist file, one headless `claude -p` process per task. Pure Elisp (no external package): `make-process` + a filter that decodes `--output-format stream-json` events into the `*claude-loop*` buffer. The only module in the config with real async-process plumbing, and the only one with its own state machine, so it has conventions of its own:
  - **Control flow is a trampoline, not a callback chain.** Sentinels and timers only record an outcome and call `rata-claude-loop--later`; every transition then runs from a zero-delay timer at top level. Errors signalled inside a sentinel are demoted to a `*Messages*` line, and marking a checkbox calls `save-buffer` and `org-todo` (arbitrary hook code) — neither belongs in a process callback. `rata-claude-loop--guard` turns any error into a visible halt.
  - **Staleness is handled by `:epoch`**, an integer bumped on every spawn and every stop. Callbacks and timers capture the epoch they were created under and no-op on mismatch; one check covers the child, the stderr pipe, the timeout timer, the grace-period kill and the pending step timer. `:outcome` is write-once per attempt so a timeout's verdict survives the kill it causes.
  - **Success is decided from the `result` event, never the exit code alone** (`rata-claude-loop--classify`). `claude -p` exits 0 for a task that gave up and for one whose edits were all silently denied. `:pending` must be flushed at EOF — the CLI does not newline-terminate its last line, and that line carries the result event.
  - **Failures retry by resuming the session** (`--resume` with the captured `session_id`), bounded by `rata-claude-loop-max-attempts`. `--resume` inherits no configuration, so `rata-claude-loop--common-args` exists to re-pass every flag.
  - **How an attempt reaches Claude is a backend** (`rata-claude-loop-backend`, default
    `cli`; the table is `rata-claude-loop--backends`). A backend implements `:check
    :start :retry :attempt :live-p :stop :kill` and nothing else; the state machine,
    marking, verify, budgets and journal are shared. It reports an attempt as a
    normalised record (`rata-claude-loop--cli-attempt` documents the keys), and
    `rata-claude-loop--classify-attempt` reads only that, never a backend's wire format.
    Every attempt starts with `rata-claude-loop--attempt-begin` (epoch bump, verdicts
    cleared), and a backend must record `:session-id` or the attempt cannot be retried.
    The run captures its backend in `:backend` at start. e2e §16 drives a full run
    through an in-process fake backend, which is the proof the contract suffices.
    Plan for an agent-shell (ACP) backend: `plans/claude-loop-agent-shell.md`.
  - **Checkboxes are matched by text, not line number**, and an ambiguous match halts rather than ticking the wrong box.
  - **A plan written as `## Phase N` / `## Task N` headings runs as-is.** In a non-Org
    file with *no* checklist item at all (open or ticked — checkboxes win, so a phase is
    never sent with its sub-boxes and then made to run them again), any Markdown heading
    matching `rata-claude-loop-heading-regexp` is a task, its detail is its section down
    to the next heading of the same level, and it is closed by appending ` [done]` or
    ` [skipped]`. Pre-marking a phase `[skipped]` by hand keeps it out of a run. Fenced
    code is skipped, and so is a matching heading inside another task heading's section
    (`### Task 1.1` under `## Phase 1` is Phase 1's detail, not a second run). Every scan goes through `rata-claude-loop--open-tasks`, so the first
    task, the open count behind the progress guard and the ambiguity check cannot disagree.
  - Its output buffer derives from `special-mode`, which is in none of evil's state lists — so buffer-local keys go through `evil-define-key*` (the function form; `evil-define-key` is a macro and would compile to a broken function call), not plain `define-key`.
  - **A failed task does not have to end the run.** `rata-claude-loop-on-task-failure`
    is `halt` (default, right when you are watching), `skip` (mark the box `[-]`, record
    it, continue — right when you are not) or `ask`. A box that cannot be marked
    unambiguously halts whatever the policy says: an open box is handed straight back as
    the next task, so skipping without marking would run it forever. A single-task run
    always halts.
  - **Spend is accumulated, not merely displayed.** `--max-budget-usd` is per invocation,
    so with retries and fifty tasks it bounds nothing useful.
    `rata-claude-loop-run-budget-usd` is the run-level cap, checked in
    `rata-claude-loop--advance` — between tasks, never mid-task, because the task in
    flight has already been paid for and cutting it off before its verify and its
    checkbox wastes that spend rather than saving it.
  - **The prompt carries the detail written under the task**, not just the checklist
    line: indented lines under a Markdown checkbox, the entry body of an Org TODO
    (drawers and planning lines dropped). Read once, when the task starts, so a resumed
    retry cannot be answering a description that has since been edited.
  - **Every run is journalled** as JSON lines under `rata-claude-loop-journal-directory`.
    The state machine lives in memory; the session ids are the one thing a restart cannot
    recompute and the only way back into a task by hand. A journal write failure disables
    journalling and reports once — it can never stop a run.
  - **An instruction the agent cannot obey is answered with a fabrication.**
    `acceptEdits` auto-approves file edits and nothing else, so until
    `rata-claude-loop-allowed-tools` is set the agent cannot run a command at all —
    print mode denies silently rather than prompting. A task told to verify its work
    and structurally prevented from doing so reads its own diff, calls that
    verification and reports `done`. Hence three things that only work together:
    `--allowedTools` patterns (narrow — `Bash(just:*)`, never `Bash`), a prompt that
    says re-reading the diff is not verification, and a third verdict
    `RATA-TASK-STATUS: unverified` so the honest answer has an encoding. A denied
    `Bash` now fails the attempt as kind `unverified`
    (`rata-claude-loop-verification-denial-tools`) rather than being tolerated: the
    denial exists *because* the agent tried the call, so it is evidence about what
    happened, where the status line is only a claim. The buffer prints the
    `--allowedTools` pattern that would have let it through, because the run has
    already paid to discover it. See notes on tool permission denials below.
  - **The verify command is baselined before the first task** (`rata-claude-loop-verify-baseline`).
    A gate that is already red says nothing about a task, and every task would spend its
    retries being told to fix a break it inherited. The baseline's output is deliberately
    discarded rather than kept as retry feedback.
  - Tests: pure functions in `tests/run-tests.el`; the state machine in `tests/claude-loop-e2e.el` via `just test-claude-loop`, against a stub CLI with no API calls.
- `init-claude-loop-acp.el` — the `agent-shell` backend for the claude-loop: set
  `rata-claude-loop-backend` to `agent-shell` and each task runs in its own agent-shell
  buffer ("Claude loop …") over ACP via `claude-agent-acp`, retries are further prompts
  into the same live session, and the shell can be opened and read while it runs. It
  implements the seven `rata-claude-loop--backends` operations plus `:teardown` (a
  finished run closes its last shell; a halted one keeps it for reading) and owns nothing
  else. Five things are load-bearing. **The responder only ever answers `reject_once`,**
  chosen by kind: `allow_always` is persisted by the adapter as a durable Claude
  settings rule, and the reject option's id is `"reject"`, not its kind. It answers only
  for the loop's current shell while an attempt is in flight (agent-shell calls it with
  the requesting shell current) and hands every other request to the responder that was
  installed before, re-wrapping it at each attempt. **A denial is recorded in the
  attempt record in the CLI's `permission_denials` shape,** with ACP kinds mapped to
  Claude tool names (`execute` → `Bash`), because the turn itself still ends `end_turn`.
  **Cost is a delta:** the adapter's `usage_update` reading is the session's running
  total, and a retry reuses the session, so each attempt is charged what it added; a new
  shell starts the mark at 0. **Limits travel in `_meta`:** `allowedTools`, `maxTurns`,
  `maxBudgetUsd`, `model` in `claudeCode.options` (spread into the Agent SDK options),
  the append in top-level `systemPrompt`; `rata-claude-loop-extra-args` must be exactly
  `("--permission-mode" MODE)` and anything else is refused at `:check`. Under ACP
  `maxBudgetUsd` applies to the whole session, i.e. per task, not per attempt. **It
  calls the private `agent-shell--start`** (`:no-focus t :session-strategy 'new`), since
  the public entry point focuses the buffer and offers a session picker;
  `rata-test-claude-loop-acp-upstream-entry-points` pins the keywords from the docstring's
  usage line (a compiled `cl-defun` reports `(&rest rest)`). agent-shell is only required
  by `:check`, never at load (`rata-test-claude-loop-acp-loads-without-agent-shell`).
  Tests: `just test-claude-loop-acp` (run by hand; not part of `just test`) drives the real
  agent-shell and acp.el against `tests/fake-claude-acp`, a scripted python3 ACP agent
  that logs every message it receives, so the suite asserts on the wire. Plan, spike and
  open phases: `plans/claude-loop-agent-shell.md`.
- `init-agent-center.el` — the `*Agents*` panel (`SPC a i o`): every live agent-shell
  session across all persp layouts, grouped by layout, with a state per shell —
  `needs-input` (permission question open), `error`, `done` (turn finished while you were
  not looking), `working`, `starting`, `ready` — most urgent first. `SPC a i n` jumps
  straight to the shell that most needs you; `global-mode-string` carries `⚠2 ✓1 ●3`
  counts so the panel need not be open (no desktop notifications, operator decision).
  Plan and design: `plans/ai-control-center.md`. Owns no package, like `init-claude-loop.el`.
  Four things are load-bearing. **One pure function owns every transition**
  (`rata-agent-center--next-state`), driven by agent-shell's event stream through
  `agent-shell-subscribe-to` on `agent-shell-mode-hook`; `agent-shell-status` is the truth
  it is reconciled against at render time (`rata-agent-center--reconcile`). **Callbacks
  only record and schedule** (a 0.2 s debounced render, a no-op while the panel is hidden)
  — the claude-loop trampoline discipline — and a handler error lands on the entry as
  `error`, because agent-shell demotes a subscriber error to a `message`. **The panel is a
  side window that persp must never save:** persp stores each layout's window state,
  side windows included, and restores it on switch, so the panel deletes itself
  in `persp-before-deactivate-functions` (which runs before persp saves) and re-displays
  in `persp-activated-functions` while pinned; `q` unpins. No shackle rule for
  `*Agents*` (`rata-test-agent-center-no-shackle-rule`). **agent-shell is never
  required**: adoption of already-open shells waits on
  `rata-agent-center--agent-shell-loaded-p` (`featurep`, because `agent-shell-buffers`
  is an autoload and `fboundp` would load it). Panel keys (normal state, via
  `evil-define-key*`): `RET` go (layout, then shell), `o` show, `]]`/`[[` next/previous
  row that needs you, `TAB`/`za` fold a layout (a folded-layouts set re-applied on every
  render — tabulated-list has no fold of its own), `c` new shell in the row's project,
  `K` interrupt, `a`/`A`/`d` allow/always/deny permission without visiting the shell,
  `g r` refresh, `q` close. **A dim activity line under a row** (A2,
  `rata-agent-center-show-activity`) shows the latest tool call or the start of the
  latest agent message. It is a second printed line, not a column, via
  `tabulated-list-printer`: that is only safe because the panel has no sort key, so
  `tabulated-list-print` never takes its one-line-per-entry incremental path. The line
  carries the row's `tabulated-list-id`, so row commands work on it, and `]]`/`[[`
  skip it by its `rata-agent-center-activity` property. An event that changes only
  the activity renders at most once per `rata-agent-center-activity-interval`, never
  per chunk. Tests: `rata-test-agent-center-*` in
  `tests/run-tests.el`, all on synthetic event alists — nothing starts an agent.
  A working interactive ACP shell with no events for
  `rata-agent-center-stall-seconds` (180 by default) becomes `stalled`, directly
  below `needs-input` in attention order, with a `◷` mode-line count. Any new
  event clears inactivity; permission/error/completion events keep their usual
  meanings. One 30-second timer runs only while interactive ACP shells are busy;
  vterm and loop shells are excluded.
  Panel `D` reviews the latest turn against a tracked-tree snapshot, with newly
  untracked files listed separately. `rata-agent-center-turn-snapshot` uses
  `git stash create` (clean tree → HEAD), preserving refs, staged and working
  contents. The deferred advice on `agent-shell--send-command` takes it before
  the ACP request: waiting for an event subscriber's render would race edits.
  No snapshots for loop shells; failures discard stale evidence and leave
  sending intact. Magit is loaded only when the operator opens turn review.
  Panel `h` inserts `prompts/handoff.md` into another interactive shell; `f`
  intentionally auto-sends via upstream's native prompt queue, with `⏭N` in
  the row. `m` toggles persistent broadcast marks and `B` inserts into marked
  shells (`C-u B` intentionally sends through that same queue). All targets
  are validated before broadcast; loop/team-owned shells and vterm are refused. Queue
  loss at cleanup or unexpected buffer death is recorded, then reported from
  rendering. There is no second queue drainer to duplicate upstream sends.
  Public `rata-agent-state-change-functions` receives `(entry old new)` once per
  transition from the debounced render path, even with the panel hidden; loop
  shells are excluded. Hook errors are isolated and reported once per function.
- `init-agent-sessions.el` — explicit saved-session restore (`SPC a i s O`,
  preserving Codex on lowercase `o`), Consult transcript history (`SPC a i s h`)
  and the panel's folded `Recently closed` group (last ten, savehist). Shutdown
  saves only IDs/display metadata as versioned JSON under `var/`; batch runs
  never overwrite it and startup never resumes an agent. `agent-shell` remains
  deferred. The public resume API takes only a session ID, so a dynamic
  `agent-shell-preferred-agent-config` of `(auto . CONFIG)` pins the recorded
  agent before upstream starts the client, without persisting configs/secrets.
  Center callbacks cache selected session fields and queue removal snapshots;
  `rata-agent-removed-functions` runs from rendering before closed rows are built.
  Live shells are saved even if panel tracking was disabled. History reads only
  headers/first prompts in known projects' transcript directories, including
  copies retained after worktree finish; it never scans notes. Collision-safe
  copies are matched by session ID, and restoring into the main checkout instead
  of the recorded worktree requires confirmation. Transcript frontmatter gains
  `rata_owner`: normal restore refuses loop/team sessions, and legacy unlabelled
  transcripts require explicit confirmation of normal interactive policy.
  Tests: `tests/agent-sessions-tests.el`, loaded by the main suite; all files are
  fixtures and agent starts/pickers are stubbed. GUI/live restore NOT TESTED.
- `init-agent-worktree.el` — one git worktree per agent task (B6 in
  `plans/ai-agent-roadmap.md`). `SPC a i s w n` / `C` in `*Agents*` cuts `agent/<slug>`
  from the local default branch (origin/HEAD's name, main, then master), adds a worktree at
  `<main checkout>/.agent-shell/worktrees/<slug>`, switches to a persp layout named
  after the branch (so the panel files the shell there) and starts `agent-shell-new-shell`
  in it. `SPC a i s w f` finishes one; `SPC a i s w o` opens an existing
  linked worktree by branch/path and starts a fresh shell in its layout. Selection
  includes manual/detached worktrees, excluding the main checkout and missing paths.
  Upstream's `agent-shell-new-worktree-shell` takes no arguments (random name,
  directory prompt, branch cut from HEAD), so the `git worktree add` is ours, run
  through `process-file` with an argument list. Three things are load-bearing. **The
  base is recorded in the repo config** as `branch.<b>.rataAgentBase`: it is what
  "merged" means at finish time after a restart, and its presence is the only thing
  that makes a worktree finishable — the main checkout and hand-made worktrees are
  refused. **Finish refuses rather than asks** while anything would be lost
  (`git status --porcelain` non-empty, an unsaved file buffer, `merge-base
  --is-ancestor` failing), then asks once, and branch deletion (`git branch -d`, never
  `-D`, never `worktree remove --force`) is a second question. **Transcripts are copied
  out first:** agent-shell writes them inside the worktree, where `.agent-shell/` is
  ignored (via the shared `info/exclude`, which this module ensures), so `git worktree
  remove` would delete them silently. The panel's group heading shows `repo ⎇
  branch` through `rata-agent-center-project-label-functions`, computed once at
  registration. Tests: `rata-test-agent-worktree-*`, against throwaway repositories
  with `GIT_CONFIG_GLOBAL=/dev/null`; the shell start is stubbed.
  Lifecycle hooks receive `(dir branch base)`: `rata-agent-worktree-created-hook`
  after base recording, `rata-agent-worktree-before-finish-functions` after checks
  and confirmation while git evidence remains available, and
  `rata-agent-worktree-finished-hook` after removal, before optional branch deletion.
  Return values never veto finish; errors are reported and remaining hooks continue.
  `rata-agent-worktree-base` selects default/current for interactive commands;
  `C-u` reverses it once. No fetch or ref update. The creator accepts an explicit
  fourth BASE; its third BACKGROUND argument and nil-BASE current-branch behavior
  remain compatible with engineering-team callers. `rata-agent-tasks.el` is lazy:
  `SPC o r a` / Org `, a`, Jira list/detail `, a`, build a draft from the selected
  task. REPO inherits heading → ancestor → file, then Jira project memory or a
  project picker. An invalid resolved repo refuses. The prompt is inserted once
  when ready, never submitted. Existing Org headings gain AGENT_BRANCH and the
  first AGENT_SESSION through the debounced render hook; callbacks only record.
  Properties remain unsaved buffer edits. No Jira writes or new Org headings.
  Tests: `tests/agent-tasks-tests.el`, fixture issues and temporary repositories.
- `init-agent-api.el` — lazy scoped Emacs MCP entry; `rata-agent-api.el` loads
  only for an eligible interactive session (or fixture tests). No startup library
  load, process, server start or install. A session-time provider runs before
  upstream serializes MCP, skipping every buffer-local override, including nil.
  Missing mcp-server-lib/launcher/emacsclient/bash or a local Emacs server omits
  the server with one warning. Reviewed upstream 0.5.0; see transport spike in
  plans/ai-agent-roadmap.md. Public bundled registration creates one opaque scope
  per MCP configuration, bound to lead buffer/client/project and first session
  ID; replacement/kill revokes it and pairs unregister. Stdio reconnects retain
  the session scope. Existing global dispatch is never stopped by our teardown.
  Tool closures receive private, uninterned function symbols because the reviewed
  library's call dispatcher requires symbols despite accepting closures at
  registration. Retirement removes every binding, including on registration failure.
  Project read tools: cached diagnostics, project xref definitions/references,
  open file buffers, bounded buffer tail (200 lines/20k chars). No file visits,
  arbitrary eval or buffer writes. Internal/Git/agent-state buffers, nested repos,
  symlink escapes and other projects are refused; agent transcripts use the
  separately scoped agent tools. `agents_list`, `agent_read` and `agent_wait`
  see only helpers recorded for the lead buffer/client/session/project, including
  same-project isolation. New MCP endpoints for that same logical lead retain
  ownership; changed lead/helper identities or reused names never do. Waits
  recheck ownership on each wakeup, default to five seconds, clamp to 30, and
  leave no background waiter. Helpers carry IDs and lead metadata in panel entries;
  buffer closure forgets IDs. All ten allowlisted tools are registered.
  `agent_spawn` reserves a slot before confirmation (default on), caps live
  helpers at three, uses a fresh backend configuration with adapter-default
  permissions, and starts without focus/layout changes. Optional worktrees
  require saved/committed lead changes and explicit current branch base.
  Detached HEAD/nonrepos are refused; a failed start never deletes a worktree.
  `agent_send` accepts only owned helper IDs. Bounded pending messages drain
  once from the render hook after readiness and identity checks, then use
  upstream's native prompt queue to preserve operator drafts. Legacy prompt
  mode waits while an unsent draft exists. Invalidated ownership or disabled
  tracking cancels local pending messages visibly. Families nest in the panel
  within their own layout, sorted by the most urgent descendant, retaining
  individual row IDs and permission/attention actions. Cross-layout or stale
  links remain standalone helper rows; cycles cannot hide rows.
  Fixtures cover ownership, stale clients/IDs, narrowing, transport absence,
  scoped registration, caps/confirmation and temp-Git bases. `just test-agent-api`
  drives real agent-shell/ACP with a fake adapter: default permissions, exactly
  once submission, no focus change, and preserved operator draft.
  `just test-agent-api-mcp` exercises the installed MCP library's JSON-RPC
  dispatcher against fixture buffers, including foreign-project refusal and cleanup;
  it starts no socket or model and requires the library to be installed already.
  Operator verified live transport/client, project read refusal, confirmed helpers,
  default permissions, draft preservation and unrelated-lead refusal (.16/.17).
- `init-agent-capture.el` — finish-time dev-log offer, Return defaults to no.
  Nothing reads notes or requests an LLM until an explicit yes. It freezes Git
  log/stat evidence before removal, uses `rata-llm-default-provider`, and schedules
  writes outside the request callback. Empty/invalid summaries and failures write
  nothing. One project note selected by REPO (file property or heading), else one
  stable `devlog-<repo>-<path-hash>.org` node; append dated entries under Dev log.
  Never save an existing note's unsaved edits. `SPC a i s T` opens the existing
  troubleshooting T template with diagnostic and latest resolution, for editing.
  Batch finishing skips the offer. Tests bind temporary note/database paths and
  stub model/capture calls; no real private tree or provider is exercised.
- `init-agent-team.el` — lazy entry points for the explicitly started engineering
  team experiment. `M-x rata-team-dispatch` previews an eligible labelled Beads
  task; `rata-agent-team.el` owns guarded claims, verification, frozen evidence,
  recovery and human acceptance. `rata-agent-team-acp.el` owns independent role
  sessions with a pinned adapter tool policy and buffer-local MCP/permission
  settings. Dispatch chooses Codex/Claude and persists that choice; old records
  without a harness remain Claude. Only previews can change harness. Codex uses
  a reviewed native executable plus owned policy/file-tool scripts: no shell,
  hooks, apps, plugins, subagents or inherited MCP; reviewer is read-only.
  Starting a Codex developer authorizes its owned file-tool writes: the scoped
  responder selects `allow_once` automatically only during that developer's
  live attempt. Never persist an approval rule or approve reviewer writes.
  Role results accept one final bare JSON object (initial progress text is
  allowed) or legacy delimiters, with the same schema/identity checks.
  Codex USD/internal-turn caps are unsupported and displayed as such, with
  explicit start authorizing both roles; wall-time and repair limits remain.
  Acceptance starts `rata-agent-team-integration.el`: reconstruct the reviewed
  tree using a temporary Git index, commit only that tree, fast-forward the
  unchanged target branch, verify it, then CAS-close the issue. No reset, rebase,
  push or deletion. Hooks/source/target/ownership changes halt with work retained.
  `rata-team-integrate` recovers an accepted integration without model replay,
  including legacy accepted/closed records; closure requires real target checks.
  Integration has its own bounded local stage window after human acceptance.
  Tests: `tests/agent-team-integration-tests.el`, loaded with the team suite.
  `just test-agent-team-codex-policy` checks isolated native metadata/tool discovery
  with an explicitly supplied binary and no inference or operator credentials.
  No team subprocess, timer or package load at startup. The existing
  worktree creator's optional BACKGROUND argument avoids focus/layout changes;
  ordinary calls retain their behavior. Tests: `tests/agent-team-tests.el` in
  the main suite, and `just test-agent-team` for real ACP with fake processes.
  Plan: `plans/agent-engineering-team.md`. Live/GUI pilot is operator-run.
- `init-agent-prompts.el` — a prompt library for agent-shell (C12 in
  `plans/ai-agent-roadmap.md`). `SPC a i s P` picks a prompt from `prompts/*.md`
  (versioned) or `rata-agent-prompt-extra-directory` (per machine, set in `local.el`,
  wins on a name clash), fills `{{region}} {{file}} {{diff}} {{error}} {{project}}`, plus
  `{{agent-output}} {{agent-diff}} {{notes}}` from the buffer you came from, and **inserts without submitting** into the
  project's shell (`C-u` picks one; a busy shell gets it through its prompt queue).
  Owns no package and never requires agent-shell at load. Two things are
  load-bearing. **Expansion is one pure pass** (`rata-agent-prompt-expand`, a
  `replace-regexp-in-string` with LITERAL), so a `{{…}}` or `\1` inside your own
  region is never re-expanded. **A gap stays visible:** a placeholder with no value,
  or an unknown one, is left as written and named in the echo area
  (`rata-agent-prompt-unfilled`), never replaced by empty text;
  `rata-test-agent-prompt-shipped-prompts-are-valid` fails on a shipped prompt that
  names an unknown placeholder or lacks its `<!-- description -->` line. Tests:
  `rata-test-agent-prompt-*`, with agent-shell stubbed; nothing starts an agent.
- `init-agent-review.el` — an interactive multi-file diff and review hub for agent worktrees (review hub in
  `plans/ai-agent-roadmap.md`). `SPC a i r` or `r` on a row in `*Agents*` opens a dedicated review cockpit
  `*Agent Review: <branch>*` for `base...HEAD`. Derives from `magit-diff-mode` to inherit Magit's diff
  navigation, syntax highlighting, hunk jumping, folding (`TAB`), and Ediff (`e` via `magit-ediff-dwim`),
  while prepending custom sections for worktree metadata and pending review directives. Staging directives
  (`c` to add, `d` to delete) is completely in-memory (buffer-local) and non-destructive. `s` / `C-c C-c`
  formats directives into a Markdown review prompt and dispatches them to the worktree's `agent-shell` (or
  enqueues via `agent-shell-prompt-queue` when busy). `a` jumps to the shell; `f` finishes and cleans up the
  worktree via `rata-agent-worktree-finish-at`. Shackle routes review buffers with `:same t :select t`.
  Tests: `rata-test-agent-review-*` in `tests/run-tests.el`.
- `init-elfeed-hn.el` — Hacker News **and Lobsters** inside elfeed's own entry buffer
  (plan `plans/hackernews-reader.md`). Owns no package. One function on
  `elfeed-show-update-hook`
  (added in `with-eval-after-load 'elfeed-show`, because elfeed's `defvar` of that hook
  carries its own two functions and an earlier `add-hook` would drop them) replaces such an
  entry's useless content — the word "Comments", or hnrss's URL list — with three sections:
  the story, a readable copy of the article (`eww-readable-dom`) or the post text, and the
  whole thread in one request. An entry belongs to a site only if its content has
  the shape that site's feed writes or its link is an item URL (`rata-elfeed-hn-item`, pure,
  returns a `(SOURCE . ID)` cons),
  so a blog post linking a discussion is left alone, and every other entry is
  byte-identical. **The two sites are one row each in `rata-elfeed-hn--sources`** and
  nothing after that table mentions either: a row carries the detection regexps, the
  endpoint, the function turning that site's reply into the shared thread plist, and the
  permalink shapes. Only the two `:thread` functions differ in substance — Algolia sends a
  nested tree, Lobsters sends the comments flat in reading order with a `depth` each, so
  `rata-elfeed-hn--lobsters-tree` rebuilds the nesting (a depth that jumps by more than one
  is clamped rather than dropping the comment and its replies) and
  `rata-elfeed-hn--count-replies` fills in the counts folding reads. Ids are a number on HN
  and a base-36 short id on Lobsters, so the thread cache is an `equal` table and
  `SPC a r h` takes a URL from either site but reads bare digits as HN only. The file keeps
  the `hn` name it was born with; Lobsters was added 2026-10-20 and renaming 900 lines and
  their tests was judged churn. Four things are load-bearing. **`rata-net-retrieve` (`init-net.el`) is
  the only network call**, through curl because url.el does not fall back from an
  unrouted IPv6 address, so articles timed out; the article's images go the same way,
  through `rata-net-with-shr-images`. It always answers from a timer with a result plist,
  never a signal; the harness overrides it to fail, and tests use `rata-test-hn--with-net`
  with fixtures under `tests/fixtures/hn/`.  The fetching used to live here and moved to
  `init-net.el` when plain elfeed entries turned out to need it too; the old variable
  names are obsolete aliases. **Replies are guarded** (`rata-elfeed-hn--guard`): drawn only if the
  buffer still shows the same thing under the same `rata-elfeed-hn--generation`, which every
  redraw bumps. **Sections are found by the `rata-elfeed-hn-section` text property** and
  replaced whole, so the article and the thread draw in whichever order they arrive.
  **Comment text goes through `shr` only** — never Org, never `read`. Keys live in
  `rata-elfeed-hn-thread-mode`, a minor mode the drawing switches on and off (the entry
  buffer is reused for every entry): `za zc zo zM zR` fold replies (invisibility overlays
  computed from `rata-elfeed-hn-depth`), `zj zk zu` move by depth, `, c` refetch, `, o`
  article, `, O` thread in the browser, `, y` permalink; elfeed's `]]` `[[` `TAB` are left
  alone. `browse-url` routes an item URL from either site to a buffer of its own,
  `*HN <id>*` or `*Lobsters <id>*` (`rata-elfeed-hn-open-item`, also `SPC a r h`).
  Threads over `rata-elfeed-hn-fold-threshold` open folded.
  **It needs elfeed's `main` branch** (`:branch "main"` in `init-elfeed.el`): upstream froze
  `master` at 2026-02-18 and only `main` has `elfeed-show-update-hook`. Without it the
  module raises a `display-warning` at `elfeed-show` load rather than binding a hook
  nothing runs. Tests:
  `rata-test-hn-*`, through the real `elfeed-show-entry` over an in-memory `elfeed-db`,
  for both sites — `rata-test-hn-lobsters-*` parse a thread captured from the live API
  (`tests/fixtures/hn/lobsters-sqdhu7.json`) and render it end to end.
- `init-mail.el` — email under `SPC a e`: mu4e reading a Maildir that `mbsync` fills from
  Proton Mail Bridge, `smtpmail` sending through Bridge's SMTP port. Three things
  are structural. **mu4e is not an elpaca package**: its elisp is version-locked to the `mu`
  binary, so `rata-mail-mu4e-dir` finds it beside the binary (Homebrew's Cellar here,
  `/usr/share/emacs/site-lisp/mu4e` on Arch) and the `use-package` block is skipped when it
  is absent — the leader keys bind `rata-mail*` wrappers, never mu4e symbols, so they are
  live and honest on a host without mu. **Everything per-machine is a checklist entry, not
  a default**: `rata-mail-address` is nil in git and set in `local.el`; the Bridge
  password is two `~/.authinfo.gpg` lines (ports 1143 and 1025) that `smtpmail` reads via
  auth-source and mbsync reads through its `PassCmd`, one secret in one place;
  `~/.mbsyncrc` is `cp mbsyncrc.example ~/.mbsyncrc`, and
  `rata-test-mail-mbsyncrc-example-matches-module` keeps the template's channel, host,
  port and the two Proton exclusions in step with the module. `SPC a e d`
  (`rata-mail-doctor`) reports each piece as present or missing, and every command it prints is
  derived from the host (`rata-mail-bridge-command`): on Arch `protonmail-bridge` on PATH is a Qt
  launcher that hangs on `--cli`, so the Go binary under `/usr/lib/protonmail/bridge/` is named
  instead; Bridge 3.x writes no `cert.pem` until `cert export`. **Proton's traps are
  settings, not lore**: Bridge files sent mail itself (`mu4e-sent-messages-behavior`
  `delete`), "All Mail" and "Labels/*" are the same messages again (excluded in the
  template), mbsync renames on move (`mu4e-change-filenames-when-moving`), and the cert
  is self-signed (`gnutls-trustfiles`, so NSM never prompts on send). Bridge needs a paid
  plan and gnome-keyring; `rata-mail-update` probes its port and names the start command
  rather than letting mbsync fail in the update buffer. Nothing in `tests/` contacts
  Bridge or mu.
- `init-jira.el` — `jira.el` issue browser under `SPC J`. A second *view* onto work tasks, not a
  sync: nothing writes into the org-roam tree (one-way sync only). Two
  things are deliberate. `jira-username`/`jira-token` are left unset, which is what makes
  `jira.el` fall back to `auth-source`; and `rata-jira-base-url` defaults to nil and is set in
  the gitignored `local.el`, because the instance hostname is corporate identity on a public
  remote. **The default query is narrowed to open work:** `rata-jira-excluded-statuses`
  reaches jira.el as a `--jql=` argument, injected by a `:filter-return` advice on
  `jira-issues--transient-default-value`, because `--status=` is a single equality and the
  transient has no negation argument. It composes rather than replaces, so
  `--myself` and `jira-issues-default-type` still come from upstream, and `C-x C-k` in the
  query menu returns to it. A status name the instance does not carry makes Jira reject the
  *whole* query with a 400, so the symptom is an empty list rather than an unfiltered one;
  `rata-test-jira-default-query-reaches-the-transient` asserts the argument the list actually
  runs with, because `advice-add` on a renamed private function succeeds silently.
  **Evil stays live in the three Jira buffers, and jira.el's own keys are mirrored
  under the local leader `,`** (on operator instruction). Upstream does not support evil and its keymaps live in `tabulated-list-mode`
  / `magit-section-mode` children, which evil's normal state shadows; emacs state fixes that
  but costs `j`/`k`, `/` and the `SPC` leader inside the buffer. Three things make the
  mirror cheap enough to keep: it is built with `lookup-key` out of jira.el's own mode maps
  (`rata-jira--mirror-args`) rather than by naming commands, because most of upstream's
  bindings are anonymous closures — the same technique `init-evil.el` uses for dashboard; it
  covers only jira.el's own keys, since evil-collection already supplies `j`/`k`, `q`, `g r`
  and tablist marking; and `rata-test-jira-mirrored-keys-exist-upstream` turns an upstream
  rename into a failing test instead of a silently dead key. `RET` is the one key bound
  outside the leader map. Do **not** put any of this in the `use-package` `:config`: the
  feature `jira` is never loaded here (elpaca's autoloads send `jira-issues` to
  `jira-issues.el`, and nothing requires the `jira` umbrella), so a `:config` body never runs
  at all — that is how the earlier `evil-set-initial-state` call stayed dead from the day it
  was written until 2026-09-08, leaving every documented key shadowed. See
  `rata-test-jira-buffers-keep-evil-and-mirror-keys`.
  **Sprint membership is the one write this module adds on its own** (`, m`). The
  team board is a Scrum board with a single never-closed sprint run as a kanban board, so
  "onto the board" means "into the active sprint", and jira.el only *reads* the Sprint
  field. The commands call the Agile REST API (`/rest/agile/1.0/`) through
  `jira-api-call` by handing it a full URL — `jira-api--url` passes through anything that
  already starts with the base URL — so auth, error logging and host switching are
  upstream's, and `rata-test-jira-agile-url-passes-through-jira-api` pins that assumption.
  The active sprint is always the default and always labelled, in the prompt and in the
  confirmation. The board is `rata-jira-board-id` in `local.el`, else asked once per
  session. Calls are synchronous and chunked at the API's 50-issue cap
  (`rata-jira-move-payloads`); every helper that shapes a request or a label is pure and
  tested.
  **The list shows and groups by sprint**: a `:rata-sprint` column pushed onto
  `jira-issues-fields`, and Emacs 30's `tabulated-list-groups` set from
  `jira-issues-mode-hook` to one heading per open sprint plus Backlog (`, m g` toggles;
  `rata-jira-group-by-sprint` is the default). Membership is "has a sprint that is not
  closed" (`rata-jira-current-sprint`), because the field carries the whole sprint
  history; `rata-jira-sprint-info` reads both the object form and the older Server/DC
  Java-toString form. Two upstream gaps are patched by advice rather than forks: jira.el
  formats a custom column's `(custom "Sprint")` parent with `%s` into the `fields`
  request, so no custom column ever arrives — `jira-table-field-parent` now
  resolves it through `jira-fields`; and on Server/DC the `field` endpoint has `id` but no
  `key`, so jira.el's `(NAME . key)` map is all nils — `jira-api-get-fields` is overridden
  to fall back to `id` (reviving the detail view's Sprint line), and
  `jira-issues--api-get-issues` fetches the field list synchronously while it cannot
  resolve anything, so the first search of a session gets it too. tablist predates grouped tables: `tablist-sort`, `tablist-put-mark` and
  `tablist-filter-eval` each get a guard that applies only while `tabulated-list-groups`
  is non-nil. `rata-test-jira-issues-list-groups-by-sprint` prints a fixture list through
  the real mode and drives all three.
  **Issues can be imported into `work_tasks.org`, one way and append-only**. `, i` in the list or detail buffer appends the
  marked issues under `* Tasks` as `** TODO <summary> :work:jira:` headings whose
  `:JIRA:` property is the identity; an issue the file already carries is skipped, no
  existing heading is ever rewritten, nothing is sent to Jira, and there is no timer.
  Only key, summary, link and a CREATED stamp are copied, because anything else would go
  stale. The `Org` column (`:rata-org`, formatted from the key alone) marks issues the
  file already has, read from disk and cached on mtime+size; `SPC J l` sets the property
  on a hand-written heading so its ticket stops being offered. The kanban block is
  refreshed after an import. All text shaping is pure (`rata-jira-org-entry`,
  `rata-jira-org-keys-in-string`) and `rata-test-jira-import-appends-new-issues-only`
  compares the file after an import byte-for-byte against a fixture; nothing in `tests/`
  touches `~/workspace/second-brain/`.
- `init-org.el` — org-agenda with org-super-agenda, org-roam, org-transclusion. Owns the
  org-roam capture templates, including `blog-post` (key `b`) — whose `:blog:` filetag and
  non-empty `:export_file_name:` are a contract with `init-blog.el` and with the
  `(:name "Blog Posts" :tag "blog")` org-super-agenda group in this same file. Hugo export
  itself lives in `init-blog.el`.
  **Task files are kept in state order** (`SPC o s`, `rata-org-sort-tasks`): open states in
  `#+SEQ_TODO` order first, done states last with the newest `CLOSED` first, stable so hand
  order inside the open block survives; `org-log-done` is `time` so finished tasks carry
  the stamp that order depends on. `rata-org-order-task-on-state-change` on
  `org-after-todo-state-change-hook` moves a task across the open/finished boundary when
  its done-ness changes, in `hastodo` files only and never for a change inside the open
  block. It moves with `org-move-subtree-down`, which reinstalls markers, so an agenda
  line's marker follows the entry. Tests drive `org-todo` for real in a temp buffer.
  **The org-roam buffer hands `n 0 - ^` back to evil**: magit-section's
  per-section `keymap` text property outranks evil's maps, so `n` after `/` moved to the
  next section. `rata-org-roam-evil-unshadowed-keys` rebinds them in `org-roam-mode-map` as
  `menu-item`s whose `:filter` yields nil outside emacs state;
  `rata-test-org-roam-section-keys-defer-to-evil` replays `/foo RET n` on a real section.
- `init-blog.el` — org-roam → Hugo export via `ox-hugo` under `SPC o b`. Posts are org-roam
  nodes in the flat roam root identified by the `rata-blog-tag` (`:blog:`) filetag, not by
  directory — the same design as `init-present.el`, and `rata-blog-files`,
  `rata-blog-add-header` and `rata-blog-export-all` deliberately mirror
  `rata-reveal-deck-files` / `-add-header` / `-export-all` rather than inventing a second
  idiom. Three things are load-bearing. **The tag has to be applied as well as queried:**
  before this module the agenda's "Blog Posts" group and nothing else knew the name
  `blog`, so it matched nothing and rendered as absence.
  `rata-test-blog-tag-matches-agenda-group` and
  `rata-test-blog-capture-template-tags-and-names` now bind both ends. **`org-hugo-base-dir` is set from `rata-hugo-dir`**, so a post that omits
  `#+hugo_base_dir:` still lands in the right site while one that sets it still wins —
  before, path resolution rode entirely on a per-file keyword that two different templates
  spelled differently. **Preview liveness is `process-live-p`, never the buffer:** hugo
  exits on a config error and leaves `*hugo-server*` behind, so the old buffer check made
  `SPC o b p` browse a dead port, and the browser now opens from a process filter watching
  for hugo's "Web Server is available" line rather than a fixed two-second delay.
  `rata-blog-status` (`SPC o b s`) reports every post's target markdown as `exported` /
  `stale` / `never` — the count nobody was computing by hand. `rata-blog--parse-targets` is
  pure (string in, paths out) so the whole path convention is testable in batch without
  touching `~/workspace/second-brain/`.
- `init-dialogic.el` — dialogic formatting for blog posts under `SPC o b d`: a simulated
  side-character conversation embedded in an otherwise ordinary article (the operator's own
  definition lives in the `blog post writing tips` org-roam node). Phase 1 is authoring and
  export only — **no LLM anywhere in the module**, so the workflow survives Ollama being
  down; generated turns are a later, additive phase, and the cast
  (`rata-dialogic-characters`) is hand-authored on purpose because it is a voice decision.
  Source shape is a `#+begin_dialogue` special block holding a `- Speaker :: text`
  description list. Export is a **parse-tree** filter, not a string filter: ox-hugo already
  supplies the `<div class="dialogue">` wrapper for any unknown special block, but
  `org-blackfriday-item` renders a non-nested description list in Blackfriday syntax
  (`Term\n: description`) and this site renders with goldmark, which has no definition-list
  extension — those turns would reach the page as literal `Skeptic : ...` text. Rewriting the
  tree instead of the exported string keeps inline org markup inside a turn (`~code~`, links)
  going through the normal transcoders. Each generated paragraph carries `:post-blank 1`;
  without it Markdown reads the whole exchange as one paragraph and every speaker lands in
  the same `<p>`. `rata-dialogic-audit` (`SPC o b d a`) reports blocks and turns per heading
  over prose word counts with blocks excluded, because the failure mode of this style is
  overuse. The `.dialogue` / `.dialogue-who` CSS lives in the Hugo site at
  `~/workspace/second-brain/hugo/static/css/custom.css` (written 2026-08-31 with operator
  approval; it shadows the risotto module's placeholder, which `layouts/partials/head.html`
  already links). That path is off-limits autonomously — the module still cannot restyle its
  own output without asking, and the per-speaker `--me` / `--skeptic` / `--newcomer` classes
  are a contract with `rata-dialogic-characters` that nothing checks. 
- `init-present.el` — reveal.js slide export via `org-re-reveal` under `SPC o p`. Decks are org-roam nodes in the flat roam root, identified by the `rata-reveal-deck-tag` (`:presentation:`) filetag rather than by directory. New decks come from the `presentation` org-roam capture template in `init-org.el` (key `r`) rather than a bespoke command; `rata-reveal-add-header` converts an existing note in place, mirroring `rata-toggle-hastodo-filetag`. `rata-reveal-export-all` finds them with an `org-roam-db-query` mirroring `rata-org-roam-agenda-files` in `init-org.el`. HTML output is redirected to `rata-reveal-export-dir` (outside org-roam) by shadowing `org-export-output-file-name`'s PUB-DIR argument, so no generated file lands in the note tree. Two `ox-html` advices make export non-interactive in this config: one suppresses `set-auto-mode` in `org-html-final-function` (it activates `mhtml-mode`, whose submodes trigger treesit-auto), the other binds `treesit-auto-install` to nil around `org-html-fontify-code` (src-block fontification otherwise prompts to install a missing grammar mid-export). Keybindings sit at top level, not in the deferred `use-package :config`, because `:after (ox general)` would leave them dead until the first manual export. reveal.js assets come from a CDN by default; `rata-reveal-install-local` clones a local copy and `rata-reveal-toggle-root` switches between them for offline presenting. Reuses the `simple-httpd` recipe declared in `init-org.el` to serve decks over HTTP.

**Error handling:** `rata-load-module` wraps each require in `condition-case`. Failed modules are logged to `rata--failed-modules` and reported in the `*init-errors*` buffer at startup. With `--debug-init`, errors propagate for full backtraces. Alternatively, use `when (file-exists-p ...)` for optional file loading and provide fallbacks for external dependencies.

## Code Style Guidelines

### File Structure
- **Mandatory:** All `.el` files must start with `;;; -*- lexical-binding: t; -*-`
- Use modular design in `lisp/` directory
- Each module should `(provide 'init-module-name)` at end
- Main `init.el` loads modules via `(rata-load-module 'init-module-name)`

### Package Management
- **Mandatory**: Use `use-package` for all external packages
- Always include `:ensure t` for automatic installation
- Use `:defer t` or implied deferral (`:bind`, `:hook`, `:commands`) unless startup-critical
- Structure:
  - `:init` — settings required *before* the package loads (pre-load)
  - `:config` — settings required *after* the package loads (post-load)
  - `:custom` — user options (variables defined with `defcustom`)

### Keybinding Conventions
- **Global Leader**: `SPC` (Space)
- **Local Leader**: `,` (Comma)
- Use `general.el` with the `rata-leader` definer pattern
- Follow Spacemacs mnemonics: `SPC b` buffers, `SPC f` files, `SPC g` git, `SPC s` search, `SPC w` windows, `SPC o` org, `SPC l` layouts, `SPC L` LSP
- Always include `:which-key` descriptions
- **Global leader keys go at top level in `(with-eval-after-load 'general …)`, never inside a
  deferred `use-package`'s `:config`.** `:config` runs when the *package* loads, not when the
  module loads, so a leader key written there does not exist until something happens to pull
  the package in — and for a package reached only through its own keybinding, that is never.
  `:commands` autoloads make the command callable from `M-x`; they do nothing for the key.
  This cost `SPC p f` entirely and left 86 other leader keys dead at startup — see note below.
  The one exception is a binding scoped with `:keymaps` to a mode whose activation loads the
  package anyway (the local-leader `,`/`m`-prefix bindings in the `init-<lang>.el` files).
- Regression check: `rata-test-keybindings-live-after-init` in `tests/run-tests.el` resolves a
  curated set of keys against a fully initialised Emacs. Add a key there when you add an
  entry point you would notice being dead.
- **The same trap one level down: `:config` is only as live as the feature it names.** It
  compiles to `(with-eval-after-load '<name> ...)`, and for a multi-file package the umbrella
  feature is often never loaded — the `;;;###autoload` cookies sit on the commands in the
  sub-files, and use-package's `:commands` stub is skipped when elpaca's own autoloads already
  fbound them. `use-package jira`'s `:config` had never run once for exactly that reason,
  leaving every jira.el key shadowed by evil. `(symbol-function 'the-command)` after a full
  init tells you which file the key really loads. Anything consulted by *someone else* later —
  `evil-set-initial-state`, `auto-mode-alist`, `shackle-rules`, leader keys — belongs at top
  level; only the package's own runtime state belongs in `:config`. 

```elisp
(general-create-definer rata-leader
                        :prefix "SPC")

;; Global leader keys — top level, so they exist from startup.
(with-eval-after-load 'general
  (rata-leader
    :states '(normal visual)
    "x"  '(:ignore t :which-key "group name")
    "xx" '(some-command :which-key "description")))
```

### Naming Conventions
- Modules: `init-{category}.el` (e.g., `init-evil.el`, `init-ui.el`)
- Functions: `rata-{purpose}` or descriptive names
- Variables: `rata-{purpose}` for config-specific variables

### Import/Require Patterns
- Core modules loaded in `init.el` via `(rata-load-module 'init-category)`
- Package dependencies handled within `use-package` blocks
- Use `eval-when-compile` for compile-time *declarations* — `(defvar some-var)` stubs — and
  `declare-function` for functions owned by a package that loads later. **Never `require` a
  package there.** `eval-when-compile` is plain `progn` in interpreted code, and the modules
  in `lisp/` are loaded as source, so a "compile-time" require runs on every startup; requiring
  org that early pulls Emacs's built-in Org before elpaca activates the newer one and every org
  package then warns about a version mismatch. `lisp/init-present.el` is the model. `just batch-strict` fails on the resulting startup warnings.

### UI/UX Principles
- Minimalist: Disable toolbars, scrollbars, menu bars by default
- Modern: Prefer Vertico/Corfu over Helm/Ivy, built-in features over external
- Vim-first: Evil mode with Spacemacs-style leader keys

### Performance Guidelines
- Set `gc-cons-threshold` to `most-positive-fixnum` during init
- Reset to reasonable value (`(* 2 1024 1024)`) after startup
- Use lazy loading (`:defer t`) wherever possible
- Native compilation support preferred

### Documentation
- Use `:which-key` descriptions for all keybindings
- Comment complex logic or non-obvious configurations

## Adding New Modules
1. Create `lisp/init-{category}.el` with lexical-binding header
2. Follow `use-package` patterns with proper deferral
3. Add `(provide 'init-{category})` at the end
4. Add `(rata-load-module 'init-{category})` to `init.el` in the load order section
5. Add relevant keybindings to existing groups or create new ones

## Evil Mode Integration
- Set `evil-want-keybinding nil` before loading evil
- Use `evil-collection` for comprehensive Vim bindings
- Configure `evil-want-C-u-scroll t` for Vim-like scrolling
- Define keys for multiple states: `'(normal visual insert emacs)`

## Testing Your Changes
1. Load config: `emacs --init-directory ~/workspace/Ratatoskr-emacs`
2. Check for errors: `M-x toggle-debug-on-error`
3. Reload config: `SPC qr` (reload init.el binding)
4. Test keybindings with `which-key`

## Common Patterns

### Package with Keybindings
```elisp
(use-package example-package
  :defer t
  :general
  (rata-leader
    "e" '(:ignore t :which-key "example")
    "et" '(example-function :which-key "test"))
  :config
  (example-mode 1))
```

### Optional Feature
```elisp
(when (featurep 'some-feature)
  (use-package some-package
    :config
    (some-setup)))
```

### Custom Variable
```elisp
(setq rata-custom-setting t)
(use-package package
  :custom
  (package-variable rata-custom-setting))
```

<!-- BEGIN BEADS CODEX SETUP: generated by bd setup codex -->
## Beads Issue Tracker

Use Beads (`bd`) for durable task tracking in repositories that include it. Use the `beads` skill at `.agents/skills/beads/SKILL.md` (project install) or `~/.agents/skills/beads/SKILL.md` (global install) for Beads workflow guidance, then use the `bd` CLI for issue operations.

### Quick Reference

```bash
bd ready                # Find available work
bd show <id>            # View issue details
bd update <id> --claim  # Claim work
bd close <id>           # Complete work
bd prime                # Refresh Beads context
```

### Rules

- Use `bd` for all task tracking; do not create markdown TODO lists.
- Run `bd prime` when Beads context is missing or stale. Codex 0.129.0+ can load Beads context automatically through native hooks; use `/hooks` to inspect or toggle them.
- Keep persistent project memory in Beads via `bd remember`; do not create ad hoc memory files.

**Architecture in one line:** issues live in a local Dolt DB; sync uses `refs/dolt/data` on your git remote; `.beads/issues.jsonl` is a passive export. See https://github.com/gastownhall/beads/blob/main/docs/core-concepts/sync-concepts.md for details and anti-patterns.
<!-- END BEADS CODEX SETUP -->

### Repository Policy for Beads Workflows

The generated Beads guidance above does not override user, repository, or
orchestrator instructions. Keep this policy outside the generated block so
refreshing the integration preserves it.

- **Conservative (default) / Minimal**: Do not commit, push, or run Dolt remote
  sync unless explicitly authorized. Report status and proposed commands at handoff.
- **Team-maintainer**: Commit/sync/push at session close is allowed only when
  the repository explicitly opts in. Current user instructions still take precedence.

Before handing off Beads implementation work:

1. File follow-up issues for remaining work and update task status; close only
   work that is complete.
2. Run the required quality gates when code changed.
3. Check `git status` and follow the active profile's commit/sync/push authority.
4. Report changed files, validation, issue status, and any blocked operation.
   If a required sync or push fails, stop that operation and report its exact
   command and error.
