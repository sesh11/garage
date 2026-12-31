Plan every request, and run trusted requests without approval

Plan every request before work starts. Trusted requests start without approval.

## Flow
1. A request arrives: a GitHub issue, a `garage ask`, an API or bridge item, or an incident.
2. Trusted: plan it now. Untrusted: it waits as `garage:proposed`, as today, and is planned once you approve it.
3. Planning: label `garage:planning`, run the planner (`src/garage/planner.py`) on the title and body, and post the plan as one comment: tasks in order, prerequisites, checks, open questions. Open questions do not stop the run.
4. One task: write the plan at the top of the body between `<!-- garage-plan:start -->` and `<!-- garage-plan:end -->` (under 2500 characters, safe with the attempts block from PR #36 and the prompt's body cut), then add `garage:ready-for-fix`.
5. Several tasks: the request becomes the parent, labeled `garage:parent`, never dispatched. File one child per task in plan order, labeled `garage:task` and `garage:ready-for-fix`. A child body holds the task, its checks, a `Part of` line naming the parent, `<!-- garage-priority: N -->`, and one dependency line in the PR #34 format with the real numbers of its prerequisite children. Add a checklist of children to the parent.
6. The existing loop runs the children.

## Trust
- New setting `[policy] trusted`: sources like `github:<login>`, `client:<name>`, `incidents`. A `[[project]]` entry wins over the manifest. Default: the repo owner's login and every owner-kind client.
- Use the real sender. A GitHub issue opened by a person: its author. An issue Garage filed for an inbox item (ask, API, bridge): the submitting client, never the GitHub author, which is always the token owner. An incident: only if `incidents` is listed.
- Comments and edits by others never change trust or start a replan. Plan from the body as it was when trust was decided.
- Log each trust decision and its reason, so `garage log` shows it.

## Safety
- Never plan a `garage:task` or `garage:parent` issue.
- Planner text is data. Reword any line in it that would parse as a dependency line.
- One planning run per project at a time (`[planner] max_concurrent`, default 1).
- Children do not count toward the daily request cap. `[planner] max_tasks` bounds them.
- Restart-safe: planning survives `garage update`. Record each child number as soon as it is filed, so a rerun files no duplicates.
- Planning fails: comment once, add `garage:blocked`, stop. Removing the label plans again.
- Closing the request during planning cancels it and files nothing.
- Policy: plan approval is required for untrusted sources only. Release still needs a human. Old manifests still load.
- Add the new labels to the set Garage creates, and `planning` / `planned` states to the inbox and dashboard.

## Done when tests show
- Trusted issue: planned with no approval; a one-task plan is dispatched.
- Untrusted issue: waits, then is planned and run after approval.
- Several tasks: parent never dispatched; children filed in order with the right dependency numbers and priorities; children never planned.
- An ask from a non-owner client is untrusted even though its GitHub author is the owner.
- Incidents are trusted only when listed.
- A dependency-looking line in planner text adds no dependency.
- A restart during planning or filing makes no duplicates.
- A planning failure: one comment, blocked, no children.

## Rules
- Second of four changes. Reuse PRs #34, #35 and #36. Do not rewrite them.
- Every project, including Garage itself, and devin, claude-code and codex.
- Tests use fakes only. No network.
- SDK changes stay additive. Old manifests, projects files, ledgers and databases still load.
- Only garage:* labels. The planner is the only model call.
- Update README.md and docs/implemented-vs-future.md.
