# Plan — AI agent roadmap (consolidated)

> 2026-12-04: The Claude checklist loop and its CLI/ACP backends were removed.
> References to loop modules and loop test commands below are historical and no
> longer apply. Beads task selection through the prompt library is tracked in
> `emacs-i9m`. Interactive agent and engineering-team functionality remains.

Status: **required roadmap complete; epic emacs-7xk closed** (verified 2026-11-19).

MCP scope revised 2026-12-04 by the operator: only the owned Emacs MCP remains
in this repository. Time/Org-roam servers and export/toggle commands were removed;
standalone MCPs belong in c-stack. The owned stdio bridge replaces mcp-server-lib.
The historical MCP phases below describe the earlier design, not current setup.
See [current migration instructions](../packages/MIGRATION.md).

Replaces four earlier plans, deleted 2026-10-15: `ai-agent-powerhouse.md` (round 1,
labels `A`–`D`), `agent-powerhouse-herdr.md` (round 2, labels `H1`–`H8`), `ai-agent-pillars.md`
(Pillars I–III) and `mcp-servers.md` (MCP client plumbing). Only the first and third were
committed; their longer design notes are still in git history. **This file is the progress record.** Old labels (`B8`,
`H3`, `P3` …) are kept in brackets so commit messages and conversation still resolve.

Done predecessor: `plans/ai-control-center.md` (Phases 1–6, the `*Agents*` panel).

---


## Beads tracking (2026-11-11)

Epic: `emacs-7xk`. Use `bd show <id>` for scope, evidence and acceptance criteria,
and `bd ready` for work whose prerequisites are satisfied. Beads tracks execution;
the original phase text below remains the design reference. Closed issues record
existing implementation, not a claim that live GUI/service behavior was tested.

| Plan item | Beads issue | Status |
|---|---|---|
| Context senders and error feedback | `emacs-7xk.1` | closed |
| Public agent and worktree lifecycle hooks | `emacs-7xk.2` | closed |
| Stalled agent state and attention timer | `emacs-7xk.3` | closed |
| Per-turn snapshots and diff review | `emacs-7xk.4` | closed |
| Handoff, queued follow-ups and broadcast | `emacs-7xk.5` | closed |
| Session history, restore and recently closed agents | `emacs-7xk.6` | closed |
| Start worktree agents from Org/Jira task specifications | `emacs-7xk.7` | closed |
| Opt-in repository dev logs and troubleshooting capture | `emacs-7xk.8` | closed |
| Isolate loop shells before enabling the MCP registry | `emacs-7xk.9` | closed |
| Build org-roam MCP configuration and pure server specs | `emacs-7xk.10` | closed |
| Register org-roam MCP lazily with graceful executable probing | `emacs-7xk.11` | closed |
| Add MCP export, status cockpit, toggles and documentation | `emacs-7xk.12` | closed |
| Spike the Emacs MCP transport and expose scoped read tools | `emacs-7xk.13` | closed |
| Expose lead-scoped agent list, read and wait MCP tools | `emacs-7xk.14` | closed |
| Add confirmed and capped helper spawn/send MCP tools | `emacs-7xk.15` | closed |
| Nest helper agents under their lead in the control center | `emacs-7xk.16` | closed |
| Verify host setup and live interactive-only MCP access | `emacs-7xk.17` | closed |

Current evidence 2026-11-19: .1–.17 and followups .18–.22 are closed.
Required guarded lint, compile and full tests pass, as do strict startup,
both loop suites, fake-ACP helper integration and installed-library MCP dispatch
against fixture buffers. The operator confirmed live time, Org-roam and Emacs
tools, project read boundaries, helper confirmation, worktrees, panel nesting,
default permissions, owned messaging, draft preservation and unrelated-lead refusal.
Live loop execution and advanced GUI permission/cross-layout cases were not
independently exercised; fixture coverage remains the evidence for those cases.
Standalone export was optional and not requested. Private data and live model
calls were exercised only by the operator, never by automated verification.
The Parked table stays unscheduled. Check current keybindings rather than older
audit notes; `SPC a i s o` now starts Codex.

Verification commands in the original text that name `just are-verify` and
`.are/` refer to removed infrastructure. Use current `AGENTS.md` and `just test`;
loop changes also require the dedicated CLI/ACP fixture suites. This import
passed `just lint`; `just test` stopped in compilation because sandboxed Snap
Emacs cannot start (`cap_dac_override` unavailable). No live agent, external
service or private-data checks were performed during reconciliation.

## Goal & Strategic Vision (The Three Pillars)

Transform **Ratatoskr-emacs** into a world-class AI agent powerhouse by bridging deep
Emacs ergonomics (Magit, Ediff, Projectile, Tree-sitter, Org-roam) with autonomous agent
mechanics (Agent-Shell ACP, Agent-Center overview, Worktree isolation, Claude-Loop) and
the operator's personal knowledge base (`~/workspace/second-brain/org-roam/`).

```
                     +---------------------------------------+
                     |        Ratatoskr-emacs AI Core        |
                     +---------------------------------------+
                                         |
     +-----------------------------------+-----------------------------------+
     |                                   |                                   |
     v                                   v                                   v
+------------------------+  +------------------------+  +------------------------+
|       PILLAR I:        |  |       PILLAR II:       |  |      PILLAR III:       |
|    Advanced Coding     |  |   AI-Powered Second    |  |    Synergistic Code    |
|    Agent Workflows     |  |      Brain & PKM       |  |   ↔ Second Brain Hub   |
+------------------------+  +------------------------+  +------------------------+
| * Multi-file Diff &    |  | * Org-Roam MCP Bridge  |  | * Auto-Capture Dev-Log |
|   Review Hub (Magit/   |  |   (uvx org-roam-mcp)   |  |   & ADRs on Finish     |
|   Ediff / Directives)  |  | * Second Brain Context |  | * Spec-Driven Agent    |
| * Handoff, Follow-ups  |  |   Prompt Injection     |  |   Spawning from Roam   |
|   & Broadcast          |  |   ({{notes}})          |  | * Troubleshooting      |
| * Per-Turn Diff & Snap |  | * MCP Registry &       |  |   Knowledge Harvest    |
| * Stalled State Alert  |  |   Status Cockpit       |  |   (SPC a i s T)        |
+------------------------+  +------------------------+  +------------------------+
```

1. **Pillar I: Advanced Coding Agent Workflows** — Bring the best UX features from Cursor
   (multi-file diff review, directives), Windsurf (proactive context, error feedback), and
   Roo Code (ACP tooling, permissions) into Emacs: Phases 1, 3, 4, 5, 6, 10.
2. **Pillar II: AI-Powered Second Brain & PKM** — Transform `org-roam` from a passive note
   repository into an active cognitive partner, backed by a dedicated MCP bridge and context
   injection: Phase 9.
