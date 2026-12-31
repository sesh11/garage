# Building from the combined repository

Run `uv sync --locked` at the repository root, then `cd GarageMac`. Use `./build.sh` for Dev and `./build.sh production` for a staged production build. Both package the engine from this checkout. The local promotion instructions below require a primary checkout on develop-1.4 and a local main branch. Promotion does not publish to GitHub. Follow [the GitHub workflow](../CONTRIBUTING.md) separately.

# Releasing Garage from Garage

1. In the green Garage app, choose **Garage for Mac** and start a Codex chat for the feature. This project points at GarageMac on develop-1.4. The separate **garage** project is the Python service.
2. Ask for the change and a Dev preview. Garage commits the feature in the chat's linked worktree and runs `./release.py preview`. The purple app uses sample data, a separate Keychain namespace and offline dispatch. Return to the same green chat for revisions.
3. After checking the preview, say **Promote Garage Dev to production** in the green Garage for Mac project. The most recently recorded preview wins across chats. The command `./release.py promote` checks the revision, runs Swift, Python and two-launch window tests, builds the signed production app and compares its bundled engine with the preview. It advances develop-1.4 and main by fast-forward and installs at the primary checkout's `build/Garage.app`.
4. Wait for active Codex runs and sheets to close. Garage checks for an update every 25 seconds. If closed, open the green app at that path. Start a new chat for the next feature.

The scripts need a logged-in macOS session, Git, Swift, Python 3 and the sibling garage-python checkout with its .venv. Set GARAGE_PYTHON_ROOT if it lives elsewhere. A sandbox may request access to the shared checkout or desktop. The scripts leave the service, remote repositories and stored credentials alone. Choose the release version in Info.plist. GarageRevision identifies individual builds.

Keep preview worktrees until promotion. A changed preview, dirty primary checkout or divergent history needs review. Integrate the changes and validate a fresh preview before trying again. Plain ./build.sh builds a local Dev app without selecting it for release. ./build.sh production only stages a bundle.

## Recovery

Each replacement saves the previous bundle under build/release-*/Garage.previous. After active runs finish, quit Garage, move the current app aside and copy the desired backup back as build/Garage.app with ditto. Verify with codesign --verify --strict and reopen. This restores the app only. Preserve your workspace and Git history. Fix forward with a new preview.
