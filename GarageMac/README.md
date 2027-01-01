# Garage for Mac

Use the production Garage app for everyday work. In **Garage for Mac**, request a Dev preview, test it, then say **Promote Garage Dev to production**. See [the release workflow](DEVELOPMENT.md).

## Codex permissions in 1.4

Choose **Codex** in a chat. Click **Ask for approval** under the composer to change how the next run handles requests. Set a project default in **Settings → Execution**. A chat keeps its own selection until you choose **Use project default**.

- **Ask for approval** keeps the existing behavior for untrusted commands. **Read-only** asks before exceeding read access.
- **Auto** allows workspace edits and commands. You still review requests for more access. **Approve for me** lets Codex review eligible requests.
- **Never ask** denies requests to exceed the workspace sandbox. **Full access** disables sandboxing and prompts after you confirm the change.

When available, **Approve for this session** lasts until the current Codex process ends. Garage starts a new process for each run, including when you resume a chat. The **…** menu shows any persistent rules offered by Codex and asks for confirmation before saving one.

In Garage Dev, use **Settings → Execution → Try an approval** to practice with a sample command. Garage Dev blocks live agent execution. Its issue approval menu is a separate offline example and does not change the running service.

## Production

This is a native Apple silicon app for macOS 14 and later, signed locally. You can move the bundle. Leave the Python installation and project checkouts in place.

## Projects and chats

Press **⇧⌘N** to create a named project with an optional working folder. Click its name and press **⌘N** for each new chat. The sidebar groups chats under their project. Search looks across projects. Use the **…** menu on a project or chat to rename it. Renaming a configured project keeps its Garage routing name and repository intact.

Use **Move chat** for a draft or a finished local conversation. Its history moves intact. The next draft drops memory selections, earlier-turn selections and branch continuation so it starts in the destination project. Active or GitHub-linked work stays in its original project.

Press **⌘O** to open a folder as a project. Use **Settings → Workspace** to change or detach a project's working folder, set the starting location of the folder picker and choose Codex or Claude Code for new chats. Detaching leaves files on disk. Local runs need a Git checkout with a committed branch. Garage creates an isolated worktree from that branch. Configured projects require the matching GitHub origin and local base branch.

## Interactive Codex

Sign in once through the installed Codex CLI. Choose a project with a Git checkout, select **Codex**, enter the request and press **⌘Return**. Inspect the selected context and confirm **Start Codex**. Garage starts a local App Server process over standard input and output for each turn. It uses your existing Codex account and can consume paid usage.

- Watch streamed text, commands, recent terminal output and file activity. Turn off **Follow** to read earlier messages. The live feed keeps the latest 100 events and shows a short tail of command output. Garage saves the answer and activity summaries. Raw command output and approval details are transient in Garage. Codex manages its own local thread history.
- You can switch chats while Codex works. **Review Codex approval** returns to a waiting chat. Read the command, location and reason. **Approve once** applies to that request only. **Decline** lets Codex choose another approach. Trusted commands and sandboxed writes can run without a prompt. Approval can allow execution outside the sandbox. Unsupported requests are rejected.
- Use **Interrupt** to stop the active turn. Wait for **Interrupted**. If the connection fails, inspect the worktree before continuing. Partial edits remain. Keep Garage open during execution. After an unexpected quit, Garage marks the turn disconnected and never resubmits it automatically.
- Reopen the same chat, type a follow-up, leave **Resume Codex conversation** on and confirm **Resume Codex**. This reuses the saved native thread and uncommitted worktree across app launches. Prior context remains available to Codex even if you uncheck a note. Turn off Resume or start a new chat for a clean thread and new worktree. Garage checks repository and branch identity before reuse. Sessions created in other products or by earlier CLI-only builds are not imported.
- By default the app requests workspace-write sandboxing, restricted network access and user review of untrusted commands. It stops before the turn if the server does not confirm the expected configuration. See Settings → GitHub workflow for automatic draft pull requests. The live client runs separately from Garage’s detached Python supervisor and its timeout and concurrency limits.

## Connections

Open **Settings** with **⌘,**. Under **Execution**, check local CLI availability and project dispatch rules. Under **Connectors**, choose a source.

- **GitHub** accepts a personal access token and can read an issue or pull request by URL or `owner/repo#123`. Confirmed issue filings and approval decisions also use this token. A read-only token cannot perform those writes.
- **Devin** accepts an API key and organization ID. Fetch an existing session by ID or URL to read its status and available summary. New work requires a configured Garage project with Devin dispatch and triage approval.
- **Add connector** accepts a name, a trusted HTTPS endpoint and an optional bearer token. It performs a read-only GET on demand. It accepts UTF-8 text, Markdown or JSON up to 256 KiB. Redirects, URL credentials, query strings and fragments are blocked. Keep secrets out of the address and name.

Use **Fetch & preview** to check access. No draft, project history or memory is included in that request. Review or edit the result, then save it as an unpinned project note or explicitly attach it to the current draft. Select Devin before attaching anything intended for Devin.

App keys live in the login Keychain. Connector names, addresses, organization IDs, sharing choices and workspace defaults live in `Connectors.json` next to `Workspace.json`. Without an app key, built-in connectors can use Garage's existing environment settings. Removing a key leaves imported notes intact.