3. **Pillar III: The Synergistic Bridge (Code ↔ Second Brain)** — Connect engineering
   execution with long-term memory: auto-capturing Architecture Decision Records (ADRs) and
   dev-logs when agent worktrees finish, spawning agents directly from Org-roam/Jira task
   specifications, and harvesting troubleshooting solutions into the knowledge base: Phases 7, 8.

---

## How to run this plan

In interactive Claude Code, in this repo:

```text
/goal Implement plans/ai-agent-roadmap.md phase by phase, following its "Rules for each phase". Done when `grep -E '^## Phase' plans/ai-agent-roadmap.md | grep -vcE '\[(done|blocked: .*)\]$'` prints 0, every [done] phase has a verification line under its heading, and the last message reports PASS/FAIL/NOT TESTED per area. Stop after 15 tries.
```

### Rules for each phase

1. Work on the first `## Phase N` heading with no `[done]` / `[blocked: …]` marker, and
   only that one. Re-read its *Decisions* first: a phase with an open decision is marked
   `[blocked: decision needed — …]` rather than guessed.
2. Write ERT tests in `tests/run-tests.el` first and see them fail. Tests run on synthetic
   events, fixture buffers and temp repos (`GIT_CONFIG_GLOBAL=/dev/null`). Nothing in
   `tests/` starts an agent, contacts an MCP client or LLM, or touches
   `~/workspace/second-brain/` or `~/.authinfo.gpg`.
3. Verify with `just test` (lint, compile, batch, ert, work-agenda). Phases touching
   `init-claude-loop*.el` or ACP plumbing also run `just test-claude-loop` /
   `just test-claude-loop-acp`. (The old plans' `just are-verify` / `are-context` were
   removed in 0f5f077.) Never weaken, skip or delete a test to get green.
4. On pass: append ` [done]` to the heading and one line under it — date, commands run,
   PASS / FAIL / NOT TESTED per area. Live agent / GUI behaviour is NOT TESTED unless the
   operator confirms it.
5. Never commit autonomously.

### Standing conventions (from all three plans, still binding)

- Global leader keys at top level in `(with-eval-after-load 'general …)`, never in a
  deferred `:config` (FAIL-0009). New entry points go into
  `rata-test-keybindings-live-after-init`.
- agent-shell keys live under **`SPC a i s`** (the old plans' `SPC a i c …` keys moved
  there in d5a714d). Panel keys go through `evil-define-key*`.
- agent-shell is never required at load (L-052): `featurep` + `declare-function`, and
  un-autoloaded upstream commands go under `:commands` in `init-llm.el`.
- Callbacks from agent-shell events only record and schedule; work happens in the
  debounced render path (the trampoline discipline).
- **The claude-loop gets none of this.** Nothing here may widen what a loop agent can do;
  anything that registers tools or hooks is checked to be absent from loop shells.
  Touching `init-claude-loop*.el` is CRITICAL and needs approval per change.
- Prompts built from context are **inserted, not submitted** (C12's decision), unless a
  phase records an explicit operator decision otherwise.
- External binaries (`uvx`, `ollama`, grammars …) missing → that feature is disabled with
  one warning; startup never breaks.

---

## What is already done

| Old label(s) | Feature | Where | Commit |
|---|---|---|---|
| control-center 1–4 | `*Agents*` panel, states, `SPC a i o` / `SPC a i n`, mode-line counts | `init-agent-center.el` | d887006 |
| A2 / control-center 6 | Activity line under each row | `init-agent-center.el` | 9a22468 |
| B6 | One worktree + layout per task, `SPC a i s w` / `W`, panel `C` / `X` | `init-agent-worktree.el` | 2499049 |
| C12 | Prompt library, `SPC a i s P` | `init-agent-prompts.el` | 881631d |
| Pillars Phase 2 · H4 (branch half) · B7 (partly) | Review hub over `base...HEAD`, directives sent back to the shell, `SPC a i r` / panel `r` | `init-agent-review.el` | 4995882 |
| H1 · A1 · control-center 5 | Answer permission prompts from the panel: `a` allow, `A` always, `d` deny | `init-agent-center.el` | 26cbb3e |
| C11 (partly) | Model / mode / fork / compose under the shell's local leader `,` | `init-llm.el` | 781d3ec |
| Agent permissions | Whitelist/blacklist policies, safety precedence, dry-run, ACP responder | `init-agent-permissions.el` | c192497 |

**Operator decision 2026-10-15 (H1): `A` (allow always) stays in the panel**, although
the herdr plan had proposed leaving it out because upstream persists it as a durable
Claude settings rule. The claude-loop's responder still never sends it. H1's "several pending
requests → answer the oldest, show `?2`" was not part of 26cbb3e; it is not re-planned
unless it shows up in use.

---

## Phase order at a glance

```
1 Context senders & error feedback   (C11 rest, H8, P3-error)    keys, small
2 Event hooks                         (H5)                         needed by 5, 8
3 Stalled state                       (H7, A4)
4 Per-turn diff                       (H4 turn half, B7)
5 Handoff, follow-ups, broadcast      (H6, A5) + {{notes}} (P3)
6 Session history & restore           (H3, B9)
7 Task → agent from org / Jira        (B8, Pillars §9 spec spawning)
8 Second-brain capture                (Pillars P6: dev-log, troubleshooting harvest)
9 MCP plumbing + loop isolation       (mcp-servers.md)   CRITICAL half
10 Emacs as MCP server / orchestration (H2, C10)   design session first
```

---

## Phase 1: Context senders and error feedback [done]

2026-11-17: PASS lint, compile, full `just test` (see emacs-7xk.1 and emacs-by2); GUI/live agents NOT TESTED.

*Merges C11 (rest), H8, and the error-feedback half of Pillars Phase 3.*

| Command | Key |
|---|---|
| `agent-shell-send-screenshot` | `SPC a i s S` |
| `agent-shell-send-clipboard-image` | `SPC a i s i` |
| `agent-shell-insert-shell-command-output` | `SPC a i s !` |
| error at point / last `*compilation*` error → shell | `SPC a i s e` |

- **Check first:** whether `agent-shell-send-dwim` already sends the flycheck error at
  point (`agent-shell-context-sources` includes `error`). Only if it does not, write
  `rata-agent-send-error`: flycheck error at point, else the last error block of
  `*compilation*`, formatted by a pure function with file and line, inserted (not
  submitted) into the project's shell.
- **Check** that `.agent-shell/screenshots/` is kept out of `git status` the way B6 keeps
  worktrees out (`info/exclude`); extend the B6 helper if not.
- Model / mode / fork / compose stay under `,` and are not duplicated.

**Tests.** Pure: the error formatter on a fixture flycheck error and a fixture compilation
buffer. Keys in `rata-test-keybindings-live-after-init`.
**Module.** `init-llm.el` (+ `init-agent-worktree.el` if the exclude helper is reused).

---

## Phase 2: Event hooks [done]

2026-11-17: PASS `just lint`, `just compile`, `just test` (358 main ERT, 4 agenda, 13 Git-hook tests); synthetic transitions, loop exclusion and temporary-repo lifecycle evidence. GUI/live agents NOT TESTED.

*H5.* Lets user code — and Phases 5 and 8 — react to agents without editing modules.

- `rata-agent-state-change-functions` — `(entry old-state new-state)`, run from the
  debounced render path, once per real transition (not per event); a signalling function
  is caught and reported once, never breaks the render.
- `rata-agent-worktree-created-hook` — `(dir branch base)`.
- `rata-agent-worktree-before-finish-functions` — `(dir branch base)`, run **after** the
  refusal checks and the confirmation, **before** `git worktree remove`, so the branch,
  its log and its diff still exist (Phase 8 needs that). A function returning nil does not
  stop the finish; a signal is reported and the finish continues.
- `rata-agent-worktree-finished-hook` — `(dir branch base)`, after removal.
- A commented example in `local.el.example`: a desktop notification on `needs-input`.
  Off by default (operator decision 2026-09-30 still stands).

**Tests.** Synthetic transitions call the hook once per change; an erroring hook leaves the
render intact; worktree hooks fire in order on a temp repo, `before-finish` while the
branch still exists.
**Module.** `init-agent-center.el`, `init-agent-worktree.el`.

---

## Phase 3: `stalled` state [done]

2026-11-17: PASS `just lint`, `just compile`, `just test` (362 main ERT, 4 agenda, 13 Git-hook tests); injected-clock boundaries/recovery, shared timer lifecycle, attention navigation/counts and loop/vterm exclusion. GUI/live agents NOT TESTED.

*H7 (was A4).* A `working` shell with no event for `rata-agent-center-stall-seconds`
(default 180) shows as `stalled`: sorted just below `needs-input`, counted in the mode
line, reached by `SPC a i n` and `]]`. Any event returns it to `working`.

**Design.** Last-event timestamp per entry; one repeating 30 s timer that runs only while
some entry is `working`/`stalled`, re-rendering only when a row crosses the threshold.
`rata-agent-center--next-state` gets a `tick` event with an injected clock.

**Tests.** Pure transitions with an injected clock; timer is cancelled when nothing works.
**Module.** `init-agent-center.el`.

---

## Phase 4: Per-turn diff [done]

2026-11-17: PASS `just lint`, `just compile`, `just test` (366 main ERT, 4 agenda, 13 Git-hook tests), `just test-claude-loop` and `just test-claude-loop-acp`. Temporary repositories prove dirty/clean snapshots, unchanged refs/index/files, turn boundaries and new untracked names; real upstream send function uses a stubbed transport, Magit rendering is exercised in batch. GUI/live agents NOT TESTED.

Timing evidence: upstream emits `input-submitted` inside `agent-shell--send-command` immediately before the ACP request. Snapshot capture therefore uses deferred before-advice on that send boundary, outside event subscribers; deferring capture to rendering would race edits. Failures clear stale snapshots and never stop submission; loop shells are excluded.

*The half of H4 / B7 that the review hub does not cover.* The hub (`r`) shows the whole
branch against its base; this shows **what the agent changed in its last turn**, in any
git checkout, worktree or not.

- On the turn-start event, snapshot the shell's cwd with `git stash create` (a commit
  object; touches no ref, index or working tree; clean tree → `HEAD`), and the list of
  untracked files. Store both on the entry.
