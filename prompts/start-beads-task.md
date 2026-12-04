<!-- Pick an in_progress or open Beads task and start working on it -->

Pick one Beads task in {{project}} and work on it. Read the repository's
instructions and run `bd prime` before choosing work.

Inspect `bd list --status=in_progress`, `bd list --status=open` and
`bd ready`. Prefer an unblocked `in_progress` task that belongs to this
session or is unassigned; otherwise choose an unblocked `open` task.
Within those groups, prefer higher priority work. Do not take a task
assigned to someone else.

Read `bd show <id>`, including its dependencies, notes and acceptance
criteria, before selecting it. Claim an unassigned task with
`bd update <id> --claim` before editing. If the claim fails because
someone else owns it, choose another task. If no eligible task exists,
report why and stop.

State the chosen task's ID, title and why you selected it, then start
implementing it without waiting for confirmation. Follow the task's scope,
preserve unrelated changes and run the project's required checks. Continue
until the task is complete or a concrete blocker prevents further work.

Keep Beads updated with useful progress, blockers and verification results.
Close the task only when its acceptance criteria are met and the required
checks pass. Report the changes, validation and any remaining blockers.
