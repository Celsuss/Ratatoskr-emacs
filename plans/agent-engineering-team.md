# Agent engineering team experiment

> 2026-12-04: The Claude checklist loop and its CLI/ACP backends were removed.
> References to loop modules and loop test commands below are historical and no
> longer apply. Beads task selection through the prompt library is tracked in
> `emacs-i9m`. Interactive agent and engineering-team functionality remains.

Design proposal, 2026-11-11. Implementation added 2026-11-12; the live GUI and
paid-agent pilot remains operator-run. Beads issue: `emacs-e52`.

Harness selection added 2026-11-19 (`emacs-cs5`): dispatch explicitly offers Codex
or Claude, and the preview can change the choice before starting. The selection
is stored with the run and retained for both roles and recovery; older saved
runs remain Claude. `rata-team-harness` controls the offered default.
Reviewed Codex transport: codex-acp 2.2.2 and native Linux x64 Codex 0.169.0.
Its owned launcher disables inherited MCP, shell tools, hooks, plugins, apps
and subagents and supplies project-scoped file tools; reviewer writes are
unavailable and its native sandbox is read-only. Codex does not enforce the
Claude USD/turn caps: previews say so, start requires explicit authorization,
and this initial authorization covers both roles. Wall-time and one-repair
limits remain enforced. Actual paid Codex/GUI behavior remains operator-run.

Required pilot corrections, 2026-11-20 (`emacs-llr`, `emacs-7gz`): starting a
Codex developer authorizes its owned project file-tool writes without operator
prompts. The scoped responder answers `allow_once` per call during the live
developer attempt, never persisting approval rules or approving reviewer writes.
Role results accept a final bare JSON object as requested by the prompt, while
retaining legacy delimiter support and strict schema, identity and ambiguity
checks. These corrections block completion of the experiment implementation.

Autonomous completion, 2026-11-20 (`emacs-7gx`, `emacs-4w2`): the initial start
authorizes development, checks and independent review without another prompt.
Human acceptance authorizes exact-tree commit, fast-forward integration, target
verification and guarded issue closure. This supersedes the original manual
integration boundary below. Failures retain all work; nothing is pushed or
cleaned up automatically.

## Implementation notes

The experiment is available through `M-x rata-team-dispatch`, with controls in
`M-x rata-team-status`. The default verification command is `just test`. The
developer has file read/edit tools and uses `acceptEdits`; the reviewer has
read/search tools. Emacs executes verification. Both sessions disable inherited
SDK settings and external MCP configuration. The initially reviewed Claude adapter is
`claude-agent-acp` 0.73.0, pinned by its `dist/acp-agent.js` source hash; an unknown
adapter disables this experiment before a claim. This is an adapter tool policy,
not an OS sandbox.

The complete frozen result has a separate `diff-mode` view, preserving the
existing review cockpit's committed range. Role prompts live in `team-prompts/`
as text templates, separate from the interactive Markdown prompt library.
Interrupted development is not automatically replayed. Recovery reconciles
ownership and source, and explicit repair permits at most one new developer
cycle. The workspace lock is released only through explicit release or closure.

`just test-agent-team` exercises real agent-shell/acp.el against scripted agents
and a fake Beads CLI in temporary Git repositories. It makes no paid calls and
does not access the real task database. The first supervised Codex pilot
completed on 2026-11-20: developer and reviewer passed, all ten tests passed,
and the accepted commit was integrated and verified through guarded integration
recovery. The five-task comparative pilot below remains incomplete; no tasks
are labelled or dispatched automatically.

Add an explicitly started engineering pipeline inside Emacs: select a Beads task,
give it to a developer in an isolated worktree, verify the result, ask a separate
reviewer to assess it, and present a short handoff for your decision. Start with one
task and one developer at a time. The experiment succeeds if it reduces your
coordination and review effort while keeping your existing workflow comfortable.

## The first experience

Run `M-x rata-team-dispatch` in a project. Emacs previews the next eligible Beads
task, the base branch, verification commands, role configurations, and execution
limits. Starting this run authorizes its displayed task claim, worktree creation,
agent calls, and verification. A preview alone performs none of those actions.

The developer and reviewer appear as ordinary agent-shell sessions in `*Agents*`,
named with the task ID and role. You can visit either transcript at any time.
Background transitions do not select windows or change your current persp layout.
Your Beads dashboard continues to show the real issue state.

After verification and review, Emacs opens no window automatically. The team status
buffer links to the result, files, test logs, reviewer findings, and the developer
shell. Its handoff says what changed, which acceptance criteria were covered,
which checks passed or failed, what the reviewer found, and what needs your decision.
The default run ends there; it does not pick another task.

```text
Beads ready tasks → dispatcher → isolated developer worktree
                                      ↓
                                verification
                                      ↓
                               fresh reviewer
                                      ↓
                             handoff for your decision
                                      ↓
                       accept and integrate, or request fixes
```