- Panel key **`D`** (`d` is now *deny*): `magit-diff-range` from the snapshot to the
  working tree, plus untracked files created since the snapshot listed separately.
- Not a git repo → say so and do nothing.
- Optional: a dim `+12 −3` diffstat in the activity line once the turn ends.

**Tests.** Temp repo: snapshot → edit → range contains exactly the edit; new untracked
file reported; non-repo refused.
**Module.** `init-agent-center.el`.

---

## Phase 5: Handoff, follow-ups, broadcast [done]

2026-11-17: PASS `just lint`, `just compile`, `just test` (372 main ERT, 4 agenda, 13 Git-hook tests). Real upstream queue tested with intercepted insertion; collapsed message/context fixtures, temporary turn-diff repository, marked broadcast and loop refusal covered. GUI/live agents NOT TESTED. Native queue retains its merge and cancellation behavior; generated handoffs/plain broadcasts insert only and a busy shell without an editable prompt requires retry.

*H6 (absorbs A5), plus the `{{notes}}` placeholder from Pillars Phase 3.* You are the
orchestrator; Phase 10 is the automated version.

- New placeholders in the C12 expander: `{{agent-output}}` (the source shell's latest
  agent message), `{{agent-diff}}` (Phase 4's last-turn diff), `{{notes}}` (region, or
  the current Org heading and body, of the buffer you came from).
- Panel `h` → pick a target shell → insert a handoff prompt from `prompts/handoff.md`.
- Panel `f` → read a follow-up → queued until that shell is next `ready`/`done`
  (upstream's prompt queue if it accepts while busy, otherwise ours, drained on the
  Phase 2 transition). Row shows `⏭1`. A shell that dies with a queued item drops it with
  a message.
- Panel `m` marks rows, `B` broadcasts one prompt to all marked shells (inserted;
  `C-u` submits).

**Operator decision 2026-10-15:** a queued follow-up **auto-submits** when the shell
frees up. You typed it and queued it on purpose, which is why this differs from Phase 7's
insert-only rule for generated prompts. The minibuffer prompt for `f` says it will be
sent automatically.
**Tests.** Pure: expansion of the three placeholders; the queue drains exactly once per
transition; dead-shell drop.
**Module.** `init-agent-center.el`, `init-agent-prompts.el`.

---

## Phase 6: Session history and restore [done]

2026-11-17: PASS `just lint`, `just compile`, `just test` (386 main ERT, 4 agenda, 13 Git-hook tests), both loop fixture suites and `just test-agent-team` (31 tests). Saved JSON, deferred startup, native resume/config selection, history/Embark, closed rows, batch isolation, finished-worktree transcript collisions and policy ownership are fixture-tested. GUI/live-agent/external-service checks NOT TESTED.

Implementation decision 2026-11-17: restore uses uppercase `SPC a i s O`; lowercase `o` already starts Codex and is preserved. Upstream transcripts include `session_id`; the public resume API can pin a config through its dynamic preference. Implementation and evidence recorded in emacs-7xk.6. Managed loop/team sessions remain owned by their workflows; legacy unlabelled transcripts and a changed checkout require explicit runtime confirmation.

*H3 (supersedes B9).*

1. **Restore after restart:** on `kill-emacs-hook`, record each live shell
   `(project layout title session-id agent)` under `var/`; `SPC a i s O` offers to resume
   them, each in its layout, via `agent-shell-resume-session`. **Check in-session** that
   the agent config can be passed non-interactively.
