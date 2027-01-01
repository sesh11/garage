# Shared GitHub workflow

Install with `python3 scripts/install-github-flow.py` from the reviewed repository on a Mac with an authenticated GitHub CLI. This enables automatic draft pull requests for new coding tasks in repositories owned by the active GitHub account. Existing changes stay untouched. The installer backs up replaced files under ~/.garage/workflow-backups, installs a personal skill and CLI, and adds a read-only Stop reminder. Review it in Codex with `/hooks`. It never publishes on its own. Use a new session for updated instructions.

## Choose the scope

In production Garage, open **Settings → GitHub workflow**. Set the account default or override the selected GitHub repository. Choose **Keep this run local** in the review sheet to opt out. Garage Dev uses sample controls. Settings are shared via ~/.garage/workflow.json. The owner is your GitHub login. The projects mapping accepts lowercase owner/repository keys and either draft or local. Missing settings, unconnected folders and other owners default to local. Check the destination before enabling a shared repository. Never enable automatic publication for projects that deploy to production on branch pushes or PR creation. The client cannot see every external hosting integration.

The workflow applies to the local Codex skill and new native Codex and Claude Code runs. Existing sessions without enrollment remain local. The standalone Python service, hosted agents and external issue dispatch have separate credentials and policies. Execution permissions, shell prompts and repository protections remain independent.

## From task to review

- Standalone Codex runs `~/.local/bin/github-flow start task-name` from the project. The returned worktree starts from the freshly fetched remote default. Inside it, test and review the change, then run `~/.local/bin/github-flow checkpoint "Public subject" -- relative/path` and `~/.local/bin/github-flow publish`. Monitor with `~/.local/bin/github-flow checks`. Repeating publish on an open PR updates the same branch.
- Garage uses the same code in the bundled engine. It asks Codex for an explicit per-turn file list after testing. Claude Code uses its existing isolated supervisor and structured test result. Test results are agent-reported. GitHub CI independently verifies the branch where configured. A credential or publication error preserves the checkout. Inspect the diff, then resume the task or retry publish in the recorded worktree.
- Use `~/.local/bin/github-flow health path1 path2` or Settings to see local state. Tracking counts use the last fetch. The PR link in the current chat shows CI status. An absent check is not a pass.
- Require explicit approval before merging the reviewed head. Verify the merged commit. Get separate approval before deploying. No command in github-flow merges, enables auto-merge, changes repository settings or deploys.