## Roles and scope

| Role | Responsibility | Authority |
| --- | --- | --- |
| Dispatcher | Select eligible work, claim it, prepare context, coordinate stages and record evidence | Emacs code owns transitions and Beads writes |
| Developer | Implement the selected task, add appropriate tests, explain changes and limitations | Edit the task worktree and use the run's configured tools |
| Reviewer | Independently inspect the task, full change and verification evidence; identify defects | Inspect only; return structured findings and a summary |
| You | Resolve ambiguity and judge the reviewed result | Final acceptance, exceptional recovery and optional cleanup |

Use a deterministic dispatcher first. Priority, readiness and explicit eligibility
are easier to inspect than an LLM deciding what to work on. An optional planning
agent can later propose a task or implementation approach, while Emacs retains
ownership checks and execution limits.

The MVP excludes continuous queue draining, multiple developers, conflict-resolving
merges, pushes, automatic follow-up creation, and a new web app.
It uses one supported ACP adapter initially, with separate developer and reviewer
configurations. Broader provider support follows demonstrated value.

## Fit with the current configuration

| Existing component | Reuse and necessary change |
| --- | --- |
| `lisp/rata-beads.el` | Keep its asynchronous `bd --readonly --json` dashboard unchanged. Add a separate orchestration client for claims and other explicitly authorized writes. Let `bd` resolve its workspace and redirects. |
| `lisp/init-agent-worktree.el` | Reuse branch naming, recorded base, transcript preservation and guarded finish. Extract a creation primitive that can return a worktree without switching persp or launching a shell; preserve the interactive wrapper's defaults. |
| `lisp/init-agent-center.el` | Track role shells through existing agent-shell hooks. Use role and task names first; add optional metadata only if it improves navigation. Keep pipeline state separate from shell attention state. |
| `lisp/init-agent-review.el` | Reuse the human review cockpit for committed changes. Add an explicit team review entry point for the frozen result, including uncommitted and untracked files. Preserve ordinary `base...HEAD` behavior. |
| `lisp/init-agent-prompts.el` | Reuse pure, single-pass template expansion where suitable. Put automatically submitted team role templates in a separate directory so existing interactive prompts retain their meaning. |
| `lisp/init-claude-loop.el` and `lisp/init-claude-loop-acp.el` | Follow epoch guards, timer-driven transitions, explicit outcomes and usage deltas. Do not drive the team through the loop's global state or change its checklist semantics. |
| `lisp/init-agent-permissions.el` | Ensure team policy applies only to owned role buffers and composes with the existing responder. Preserve interactive and loop session behavior. |

Create `lisp/init-agent-team.el` as a small, lazy entry point, and
`lisp/rata-agent-team.el` for orchestration. Loading the entry point registers
commands only: no polling, role sessions, task claims, worktree creation or eager
`require` of agent-shell. Add its load after the current agent modules in `init.el`.
Update compile coverage for the lazy library, following `rata-beads.el`'s precedent.

MVP commands are dispatch, status, pause, resume, stop, request fixes, and handoff.
Use `M-x` first. Choose optional leader bindings after checking the current keymap.
The experiment must work without changing the existing sidebar or its keybindings.

The proposed Phase 10 orchestration API in `plans/ai-agent-roadmap.md` is adjacent
work, not a prerequisite. This pipeline coordinates sessions directly in Emacs;
it does not require exposing an Emacs MCP server or granting agents spawn tools.

## Task selection and ownership

Only dispatch tasks explicitly labelled `team-experiment` in the current project.
Query ready tasks, then filter to open, unassigned implementation tasks or bugs.
Exclude epics, blocked or deferred work, and tasks missing usable acceptance criteria.
Sort by Beads priority, creation time, then ID. An empty queue exits visibly without
mutations. A selected task ID must satisfy the same checks as automatic selection.

Capture the issue description, design, acceptance criteria, relevant dependency
context and a fingerprint at dispatch. Re-read before claiming, and use an atomic
Beads claim. Give the dispatcher a unique recorded actor identity; verify installed
`bd` support and claim semantics before relying on them. A conflict skips or stops
with the reason, never overwrites the owner. Serialize dispatches for the same
canonical Beads workspace, including calls from different Git worktrees.

The dispatcher is the only component that mutates Beads. Role prompts explicitly
delegate task bookkeeping to it. Agents must not claim, close or reassign issues.
Readiness and ownership are checked again before every write; installed conditional
update flags must be verified, rather than assumed from an older CLI version.

Keep the issue `in_progress` while developing, reviewing and awaiting your decision.
Pipeline stages live in the run record, rather than inventing Beads statuses.
Changing task requirements or ownership mid-run pauses it for reconciliation.
Cancelling retains the claim and work by default, with an explicit release action.
A failed start after claiming offers guarded release; an ambiguous CLI timeout
requires a re-query because the write may already have succeeded.