2. **History:** `SPC a i s h` — consult over transcripts in known projects
   (`<project>/.agent-shell/transcripts/` and the copies B6's finish makes), annotated
   with project, date, first prompt; embark action "resume" when the session id is known.
   **Check** whether transcripts record the session id; if not, record it ourselves.
3. **Recently closed:** a folded group at the bottom of `*Agents*` (last 10, savehist);
   `RET` resumes, `o` opens the transcript.

Docs note: running Emacs as a daemon is the real "detach".
**Tests.** Pure: record/restore serialisation, transcript header parsing, the capped list.
Panel: a synthetic `clean-up` moves a row into "Recently closed".
**Module.** `init-agent-center.el`, or `init-agent-history.el` past ~200 lines.

---

## Phase 7: Task → agent from org or Jira [done]

Verified 2026-11-17: `just test` passes 397 ERT, 4 agenda and 13 Git-hook tests; both loop suites pass; team ACP 31/31. Eleven task fixtures cover inheritance, bases, drafts, first-session write-back, stale origins and Jira linkage. Live Jira/model/GUI NOT TESTED.

*B8 merged with Pillars §9 "spec-driven spawning". Both start a B6 worktree shell whose
first prompt is built from a task; they differ only in where the task comes from.*

### Which repository a task belongs to

The task files carry no repository today: the area files (`emacs_tweak_tasks.org`,
`dotfiles_tweak_tasks.org`, `homelab_tasks.org`, …) are flat `** TODO` lists with only
`:CREATED:`, project notes have `*** TODO`s under a project heading, and Jira issues have
a key. **Operator decision 2026-10-15:** most area files map to one repository, while
`work_tasks.org` holds tasks for several. Hence one inherited org property, `REPO`,
written once at the broadest level that is true, resolved most-specific first:

1. `:REPO:` on the task heading. Use it for a task that differs from the rest of its file,
   which is the normal case in `work_tasks.org`.
2. `:REPO:` on an ancestor heading: once per project note, under its project heading.
3. `#+PROPERTY: REPO ~/…` at the top of a file: once per area file, so every task in it
   resolves with no per-task work.
4. **Jira only:** the repository last picked for that Jira project key (`ABC` → repo),
   kept in savehist, offered as the default.
5. Otherwise, pick from projectile's known projects (most recent first). After a pick on
   an org heading, offer to write it back as `:REPO:` so the question is asked once per
   task.

`org-entry-get` with inheritance gives steps 1–3 in one call, provided
`org-use-property-inheritance` covers `REPO`; check that in-session. The resolver
`rata-agent-task-repo` is pure over (property value, Jira key, remembered alist) → a repo
or nil. A resolved path that is not a git repository is refused with its name, never
silently replaced by a pick. The operator adds the `#+PROPERTY` lines to the files
under `~/workspace/second-brain/` (off-limits autonomously); the plan only documents them.

### Base branch: the repository's default branch

**Operator decision 2026-10-15:** agent worktrees start from the repository's **default
branch**, not from whatever is checked out. This changes B6 for every entry point, the
manual `SPC a i s w` / panel `C` included:

- `rata-agent-worktree-base` (defcustom): `default` (new default) or `current` (B6's
  behaviour until now). `C-u` on the manual commands uses the other one for that run.
- The default branch is `refs/remotes/origin/HEAD` with `origin/` stripped, then
  `main`, then `master`. It is the **local** branch of that name, because finish checks
  "merged" with `merge-base --is-ancestor` against the recorded base. If none exists,
  the command refuses rather than guessing. No `git fetch`: a local default branch behind
  its remote is reported in the echo area, not updated, because network and ref changes
  are the operator's.
- The base is still recorded as `branch.<b>.rataAgentBase`, so finishing is unchanged.
- **The exception is agent-spawned helpers (Phase 10):** they are based on the lead's
  current branch. So `rata-agent-worktree-create` takes an explicit BASE, and
  `rata-agent-worktree-base` only chooses the default for the interactive commands. Build
  the BASE argument here so Phase 10 only has to pass it.
- Update the B6 entry in `AGENTS.md`, which currently says the base is "the branch
  checked out where you are".

### Starting the agent

- **Org:** `SPC o r a` (check free) / `, a` in org-mode on a heading. The prompt is built
  from the heading title, its body and parent goal/milestone headings. A heading with a
  `:JIRA:` property also pulls the Jira description. Branch `agent/<slug>`, or
  `agent/ABC-123-<slug>` when the heading has `:JIRA:`.
- **Jira:** `, a` in the jira.el list/detail buffers, mirrored under the local leader like
  the other jira.el keys and bound at top level (FAIL-0016). Branch `agent/ABC-123-<slug>`.
  Read `rata-test-jira-buffers-keep-evil-and-mirror-keys` before adding the key. If
  the issue has a `work_tasks.org` heading (`:JIRA:`), the repo lookup starts from that heading.
- Both call `rata-agent-worktree-create` with the resolved repo and branch. It gains an
  optional INITIAL-PROMPT argument: the shell starts asynchronously, so the prompt is
  inserted when the shell first reports ready (through the panel's subscription), not
  right after creation. The function currently returns only the path.
- Pure builders: `rata-agent-prompt-from-org (entry)`, `rata-agent-prompt-from-jira (issue)`.
- **Write-back:** `:AGENT_BRANCH:` and `:AGENT_SESSION:` on the org heading (for Jira, on
  the matching `work_tasks.org` heading only if the D-019 import already created one). The
  session id is written from the first event that carries it, via the panel's
  subscription, not by polling.
- **D-019 holds:** nothing is sent to Jira, no heading is created, an existing heading
  only gains properties (`REPO`, `AGENT_BRANCH`, `AGENT_SESSION`).

**Operator decision 2026-10-15:** the first prompt is **inserted, never submitted**
(consistent with C12). You read or edit it and send it yourself, so starting a task
spends nothing until you do. INITIAL-PROMPT is therefore inserted only; there is no
send option.
**Tests.**
- A stubbed shell receives the prompt as inserted text and no submit call.
- Pure: the repo resolver over each step of the chain; prompt building from fixture
  issues and fixture org entries.
- Inheritance: a temp org file with `#+PROPERTY: REPO`, a heading override and a project
  parent.
- Default-branch detection in temp repos: `origin/HEAD` set, only `main`, only `master`,
  none (refused). A worktree cut while a feature branch is checked out starts from `main`
  and records `main`.
- Property write-back in a temp buffer.
**Module.** `init-agent-worktree.el`, `init-org.el`, `init-jira.el`.

---

## Phase 8: Second-brain capture [done]

Verified 2026-11-17: `just test` passes 411 ERT, 4 agenda and 13 Git-hook tests. Eight capture fixtures cover default-no, empty/failure, project/fallback reuse, unsaved notes, provider choice and editable troubleshooting context. Only temporary notes/database paths and stubbed LLM/capture calls exercised; live/GUI/private tree NOT TESTED.

*Pillars Phase 6 (§8 dev-log/ADR, §10 troubleshooting harvest).* The first phase that
writes into the org-roam tree, and the first that calls an LLM on its own.

### Dev log on finish

**Operator decision 2026-10-15:** this must not fill the roam tree with notes nobody reads.
So there is **one dev log per repository, short entries, and capture only when asked**.
There is no file per worktree.

- **Asked, default no.** A function on Phase 2's
  `rata-agent-worktree-before-finish-functions` asks `Capture dev log for <branch>?` with
  **no** as the default, so `RET` writes nothing. You say yes only when the task taught
  you something.
- **One place per repository, appended to.** The target is found in this order:
  1. The project's roam note: the note whose `REPO` (Phase 7's property) names this
     repository. Entries go under its `* Dev log` heading, created on first use.
  2. Otherwise a single `devlog-<repo>` roam node, created once with the `:devlog:` filetag.

  Each capture appends one dated subheading, `** 2026-10-15 agent/fix-login`, with
  `:BRANCH:` and `:BASE:` properties. Entries are chronological, so reading the heading
  top to bottom gives the project's history. **Check in-session** how to find a note by
  `REPO`: the roam DB may not index `#+PROPERTY` keywords, so a scan of
  `org-roam-directory` may be needed.
- **Only what git does not already hold.** The LLM is given `git log`/`--stat` over
  `base...branch` and asked for exactly two things: *decisions and why* and *lessons /
  gotchas*. No file list, no commit summary. If it answers that nothing is worth keeping,
  nothing is written and the echo area says so. An LLM failure also writes nothing and
  says so. The commits are on the base branch either way.
- **A real ADR becomes its own note by hand.** Run org-roam's `org-roam-extract-subtree`
  on the entry. Nothing is ever split into a file automatically.

### Troubleshooting harvest

`SPC a i s T` in a shell or dev buffer: the latest error plus the agent's resolution go
into the existing troubleshooting capture template, opened for editing
(`org-roam-capture`). It is only ever started by hand and never saved silently, so it has
no clutter problem.

**Approval.** Writing into `~/workspace/second-brain/` at run time is approved by the
decision above, and happens only on your explicit "yes" at finish or on `SPC a i s T`.
Implementation and tests still never touch that directory.
**Operator decision 2026-10-15: the summary uses the machine's default provider**,
`rata-llm-default-provider` (the first `rata-llm-providers` entry, D-022). At home that
is Ollama, so the code stays on the machine. At work, where there is no Ollama, it is the
work LiteLLM proxy set in `local.el`. No new setting is needed, because the provider list
is already per machine. If the provider is unreachable, that is an LLM failure: nothing
is written and the echo area names the provider.
**Tests.**
- Pure: entry text from a fixture LLM answer; a "nothing worth keeping" answer → no entry.
- Target resolution: a temp roam dir with a `REPO`-matching project note (appends under
  `* Dev log`, creating it once), and without one (creates `devlog-<repo>` once, appends after).
- Declined, default `RET` and LLM failure each leave every file byte-identical.
- `org-roam-directory` bound to a temp dir throughout; the LLM is stubbed.
**Module.** `init-agent-worktree.el` (or a small `init-agent-capture.el`).

---

## Phase 9: MCP plumbing for agent-shell, loop isolation, and Second Brain bridge (`org-roam-mcp`) [done]

*Merges `plans/mcp-servers.md` and Phase 1 (§5) from `plans/ai-agent-powerhouse.md`.*
Provides a declared registry of MCP servers that reaches interactive agent-shell sessions,
connects autonomous agents to the operator's personal knowledge base (`~/workspace/second-brain/org-roam/`),
and **never** reaches claude-loop shells.

### Part A: Core MCP Plumbing & Loop Isolation [done]

**Why at all, given `~/.claude.json`.** Claude Code already loads its own MCP servers
from `~/.claude.json`, for every session, the loop's included. This list is for servers
that must reach *only* interactive agent-shell sessions (Phase 10's Emacs server, and
the org-roam second-brain server). It is also for servers whose arguments come from Emacs
state, such as `rata-org-roam-dir`.

**Design.**
- `rata-mcp-servers` in a new `lisp/init-mcp.el`, a list of plists in the
  `rata-llm-providers` pattern (D-022): `:name`, either `:command`/`:args`/`:env` (stdio)
  or `:url` (+ `:type` http/sse), and `:targets` (for now only `agent-shell`; `gptel` is
  reserved for the parked half).
- Pure functions: `rata-mcp-acp-spec` (entry → `agent-shell-mcp-servers` alist,
  `((name . …) (command . …) (args . …) (env . []))`) and `rata-mcp-server-problems`
  (entry → list of faults). A malformed entry raises a `display-warning` at load naming the entry,
  so `just batch-strict` fails.
- `agent-shell-mcp-servers` set at top level from the agent-shell-targeted entries. Nothing
  is required or spawned at startup; agent-shell starts servers with the session.
- Per-machine servers go in `local.el` with a commented line in `local.el.example`.
  **No tokens in either file.** A server that needs a secret gets an env value that is a
  lambda over `rata-auth-get`; agent-shell evaluates lambdas at session start.
- First server, to prove the pipe: `mcp-server-time` via `uvx`. It needs no credentials,
  is read-only and gives an answer you can check easily. **Operator decision
  2026-10-15: `time` is the first server.**
- The old 17-line `init-mcp.el` is **replaced, not repaired**: its keys sit in a dead
  deferred `:config` and bind commands that do not exist. Uncomment its load line in
  `init.el` (right after `init-llm`, before `init-claude-loop`), and drop it from the
  orphan allowlist in `tests/run-tests.el` (~line 157).

**Loop isolation (CRITICAL — needs explicit operator approval for this change).**
Setting the global `agent-shell-mcp-servers` leaks into loop shells. `agent-shell--mcp-servers`
reads the agent config's `:mcp-servers` or falls back to the global. `session/new` runs
after the async handshake, so a `let` around `agent-shell--start` does not cover it.
Fix in `lisp/init-claude-loop-acp.el`: `(setq-local agent-shell-mcp-servers nil)` in the
loop shell, next to the existing `setq-local agent-shell-cwd-function`. That variable has
the same timing problem and gets the same fix. The CLI backend (`claude -p`) is
unaffected, because Emacs never passes it MCP config. **The global must not be set before this
fix lands**, so the isolation is the first half of the phase.

### Part B: Second Brain MCP Bridge (`org-roam-mcp`)

Connects autonomous coding agents (`agent-shell` and Claude Code) directly to the operator's
personal knowledge base (`~/workspace/second-brain/org-roam/`) via `org-roam-mcp` (executed via `uvx`).
Grants agents access to note search, note content reading, backlinks graph traversal, and note capture,
without manual copy-pasting or UI blocking.

1. **Architecture & ACP Transport Protocol**:
   - `agent-shell` speaks ACP, which initializes MCP servers during session lifecycle via `agent-shell-mcp-servers`.
   - Stdio server definition conforming to ACP schema:
     ```elisp
     ((name . "org-roam")
      (command . "uvx")
      (args . ("--from" "git+https://github.com/aserranoni/org-roam-mcp" "--with" "mcp>=1,<2" "python" "-m" "org_roam_mcp.server"))
      (env . (((name . "ORG_ROAM_DIR") (value . "/path/to/roam/"))
              ((name . "ORG_ROAM_DB_PATH") (value . "/path/to/roam/org-roam.db")))))
     ```
2. **Dynamic Environment Derivation & Configuration**:
   - Customizable variables:
     - `rata-mcp-org-roam-command`: list of strings (default `'("uvx" "--from" "git+https://github.com/aserranoni/org-roam-mcp" "--with" "mcp>=1,<2" "python" "-m" "org_roam_mcp.server")`).
     - `rata-mcp-org-roam-enabled`: boolean toggle (default `t`).
     - `rata-mcp-org-roam-db-path`: optional custom database path (default `nil`, resolving to `org-roam.db` inside `rata-org-roam-dir`).
   - Pure helper `rata-mcp-org-roam-env (&optional roam-dir db-path)` derives canonical expanded paths without hardcoding private paths.
   - Pure constructors: `rata-mcp-org-roam-server-spec` and `rata-mcp-claude-code-config`.
3. **Executable Probing & Graceful Degradation**:
   - `rata-mcp-org-roam-available-p (&optional command)` probes `(executable-find (car command))`.
   - If missing, logs a single non-intrusive warning via `display-warning` category `'init-mcp`.
   - Missing binaries never raise unhandled errors, never halt startup, and never prevent `agent-shell` from launching.
4. **Lifecycle & Deferred Agent-Shell Registration**:
   - In accordance with rule L-052: `rata-mcp-register-agent-shell` runs inside `with-eval-after-load 'agent-shell`, ensuring `agent-shell` is never eagerly required at startup.
5. **Standalone Claude Code CLI Configuration Export (`.mcp.json`)**:
   - Standalone Claude Code sessions outside Emacs discover MCP servers via project-level `.mcp.json`.
   - Interactive command `rata-mcp-write-project-mcp-json` (`SPC a m g`) generates or updates `.mcp.json` in the current project root on demand.
6. **Interactive Cockpit & Keybindings (`SPC a m`)**:
   - `SPC a m s` (`rata-mcp-status`): dedicated status buffer inspecting binary availability, resolved paths, DB file existence, and server registration.
   - `SPC a m g` (`rata-mcp-write-project-mcp-json`): write `.mcp.json` in current project root.
   - `SPC a m t` (`rata-mcp-toggle-org-roam`): dynamically toggle the bridge on or off.
7. **Safety & Test Isolation**:
   - **Second-Brain Isolation**: Automated tests in `tests/run-tests.el` and batch test runs must **NEVER** read from or write to `~/workspace/second-brain/` or user credentials.
   - All unit tests bind `rata-org-roam-dir` to `temporary-file-directory` or mock fixtures.

### Sub-Phase Execution Sequence

- **Sub-Phase 9.1: Loop Isolation & Core MCP Plumbing**:
  - Implement loop isolation in `lisp/init-claude-loop-acp.el` (`(setq-local agent-shell-mcp-servers nil)`).
  - Implement `rata-mcp-servers`, `rata-mcp-acp-spec`, `rata-mcp-server-problems` in `lisp/init-mcp.el`.
  - Add first server `mcp-server-time` via `uvx`.
  - Wire into `init.el` and test isolation wire verification in `tests/claude-loop-acp-e2e.el`.
- **Sub-Phase 9.2: Second Brain MCP Data Model & Spec Generation [done]**:
  - Pre-requisite ERT tests:
    - `rata-test-mcp-org-roam-env-derivation`: validates `rata-mcp-org-roam-env` path canonicalization and ACP env structure.
    - `rata-test-mcp-org-roam-server-spec`: verifies stdio server spec creation.
    - `rata-test-mcp-claude-code-config`: verifies `.mcp.json` structure formatting.
  - Implementation:
    - Define variables `rata-mcp-org-roam-command`, `rata-mcp-org-roam-enabled`, `rata-mcp-org-roam-db-path`.
    - Implement pure constructors `rata-mcp-org-roam-env`, `rata-mcp-org-roam-server-spec`, `rata-mcp-claude-code-config`.
- **Sub-Phase 9.3: Executable Probing, Graceful Degradation & Agent-Shell Registration [done]**:
  - Pre-requisite ERT tests:
    - `rata-test-mcp-available-when-executable-present`: stubs `executable-find` to return a mock path, asserts non-nil.
    - `rata-test-mcp-graceful-degradation-when-missing`: stubs `executable-find` to return nil, asserts one-shot warning, no signal.
    - `rata-test-mcp-register-agent-shell-success`: asserts adding spec to `agent-shell-mcp-servers` without duplicates.
    - `rata-test-mcp-register-agent-shell-disabled`: asserts skipping when disabled or missing binary.
    - `rata-test-mcp-agent-shell-deferred-load`: asserts loading `init-mcp.el` does not eagerly require `agent-shell` (L-052).
  - Implementation:
    - Implement `rata-mcp-org-roam-available-p` and one-shot warning mechanism.
    - Implement `rata-mcp-register-agent-shell` and deferred registration hook.
- **Sub-Phase 9.4: Claude Code CLI Export, Status Dashboard, Keybindings & Module Activation [done]**:
  - Pre-requisite ERT tests:
    - `rata-test-mcp-write-project-mcp-json`: tests generating `.mcp.json` in a temporary directory.
    - `rata-test-mcp-status-command`: verifies `rata-mcp-status` buffer rendering.
    - `rata-test-mcp-module-loaded-in-init`: asserts module is loaded after init.
  - Implementation:
    - Implement interactive commands `rata-mcp-write-project-mcp-json`, `rata-mcp-status`, `rata-mcp-toggle-org-roam`.
    - Bind `SPC a m` keymap (`s`, `g`, `t`).
    - Document module in `AGENTS.md`.

**Manual check (operator, GUI).**
- `SPC a i s c` → ask Claude "what time is it in Tokyo?" → `time` tool call shows in shell.
- `SPC a m s` → status buffer confirms `org-roam` server registered and paths resolved.
- Claude loop run shows neither tool.

**Approval recorded.** The operator explicitly approved the planned buffer-local
`agent-shell-mcp-servers nil` change. Implemented and wire-tested 2026-11-17;
this approval does not authorize other critical loop changes.

---

## Phase 10: Emacs as an MCP server — read tools, then orchestration

*H2 (absorbs C10).* A lead Claude can ask Emacs what you can see, then list, read, wait
for, start and message other agents. Largest item, HIGH tier (exposes Emacs state to an
external process). The decisions below are taken. The phase still opens with a short
design spike: read `mcp-server-lib`'s source to confirm its stdio launcher, and record
what it found under this heading. Its server registers as a `rata-mcp-servers` entry with
`:targets (agent-shell)`, in the Phase 9 module, so loop shells never see it.

**Transport spike (2026-11-17).** Reviewed upstream 0.5.0 [library](https://github.com/laurynas-biveinis/mcp-server-lib.el/blob/main/mcp-server-lib.el), [commands](https://github.com/laurynas-biveinis/mcp-server-lib.el/blob/main/mcp-server-lib-commands.el) and [stdio wrapper](https://github.com/laurynas-biveinis/mcp-server-lib.el/blob/main/emacs-mcp-stdio.sh). The wrapper forwards encoded JSON-RPC through `emacsclient`, selecting an explicit socket and server ID. Bundled registration supports scoped tool closures; registration/unregistration must be paired. Starting dispatch does not create an Emacs server. Implementation will bind each instance to the lead buffer/client/project, retain it across stdio reconnects, and unregister on lead replacement/closure. A session-time provider will omit the server when the library, launcher, client binary or running Emacs server is absent. Startup loads none of these. The library is not installed here; no installation or live transport/client check has been performed. Those remain operator verification.

**Tool allowlist** (a test asserts equality, so adding one is a visible diff):

| Tool | Kind |
|---|---|
| `diagnostics(file\|project)`, `xref_definitions` / `xref_references(symbol)`, `buffers_project()`, `buffer_tail(name, lines)` | read |
| `agents_list`, `agent_read(id, lines)`, `agent_wait(id, states, timeout_s)` | read |
| `agent_spawn(task, prompt, worktree?)`, `agent_send(id, prompt)` | **spend** |

No tool evaluates elisp, writes a buffer, or answers another agent's permission prompt.
`buffer_tail` refuses buffers outside the project and internal ones.

**Safety.** `rata-agent-api-max-children` (3), `rata-agent-api-spawn-confirm` (t);
helpers start in the default permission mode; children shown nested under their lead.
Loop shells never see the server. Phase 9's isolation and its e2e case cover this; this
phase adds an assertion that the Emacs server is absent from the loop's `session/new`.

**Operator decisions 2026-10-15.**
1. **Transport: MCP via `mcp-server-lib`**, registered through `agent-shell-mcp-servers`
   for interactive shells only. Not a `bin/rata-agent` CLI over `emacsclient`: that needs
   a shell-command permission, which is one `--eval` away from arbitrary Elisp. The
   spike confirms whether the library's stdio launcher reaches Emacs through
   `emacsclient`. **That is expected and fine**: the operator runs Emacs as a server and
   uses `emacsclient` daily, so the socket is already there. If the server is not
   running, the MCP server is unavailable with one warning, and agent-shell still starts.
   The agent is still limited to the registered tools, but any agent with unrestricted
   Bash can reach Emacs regardless. The real boundary is the agent's Bash permission,
   and this transport does not widen it.
2. **Spawn confirmation on** (`rata-agent-api-spawn-confirm` t), with the cap of 3
   concurrent helpers per lead. The setting can be relaxed later.
3. **A lead talks only to its own helpers.** `agent_send` refuses shells the lead did not
   spawn. **Reads are scoped the same way:** `agents_list` and `agent_read`/`agent_wait`
   see only the lead's own helpers. A home lead never reads a work shell, and output from
   an unrelated session is never forwarded.
4. **A helper's worktree is based on the lead's current branch**, not the default branch.
   Phase 7's default-branch rule is for worktrees *you* start. A helper builds on the
   lead's work, and its recorded `rataAgentBase` is the lead's branch, so finishing it
   checks "merged into the lead". Work flows helper → lead → default branch.
   `rata-agent-worktree-create` therefore takes an explicit BASE, and
   `rata-agent-worktree-base` applies only to the interactive commands. A helper starts
   from the lead's last **commit**, so `agent_spawn` with a worktree **refuses while the
   lead's worktree has uncommitted changes**. Its tool result tells the lead to commit
   first, because a silent spawn would hand the helper stale code. A lead that is not in
   a git branch (detached HEAD, or no repository) is refused with the reason.

10.1 [done] — 2026-11-17: lazy scoped read tools, exact allowlist, ownership/path/narrowing guards and transport fixtures. Guarded `just test` PASS: 448 ERT + 4 agenda + 13 Git-hook + 4 classifier; both loop suites pass, including named Emacs-server exclusion. Real MCP transport/client NOT TESTED (.17).

10.2 [done] — 2026-11-17: lead-scoped helper IDs and list/read/wait, identity guards across reconnects and restarts, bounded cooperative waits. Guarded `just test` PASS: 454 ERT + 4 agenda + 13 Git-hook + 4 classifier. No real agent or MCP transport calls.

10.3 [done] — 2026-11-18: confirmed capped spawn/send, clean explicit lead-branch bases, default helper permissions and identity-guarded native queue delivery. Guarded `just test` PASS: 460 ERT + 4 agenda + 13 Git-hook + 4 classifier; fake ACP helper integration and both loop suites pass. No paid sessions; live MCP transport/client NOT TESTED (.17).

**Sub-phases** (each closes separately, as `10.1 [done]` lines under this heading):
10.1 read-only tools → 10.2 `agents_list/read/wait` → 10.3 `spawn/send` with caps →
10.4 panel nesting.
**Tests.**
- Each tool is a pure formatter over fixture state.
- Allowlist equality.
- Caps and confirmation, with the spawner stubbed.
- Scoping: a lead's `agents_list`, `agent_read` and `agent_send` refuse or omit a shell it
  did not spawn.
- Helper base, in temp repos: a helper of a lead on `agent/x` is cut from `agent/x` and
  records it as its base, even with `rata-agent-worktree-base` set to `default`. A dirty
  lead worktree is refused with the "commit first" result.
- Loop-shell exclusion.
- Real transport and client: NOT TESTED.

---

## Not code — operator setup

- **Host prerequisites for Second Brain MCP Bridge (Phase 9 Part B).**
  The `org-roam-mcp` bridge is implemented in Emacs (`init-mcp.el`) with dynamic environment
  derivation from `rata-org-roam-dir`, loop isolation, and project-level `.mcp.json` export (`SPC a m g`).
  For host setup: ensure `uv` is installed (so `uvx` is available on `exec-path`). The tool package
  The SQLite-backed `aserranoni/org-roam-mcp` is fetched and executed on demand
  by `uvx --from git+https://github.com/aserranoni/org-roam-mcp --with 'mcp>=1,<2' python -m org_roam_mcp.server`.

### Operator verification runbook (.16 / .17)

Run these after the final gates finish, in a fresh Emacs using this checkout.
These are operator actions: installs, private-data access and paid model sessions
are not authorized for autonomous execution. Report pass/fail and error text;
no private note contents, tokens or transcripts are needed.

1. **Transport prerequisites.** `command -v uv uvx emacsclient` resolves all three
   on this host (2026-11-18). `mcp-server-lib` is absent from this checkout.
   If you choose to install it, the explicit Elpaca recipe is
   `(elpaca (mcp-server-lib :host github :repo "laurynas-biveinis/mcp-server-lib.el"
   :files (:defaults "emacs-mcp-stdio.sh")))`;
   the explicit launcher entry matters because Elpaca's default files omit shell
   scripts. Run `(elpaca-wait)` and confirm `(locate-library "mcp-server-lib")`
   succeeds and `emacs-mcp-stdio.sh` is next to the library in its build directory.
   Run `M-x server-start` if needed (a local Unix socket, not TCP). If another
   Emacs owns the default socket, do not force-delete it: evaluate
   `(progn (setq server-name (format "rata-mcp-%d" (emacs-pid))) (server-start))`
   in the test instance to start its own uniquely named server.
2. **Status and registry.** Open `SPC a m s`. Check the command paths and the
   org-roam notes/database paths yourself. Start a normal interactive shell in
   a disposable local Git project; inspect `agent-shell-mcp-servers` in that
   buffer with `C-h v agent-shell-mcp-servers RET` and confirm `time`, `org-roam`
   and `emacs` are available when their prerequisites are present. Without
   mcp-server-lib, time/Org-roam checks can proceed while Emacs/helper checks wait.
   A local nil override deliberately omits the registry. No-littering places the
   actual database under var/org/org-roam.db; use `org-roam-db-location` after
   loading Org-roam to choose the bridge's `rata-mcp-org-roam-db-path` override,
   then call `(rata-mcp-register-agent-shell)` and start a fresh shell.
3. **External servers.** In that shell, ask for current time through the time
   MCP tool. Exercise a read-only org-roam tool against a harmless fixture note
   or a note you choose. Confirm success via tools, not a model's unsupported
   claim. `uvx` may fetch the external server package on first use; that setup
   is yours to approve. The command must select
   `uvx --from git+https://github.com/aserranoni/org-roam-mcp --with 'mcp>=1,<2' python -m org_roam_mcp.server`:
   PyPI's identically named package is a different Emacs-backed server. This
   distinction was verified from the [PyPI project](https://pypi.org/project/org-roam-mcp/)
   and [SQLite server source](https://github.com/aserranoni/org-roam-mcp/blob/main/src/org_roam_mcp/server.py)
   after operator startup failure (.20). A subsequent cached-server fixture test
   found two more launch issues (.21): constrain the incompatible SDK 2 dependency
   and bypass the unawaited async console script with the module invocation above.
   Put the database override in local.el for repeatable starts after a restart.
   Do not send private contents back here.
4. **Emacs read tools.** Open a short fixture file in the disposable project.
   Ask the lead to use `emacs` tools `buffers_project`, `buffer_tail` on that
   exact buffer, and `diagnostics` with project scope. Confirm actual tool
   responses. Ask it to read a buffer in a second disposable project; it must
   refuse. Missing transport must produce one warning and leave the shell usable.
5. **Helpers and GUI.** Ask the lead to call `agent_spawn` with task `smoke`,
   prompt `Reply DONE without using tools`, and `worktree` true. First decline:
   no helper/worktree should be created. Retry and approve. In `SPC a i o`,
   confirm the helper appears under its lead with `↳`, uses default permissions,
   and the window/layout does not jump. Ask the lead to list/read/wait for that
   helper, then `agent_send` one follow-up. Its output must appear once. Type
   an unsent draft in the helper before the follow-up; it must remain unsent.
   A second unrelated lead must neither list nor send to that helper. If a
   permission question arises, `]]` must land on the helper and `a`/`d` must
   answer that helper's question. Moving a helper to another layout retains
   that layout. Keep the resulting worktree for normal review/finish.
6. **Loop isolation and optional export.** The fake-wire suites already prove
   loop `session/new` has `mcpServers: []`, including the named `emacs` entry.
   If performing a live loop check, inspect its buffer-local value (nil) and
   actual ACP configuration: none of the three interactive servers may arrive.
   `SPC a m g` is an explicit optional export: only run it in a disposable or
   intended project, then inspect `.mcp.json`; unrelated servers must remain.

Record GUI (.16), time, org-roam, Emacs transport/read tools, helpers, loop and
export (or intentionally not requested) separately in Beads. Until required
results arrive, .16/.17 and the epic remain open.

## Parked (not scheduled; reasons recorded so they are not re-proposed blindly)

| Item | From | Why parked |
|---|---|---|
| `.ratarules` hierarchical rules | Pillars §4 / Phase 3 | Every agent here is Claude Code (agent-shell, claude-loop), which already reads `CLAUDE.md`/`AGENTS.md` hierarchically. A second rules format would duplicate it. |
| Personas / modes table | Pillars §3 | agent-shell exposes session mode and model under `,` already; Claude Code subagents cover role prompts. Revisit only for gptel. |
| Tree-sitter repo map, `{{repomap}}` | Pillars §2 / Phase 5 | Claude Code explores with grep/read on demand; aider ships its own repo map. Real cost (5 languages of queries), unclear gain. |
| Ambient semantic sidebar | Pillars §6 / Phase 4 | Low gain for the cost (embedding index, async queries, debounce). Khoj is unused and due to be removed, so it would need Ollama embeddings (`nomic-embed-text` via `rata-llm-providers`). Its proposed key `SPC o r s` is taken by `consult-org-roam-search`. |
| Elfeed/HN → literature note | Pillars §7 | Not agent work, and had no phase. Fits `init-elfeed-hn.el` as its own small plan. |
| mcp.el for gptel (`mcp-hub`, `gptel-mcp-connect`, `SPC a i m` keys) | `plans/mcp-servers.md` | Deferred 2026-10-12: the agent work happens in agent-shell, and mcp.el only benefits gptel. If revived, add a `rata-mcp-hub-spec` beside Phase 9's ACP spec, and set `mcp-hub-servers` in `with-eval-after-load 'mcp-hub` (multi-file package, FAIL-0016). ellama and pi-acp were out of scope there too. |
| A3 cost/context columns · D13 claude-loop Phase 3 (CRITICAL) · D14 trim `SPC a i` (after this plan settles the key set) · D15 layout badges · claude-loop runs as panel rows · remote thin client · desktop notifications on by default | survey / herdr | Not chosen. |
