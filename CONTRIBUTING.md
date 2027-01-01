# GitHub workflow

1. Fetch origin and start one focused branch or linked worktree from the current default branch. Check the repository URL and visibility. Keep existing drafts and unrelated edits separate.
2. Review the diff, stage only intended files, inspect the staged diff for secrets and run the relevant tests. Commit a working checkpoint. When publication is authorized, push the branch and open a draft pull request early so work is backed up.
3. Before merging, bring the branch up to date, review the complete diff and resolve failing checks. Record manual test results and deployment risks in the pull request. Merge through GitHub after authorization.
4. Fetch again and verify that the pull request is merged and the resulting commit is on the remote default branch. Keep unfinished worktrees. Report any local work that remains unpublished.
5. Deploy only on request. Record which commit is running, verify it, and retain a rollback copy. Report the pull request, merged commit, deployed revision and remaining work separately.

## Checks for Garage

Run `uv sync --locked`, `uv run ruff check .`, `uv run ruff format --check .`, `uv run mypy` and `uv run pytest -q` from the repository root. On a Mac, also run `./GarageMac/test.sh` and both build variants. Use `./GarageMac/test-window.sh` in a graphical session. Tests use fake agents. Do not activate the live service.

For other repositories, reuse the five steps and the [pull request template](.github/pull_request_template.md), replacing the checks with project-specific ones. A repository owner can enforce the workflow with a default-branch ruleset requiring pull requests and passing CI, blocking force pushes and branch deletion. Confirm check names before making them required.

See [Shared GitHub workflow](docs/github-workflow.md) for personal defaults, project overrides and Garage integration.