## Worktree and review boundary

Record the chosen branch and exact starting commit. Refuse detached HEAD and a
dirty source checkout for the MVP, with a message explaining that only committed
source code would reach a new worktree. Create a unique `agent/team-<id>-<run>`
branch through the worktree helper and preserve its existing base metadata.
Obtain project verification commands from explicit configuration, never from
task text executed as shell code.

The developer works only in that new worktree. Local commits, network access and
additional tools require the displayed run policy to allow them; the default does
not commit, merge, push or alter your original checkout. A Git worktree isolates
files; it does not sandbox a process or prevent access to shared Git state.

After the developer turn, stop further automatic developer submissions and freeze
the result logically: save the starting commit, current HEAD, staged and unstaged
binary diffs, and the names, contents, modes and hashes of nonignored untracked
files. Exclude runtime transcripts and Beads storage; unsupported submodule changes
halt for manual handling. Unsaved buffers in the worktree must be resolved first.
Store this evidence outside the worktree so it survives later cleanup.

Run verification against that result and record the source fingerprint before and
after. Generated ignored build files are expected; changes to reviewed source
invalidate the evidence. Review includes the entire change from the original base,
even if the developer made local commits, plus new files absent from `git diff`.

Start a fresh reviewer session with the task, exact base, frozen change and test
logs. Its initial prompt does not include the developer's self-assessment as the
review verdict. For the MVP, let it inspect the frozen developer worktree with
edits and arbitrary command execution denied by a verified adapter policy. It may
use supported read/search tools; the dispatcher has already run verification.
Confirm that the adapter enforces the policy, including shell and MCP escape paths;
a role prompt alone is insufficient. If enforcement is unavailable, stop before
launching review and offer manual review. Do not silently weaken the role policy.

Check the source fingerprint again after review and before acceptance. Any change
invalidates both review and verification and requires another cycle. A separate
review checkout or stronger OS isolation can follow later if the adapter cannot
provide a useful inspection-only workflow.

The human team review view must display committed, staged, unstaged and new-file
changes together, tied to the frozen fingerprint. Reuse the existing cockpit with
an opt-in result source or a small wrapper; never silently omit WIP because its
ordinary mode shows committed changes. Bind review directives to the developer
session explicitly, since two role sessions now belong to the same worktree.

## Execution and recovery

Use a run record keyed by project and run ID, with a pure transition function.
Callbacks only append validated events and schedule a top-level transition.
Capture a generation on every attempt and stop; stale or duplicate events cannot
start another role, publish a verdict or perform another Beads write.

```text
preview → claiming → preparing → developing → verifying → reviewing
                                                        ↓
                                             awaiting-human → accepted

Any active stage → paused / failed / stopped
Review changes requested → awaiting-human → developing → verifying → reviewing
```

A completed agent turn is evidence that the turn ended, not that the task succeeded.
Require a versioned structured result with run ID, issue ID, role, attempt,
source fingerprint, status, summary, checks and findings. Reviewer statuses are
`pass`, `changes-requested` and `inconclusive`; findings carry severity, file,
location, rationale and a suggested correction. Malformed, missing or mismatched
results pause the run. Parse data as JSON, never evaluate generated Elisp.

Baseline verification before development distinguishes inherited failures. The
dispatcher executes the same configured commands afterward, capturing exit code,
output and duration. For this repository they are `just lint`, `just compile` and
`just test`; avoid duplicate execution when using `just test` as the combined gate.
A pre-existing failure remains visible and prevents automatic readiness for
acceptance. Missing commands or denied verification produce `unverified`.

Use one active task globally in the MVP, with one role making progress at a time.
Keep the existing claude-loop independently usable. Default to one developer turn,
one review turn and at most one operator-requested repair cycle. Configure finite
stage timeouts and total wall time. Require a run spend cap when the adapter reports
and enforces cost; otherwise display cost as unknown and require explicit start
with turn and time limits. Check remaining allowance before each new paid call;
include retries and review in totals. Session usage is cumulative, so record deltas.

Pause prevents new stages; stop also requests cancellation of the owned role and
verification processes. Both preserve work and transcripts. No action interrupts
unrelated shells. Permission questions surface through the existing sidebar and
pause progression; the dispatcher never answers with a durable `allow_always` rule.
Keep timeout and spend guards active while awaiting permission.

Persist versioned run metadata and an event journal under the repository's ignored
`.agent-shell/team-runs/<run-id>/`, outside task worktrees. Record stage intents
before side effects and outcomes afterward. Include task fingerprints, ownership,
paths, session IDs, verification evidence and review records; exclude credentials.
A persistence failure halts progression visibly, since ownership recovery depends
on the record. On restart, show interrupted runs without restarting agents or
releasing claims. Explicit resume reconciles Beads ownership, worktree, source and
session state first. Retry an uncertain side effect only after checking its outcome.