**Use this key for background dispatch** is off by default and applies to all configured projects. Only the updated service reads this choice, at startup. Enable it separately for GitHub or Devin if needed, then follow the activation steps below. macOS may ask for Keychain access. Changing or removing a shared key requires another service restart. An unreadable opted-in key leaves that credential unavailable. Turning sharing off restores the environment fallback after restart.

## Enable long requests

Open `Activate-Garage.command` in this directory and type `activate` when ready to resume live polling.
It installs the two locally built Garage wheels offline, restarts the existing LaunchAgent, and checks
its loopback health response. Existing approved work can start on restart. No project, token or
LaunchAgent settings are rewritten. Running `./Activate-Garage.command --stage-only` installs to a
separate test directory and leaves the service alone.

For a long Devin request, choose Devin first, then explicitly select notes under **Context**.
Review the full request and attached memory before filing a potentially public GitHub issue.
The app checks the running service's long-request capability before filing and approval whenever an
older dispatcher could lose text. A missing capability leaves the draft intact.
Older clipped issues, including #40, are not edited. To reuse an original request, open the inbox entry,
copy its full text into a fresh draft, and review existing work to avoid duplication.

## Daily use

1. Choose a configured Garage project in the sidebar for GitHub and Devin work, or open a local project for Codex and Claude Code.
2. Open a conversation, search by request, result or issue number, or press **⌘N**. The filter next to Projects shows pending approvals. The right sidebar holds editable project notes. Garage copies project check commands into a pinned note on first discovery.
3. Use **Context** to select memory and earlier requests with their results. New local requests include pinned notes. Claude Code follow-ups can include the last result and branch from its finished work. Codex resumes its own conversation by default. Imported inbox history is opt-in. Switching to Devin clears selected context. The review screen shows your entire outgoing text including selected notes. No note retrieval service runs.
4. Choose a harness and press **⌘Return** to review. Only the second button starts work or files an issue. A local CLI can send context to its provider, run commands, and consume paid usage. Both use isolated worktrees. The Claude Code supervisor may commit locally and adds worktree instructions and a structured result schema. Your uncommitted edits in the original folder are outside this worktree.
5. For a project configured with Devin and triage, filing creates a proposed GitHub issue. Review it before approving. Approval updates GitHub and may start paid work through the existing Garage service. Declining closes the issue. The app never merges or deploys. It reads local inbox, decision and dispatch records every 25 seconds while open. **⌘R** refreshes project discovery too. Issue, PR and session links show the live pages in your browser. A finished agent session does not establish a merge.
6. For local work, reopen the conversation to see the result and reveal the worktree in Finder. Reopening the app resumes monitoring for supervised Claude Code jobs. Claude Code follow-ups use a fresh CLI session with selected context. Interactive controls apply to Codex only. Worktrees remain on disk. If a receipt is missing, inspect Garage runs and the inbox before starting again. The app does not auto-resubmit.

## Dependencies and privacy

This build expects the existing uv Garage tool at `~/.local/share/uv/tools/garage/bin/python`. The adapter uses the installed dependencies and the app’s bundled copy of Python Garage for projects, the local supervisor, issue filing, prompt checks and approval decisions. It reads the existing `~/.garage/.env` configuration inside the adapter. Opening the app creates no tokens, HTTP listeners or background services. Open **⌘,** for local capability checks. The CLI search includes Homebrew, ~/.local/bin and nvm. Authenticate Codex and Claude Code separately through their own CLIs if needed. Configuration and executable detection cannot verify sign-in, service health or billing.

The existing projects file points to the briefs directory. The app detected the matching checkout in `../garage-python` by Git origin and base branch. It leaves the projects file alone. A local-only project can also be added without a projects file.

Drafts, notes, request snapshots and imported work are stored as owner-only, unencrypted JSON at `~/Library/Application Support/Garage for Mac/Workspace.json`. Garage itself retains its inbox, runs and logs under its configured data directory, normally `~/.garage`. Avoid entering secrets, including in drafts. A basic credential check cannot recognize everything. The adapter passes data over pipes and excludes Garage service credentials from the local worker environment. The Claude Code supervisor supplies the task as a CLI argument. Codex receives it over a private pipe. Only use trusted checkouts. Review context for private data and untrusted instructions, especially before filing to public repositories.

## Limits and verification

The local Python changes are based on main `ad276fd`. The previous installed version was `4b0348c`.
The app does not rely on PR #41. Upgrading to an older upstream release can remove long-request support.

Drafts are preserved in full. Local execution accepts 96 KiB of UTF-8 input. The patched Garage inbox accepts
30,000 Unicode code points including context. Review blocks text that would change under redaction or dispatch.
GitHub quotes each line of the request. The original remains in the local inbox. No test calls a paid provider.
`Tests/test_bridge.py` uses the original #40 brief with and without selected memory and decodes the actual
Devin POST body through a fake HTTP transport. Vendor limits and behavior beyond that boundary remain untested.

In `../garage-python`, run `uv sync --frozen` to prepare the test environment. Regenerate local installer wheels
after Python changes with `uv build --offline --wheel --all-packages --out-dir ../GarageMac/build/wheels`.

From this folder, with Apple command line tools installed, run `./build.sh` to rebuild, `./test.sh` for persistence and fake harness/GitHub tests, and `./test-window.sh` for a two-process SwiftUI fixture and screenshots. The latter needs a logged-in graphical session and uses Tests/fake-codex for streaming, approval, resume and interrupt checks. The fake supervisor test needs normal local process status access. No paid work or live mutations are part of these checks.
