# Garage for Mac releases

Work in the combined GitHub repository. Open the repository root as the project. Standalone Mac source snapshots without a GitHub origin remain local. Run `uv sync --locked` at the root before local tests. The engine and Mac app come from the same checkout.

1. In a feature worktree run `./GarageMac/test.sh` and `./GarageMac/test-window.sh`. Commit the reviewed files, then run `./GarageMac/release.py preview`. This records the clean commit and opens the offline purple app. Keep the worktree until deployment.
2. Validate in Garage Dev. Use the [shared workflow](../docs/github-workflow.md) to publish a draft PR. Review CI and request approval before merging.
3. After merging, obtain a separate deployment approval for the preview and target. Run `./GarageMac/release.py promote`. For an existing installation set GARAGE_INSTALL_DIR to the containing directory of the green app. Otherwise the target is build/GarageMac/Garage.app in the primary checkout.
4. The script verifies the preview and GitHub main have identical Git trees, runs both tests and checks the bundled engine. It does not merge, publish or activate the service. If the merged source differs, validate a fresh preview first.
5. Production checks for a restart after active turns and sheets finish. To roll back, quit after active turns finish, preserve the current bundle and restore Garage.previous from the release folder beside the app. Verify with codesign --verify --strict before reopening.