## Acceptance and integration

The handoff provides a concise summary followed by links to evidence and unresolved
findings. Offer accept, request fixes, take over manually, and stop. A reviewer pass
does not close the task. An inconclusive review or failed verification cannot be
presented as ready for acceptance.

Acceptance records your decision against the exact reviewed fingerprint and
starts local integration. Reconstruct the accepted tree in a temporary index,
commit exactly that tree in the task worktree, fast-forward the clean unchanged
target branch, and run the configured verification there before CAS closure.
A changed target or source, altered hook result or unexpected task history halts
without resetting anything. Reuse a pre-existing direct-child commit only if its
tree exactly matches the frozen result. Explicit integration recovery rechecks
ownership, evidence, source and target and repeats target verification, never
an agent turn. The local integration stage has a fresh stage-timeout window
after acceptance. No per-reviewer, merge or closure approval is needed.

Use the existing worktree finish path only after its clean-tree, unsaved-buffer,
and merged-ancestry checks pass, preserving transcript copying and its separate
branch deletion question. The team record and review evidence remain available.
No automatic cleanup occurs on failure, cancellation or disabling the experiment.

## Implementation sequence

These are design milestones. Beads remains the source of execution status; create
linked implementation issues when implementation is requested, rather than using
this document as a second task tracker.

| Milestone | Deliverable | Completion evidence |
| --- | --- | --- |
| 1 Compatibility spike | Pin installed `bd` claim/actor semantics, ACP start/events/results/policy/usage, session-local MCP behavior, and worktree/review extension points | Fixture contracts; explicit unsupported capabilities; no changes to ordinary sessions |
| 2 Dry dispatcher | Lazy commands, opt-in task query, deterministic preview, validation and run records | Preview makes no writes or agent calls; disabled startup has no side effects |
| 3 Developer vertical slice | Atomic claim, background worktree primitive, role launch, verification and durable handoff | One synthetic task completes through verification; conflicts and failures preserve work |
| 4 Independent review | Frozen change capture, reviewer contract and policy, team review view and explicit repair cycle | Findings and full changes visible; stale evidence and malformed verdicts cannot pass |
| 5 Recovery and integration | Pause/stop/resume, budgets, ownership reconciliation, human decisions and optional Beads closure | Crash and timeout cases are recoverable; existing worktree finish checks remain intact |
| 6 Supervised pilot | Several small, explicitly labelled tasks with comparable manual-workflow tasks | Recorded time, review quality, interventions, cost or unknown cost, and a keep/change/remove decision |

Land each milestone as an independently reviewable change. Start the supervised
pilot only after recovery and role-policy tests pass. Any future continuously
running dispatcher or concurrent team is a separate design decision.

## Verification and pilot criteria

Use ERT for selection, transitions, result validation, prompt expansion, ownership
conflicts, fingerprint invalidation and budget arithmetic. Add a fake `bd` writer
separate from the dashboard fixture. Simulate claim races, writes that succeed
before a timeout, malformed JSON, task edits and ownership changes.

Add an isolated end-to-end recipe using temporary Git repositories and a scripted
ACP agent, following `tests/claude-loop-acp-e2e.el`. Exercise dispatch through
handoff, review findings through one repair, cancellation, duplicate callbacks,
process death, failed verification, journal failure and restart reconciliation.
Include staged, unstaged, binary, deleted and untracked changes in review fixtures.
Assert that new files cannot disappear from the handoff.

Regression tests must prove unchanged interactive worktree behavior, the dashboard's
read-only commands, normal review ranges, permission-responder composition, and
zero claims, subprocesses or timers from merely loading the team entry point.
Test a manual session and claude-loop alongside a team run: no shared state,
permission policy, session metadata or MCP configuration may leak between them.
Wire contract tests must inspect the role configuration actually sent to the
adapter, including any inherited tools, rather than trusting local variable values.

Run `just lint`, `just compile` and `just test` before declaring implementation
complete. Run the existing loop end-to-end suites if shared launch or responder
code changes, and the new team end-to-end recipe for orchestration changes.
Fixtures never contact paid APIs, real Beads databases, private notes or credentials.
GUI focus, persp behavior and live role-policy enforcement need supervised checks;
record them as NOT TESTED until exercised.

For the pilot, aim for five small tasks and compare with similar tasks handled by
your current workflow. Record operator minutes, manual interventions, total elapsed
time, reviewer findings you accept, missed defects and agent usage. Keep the
experiment only if review and coordination effort fall enough to justify its cost
and maintenance. Disable it by removing its optional entry point; existing agent
shells, sidebar, Beads dashboard and worktree commands continue to work, while run
records and unfinished work remain available for manual recovery.
