"""One JSON exchange per invocation, using the installed Garage virtual environment."""

import io
import os
import re
import sys
import json
import shutil
import asyncio
import sqlite3
import contextlib
import subprocess
from pathlib import Path
from datetime import datetime, timezone


# Use the tested Python Garage snapshot packaged with this app, never a checkout
# selected by the user. Dependencies still come from the uv tool interpreter.
engine = Path(__file__).resolve().parent / "engine"
if engine.is_dir():
    sys.path.insert(0, str(engine))

import httpx
from dotenv import load_dotenv

from garage import cli, github_flow
from garage_sdk import scrub_text, redact_text
from garage.github import GitHubIssues
from garage.report import DEFAULT_REQUEST_ATTRIBUTION, quote_request, render_request_body, render_request_title
from garage.tracker import IssueRecord
from garage_sdk.api import MAX_REQUEST_CHARS, SubmitWork
from garage.approval import describe
from garage.dispatch import OUTPUT_SCHEMA, build_fix_prompt
from garage.projects import load_projects
from garage.requests import Request
from garage.agents.local import LocalAgent, LocalCapacityError


class Refused(Exception):
    pass


def require(ok, message):
    if not ok:
        raise Refused(message)


def git(path, *args):
    try:
        return subprocess.check_output(
            ["/usr/bin/git", "-C", str(path), *args],
            stderr=subprocess.DEVNULL,
            env={k: os.environ[k] for k in ("HOME", "PATH")},
            timeout=4,
            text=True,
        ).strip()
    except (OSError, subprocess.SubprocessError):
        return ""


def checkout(path, repo, base):
    if not path or not (Path(path) / ".git").exists():
        return False
    origin = git(path, "remote", "get-url", "origin").removesuffix(".git").lower()
    if repo and origin not in (
        "https://github.com/" + repo,
        "git@github.com:" + repo,
        "ssh://git@github.com/" + repo,
    ):
        return False
    return bool(git(path, "rev-parse", "--verify", "--end-of-options", "refs/heads/" + base))


def configured():
    file = Path(os.getenv("GARAGE_PROJECTS") or "~/.garage/projects.toml").expanduser()
    return load_projects(file) if file.is_file() else []


def projects():
    rows = []
    for s in configured():
        path = s.local_repo_path
        branch = s.manifest.dispatch.base_branch
        if path and not (path / ".git").exists():
            nested = path / (s.repo.split("/")[-1] + "-python")
            if checkout(nested, s.repo, branch):
                path = nested
        rows.append(
            dict(
                name=s.project,
                repo=s.repo,
                path=str(path or ""),
                base=branch,
                agent=s.manifest.dispatch.agent,
                triage=s.needs_approval,
                dispatch=s.dispatch,
                github=bool(s.github_token),
                devin=bool(s.devin_api_key and s.devin_org_id),
                checks=s.manifest.build.check,
            )
        )
    return rows


def settings(q):
    for s in configured():
        if (s.project, s.repo) == (q["name"], q["repo"]):
            return s
    raise Refused("Project configuration changed. Refresh connections.")


def ledger(s):
    path = s.dispatch_ledger
    if not path.exists():
        return {}
    return {r["issue"]: r for r in json.loads(path.read_text())["records"] if r.get("project") in (s.project, None)}


def inbox(s):
    path = s.data_dir / "garage.db"
    if not path.exists():
        return []
    runs = ledger(s)
    rows = []
    # Store.__init__ migrates schemas. Reading must never upgrade the live database.
    with contextlib.closing(sqlite3.connect(path.resolve().as_uri() + "?mode=ro", uri=True)) as db:
        db.row_factory = sqlite3.Row
        for item in db.execute("SELECT * FROM items WHERE project=? ORDER BY created_at DESC", (s.project,)):
            if s.repo not in [r["full_name"] for r in json.loads(item["repos"])]:
                continue
            number = item["issue_number"]
            record = runs.get(number) or json.loads(item["run"] or "null") or {}
            audit = []
            for event in db.execute(
                "SELECT at,client,action,detail FROM audit WHERE item_id=? ORDER BY id", (item["id"],)
            ):
                action = describe({**event, "detail": json.loads(event["detail"])})
                audit.append(event["at"][:16].replace("T", " ") + " UTC   " + action)
            rows.append(
                dict(
                    item=item["id"],
                    text=item["text"],
                    issue=number,
                    state=item["state"],
                    author=item["submitted_by"],
                    sourceLogin=(json.loads(item["source"] or "null") or {}).get("channel")
                    if item["submitted_by"] == "github"
                    else None,
                    created=datetime.fromisoformat(item["created_at"]).timestamp(),
                    status=record.get("status") or record.get("state"),
                    outcome=record.get("outcome"),
                    pr=record.get("pr_url"),
                    prState=record.get("pr_state"),
                    session=record.get("session_url"),
                    summary=record.get("summary"),
                    failure=record.get("failure"),
                    audit=audit,
                )
            )
    return rows


async def check_prompt(s, issue, expected):
    prompt = build_fix_prompt(issue, s.repo, s.manifest)
    body = prompt.partition("<<<\n")[2].partition("\n>>>")[0]
    require(expected in body, "Garage would change the dispatch text. Review for private data.")
    # A running pre-fix dispatcher still uses the telemetry preview for the body.
    # No text, credentials, or project names go to this loopback capability probe.
    if expected in scrub_text(issue.body):
        return
    try:
        async with httpx.AsyncClient(trust_env=False, timeout=2) as http:
            response = await http.get(f"http://127.0.0.1:{s.port}/api/health")
            response.raise_for_status()
            health = response.json()
        compatible = health.get("full_request_chars") == MAX_REQUEST_CHARS and s.project in health.get("projects", [])
    except (httpx.HTTPError, ValueError, TypeError, AttributeError):
        compatible = False
    require(
        compatible,
        "The running Garage service has not confirmed long-request support for this project. "
        "Activate the local update before filing or approving. Your draft is safe.",
    )


async def preview(s, text):
    require(s.manifest.dispatch.agent == "devin", "This project does not dispatch to Devin.")
    require(s.needs_approval, "This project skips triage. Garage for Mac only files proposed issues.")
    require(s.github_token, "Garage has no GitHub token configured.")
    require(
        len(text) <= MAX_REQUEST_CHARS,
        f"Garage accepts {MAX_REQUEST_CHARS:,} characters including context. The draft is unchanged.",
    )
    require("\r" not in text, "Convert carriage returns to line feeds before filing. The draft is unchanged.")
    require(redact_text(text) == text, "Garage would redact private data in this request. Review the selected text.")
    # The #40 brief quotes examples of future plan delimiters and a placeholder.
    # Never permit real attempt, routing, or numeric priority markers.
    prose = re.sub(r"`<!-- garage-(?:plan:(?:start|end)|priority: N) -->`", "", text)
    require(not re.search(r"<!--\s*(?:garage|factory)-", prose, re.I), "Remove Garage control markers before filing.")
    SubmitWork(id="preview", text=text, project=s.project, repo=s.repo)
    now = datetime.now(timezone.utc)
    request = Request(id="item_" + "a" * 16, request=text, created_at=now, project=s.project, repository=s.repo)
    body = render_request_body(
        request, s.manifest.report.request_attribution or DEFAULT_REQUEST_ATTRIBUTION, needs_approval=True
    )
    issue = IssueRecord(number=1, url="preview", title="Preview", state="open", body=body, labels=[], created_at=now)
    expected = "\n\n" + quote_request(text) + "\n\n"
    require(expected in body, "Issue renderer changed the request.")
    await check_prompt(s, issue, expected)


async def ask(s, text):
    await preview(s, text)
    output = io.StringIO()
    with contextlib.redirect_stdout(output):
        code = await cli._ask(s, text)
    match = re.search(r"^(item_[a-f0-9]+) saved", output.getvalue(), re.M)
    require(match, "No receipt. Refresh the inbox before considering another submission.")
    item = cli.Store(s.data_dir / "garage.db").get(match[1])
    require(item and item.text == text and item.project == s.project, "Inbox verification failed. Check Garage.")
    result = dict(item=item.id, state=item.state.value)
    if code or not item.issue:
        return dict(result, warning="Saved in Garage, but filing was not confirmed. Check the daily cap and inbox.")
    issue = await GitHubIssues(s.repo, s.github_token).get_issue(item.issue.number)
    require(
        issue and "\n\n" + quote_request(text) + "\n\n" in issue.body,
        "Issue filed but the full request could not be verified. Inspect the issue before approving.",
    )
    await check_prompt(s, issue, "\n\n" + quote_request(text) + "\n\n")
    return result


async def issue_policy(s, mode=None):
    require(s.needs_approval, "This project has triage disabled.")
    async with httpx.AsyncClient(base_url=f"http://127.0.0.1:{s.port}", trust_env=False, timeout=5) as http:
        if mode is not None:
            require(mode in ("ask", "auto", "full-access"), "Unknown approval mode.")
            response = await http.post("/api/approvals/mode", params={"project": s.project, "mode": mode}, json={})
            require(response.is_success, "Garage could not change this project's approval mode.")
        response = await http.get("/api/approvals")
        require(response.is_success, "Update the local Garage service to use issue approvals.")
        policy = next((p for p in response.json()["policies"] if p["project"] == s.project), None)
        require(policy is not None, "The running Garage service does not serve this project.")
        return {"issuePolicy": policy}


async def decide(s, q):
    require(s.github_token, "Missing Garage GitHub token.")
    row = next((x for x in inbox(s) if x["item"] == q["item"]), None)
    require(
        row
        and row["state"] == "awaiting_approval"
        and row["issue"]
        and row["issue"] == q["issue"]
        and row["text"] == q["text"],
        "This request changed. Refresh the inbox.",
    )
    issue = await GitHubIssues(s.repo, s.github_token).get_issue(row["issue"])
    require(
        issue
        and issue.state == "open"
        and "garage:proposed" in issue.labels
        and not {"garage:fixing", "garage:ready-for-fix"}.intersection(issue.labels),
        "This issue is no longer proposed. Refresh the inbox.",
    )
    approve = q["op"] == "approve"
    if approve:
        if issue.marker("request") == row["item"]:
            expected = quote_request(row["text"])
            original = Request(
                id=row["item"],
                request=row["text"],
                repository=s.repo,
                project=s.project,
                created_at=datetime.fromtimestamp(row["created"], timezone.utc),
            )
            template = render_request_body(
                original,
                s.manifest.report.request_attribution or DEFAULT_REQUEST_ATTRIBUTION,
                needs_approval=True,
            )
            title = render_request_title(row["text"])
            require(
                issue.title == title
                and issue.body.rstrip() == template.rstrip()
                and "\n\n" + expected + "\n\n" in issue.body,
                "Filed text differs from the inbox. Inspect the issue.",
            )
        else:
            require(
                (issue.title + "\n\n" + issue.body).strip() == row["text"],
                "Issue content differs from the inbox. Review on GitHub.",
            )
            expected = issue.body.strip()
        await check_prompt(s, issue, expected)
    if approve and q.get("approveSession") is True:
        # Only the running server can hold a session grant. Never send Keychain credentials to it.
        require(re.fullmatch(r"item_[a-f0-9]+", row["item"]), "Invalid Garage item.")
        async with httpx.AsyncClient(trust_env=False, timeout=30) as http:
            response = await http.post(f"http://127.0.0.1:{s.port}/api/items/{row['item']}/approve-session", json={})
        require(
            response.is_success and response.json().get("state") == "approved",
            "Session approval was not confirmed. Refresh the inbox and check the Garage service.",
        )
        return {}
    code = await cli._decide([s], row["item"], s.project, approve)
    require(code == 0, "Garage declined the operation. Refresh the inbox.")
    return {}


def executable(agent):
    name = {"codex": "codex", "claude-code": "claude"}[agent]
    return shutil.which(os.getenv("GARAGE_" + name.upper() + "_PATH") or name)


def runner(q):
    data = Path(os.getenv("GARAGE_DATA_DIR", "~/.garage")).expanduser().resolve()
    agent = q["agent"]
    return LocalAgent(
        agent,
        Path(q["path"]),
        data,
        base_branch=q["base"],
        cli_path=executable(agent),
        no_push=True,
        model=os.getenv("GARAGE_LOCAL_MODEL"),
        allowed_tools=os.getenv("GARAGE_CLAUDE_ALLOWED_TOOLS", "Read,Edit,Write,Bash,Glob,Grep"),
        timeout_s=cli.parse_duration(os.getenv("GARAGE_LOCAL_TIMEOUT", "1h")).total_seconds(),
        max_concurrent=int(os.getenv("GARAGE_LOCAL_MAX_CONCURRENT", "2")),
    )


def live_workspace(q):
    """Prepare an isolated checkout only after explicit review. Never execute the prompt here."""
    agent = runner(q)
    previous = q.get("workspaceID")
    key = previous or q["id"].replace("-", "").lower()
    require(re.fullmatch("[0-9a-f]{32}", key), "Invalid Codex workspace identifier.")
    tree = agent.data_dir / "worktrees" / key
    branch = "garage/" + key
    source = github_flow.Workflow(Path(q["path"]))
    target = None
    if not previous and q.get("workflow") is True and source.mode() == "draft":
        target = source.fetch()
    if not previous:
        tree.parent.mkdir(parents=True, exist_ok=True)
        try:
            subprocess.run(
                [
                    "/usr/bin/git",
                    "-C",
                    q["path"],
                    "worktree",
                    "add",
                    "-b",
                    branch,
                    str(tree),
                    target[1] if target else "refs/heads/" + q["base"],
                ],
                check=True,
                capture_output=True,
                timeout=40,
                env={k: os.environ[k] for k in ("PATH", "HOME", "GIT_TERMINAL_PROMPT") if k in os.environ},
            )
        except (subprocess.SubprocessError, OSError):
            raise Refused("Could not create the Codex worktree. Check Git and available disk space.") from None
    common = git(q["path"], "rev-parse", "--path-format=absolute", "--git-common-dir")
    require(
        common
        and not tree.is_symlink()
        and (tree / ".git").is_file()
        and git(tree, "rev-parse", "--path-format=absolute", "--git-common-dir") == common
        and git(tree, "branch", "--show-current") == branch,
        "The previous Codex worktree or branch is unavailable. Inspect it or start a fresh session.",
    )
    flow = github_flow.Workflow(tree)
    if target:
        flow.enroll(*target)
    managed = bool(q.get("workflow") and flow.record.exists() and flow.mode() == "draft" and flow.repo == source.repo)
    if managed:
        flow.context()
        require(
            not flow.git("status", "--porcelain"), "Pending edits in this worktree. Review them or start a new chat."
        )
    return dict(worktree=str(tree), executable=executable("codex"), model=agent.model, managed=managed)


async def local(q):
    agent = runner(q)
    text = q["text"]
    require(executable(q["agent"]), "Harness executable not found.")
    require(checkout(q["path"], q["repo"], q["base"]), "Check the checkout, origin and local base branch.")
    require(not q["base"].startswith("-"), "Invalid base branch.")
    require(len(text.encode()) <= 98304, "Local handoffs accept up to 96 KiB. The complete draft remains here.")
    # Never let Garage service credentials reach the CLI, its worker, or git.
    # A leading dash could be interpreted as a CLI option instead of prompt text.
    prompt_text = ("Request\n" if text.startswith("-") else "") + text
    if q.get("workflow") is True and github_flow.Workflow(Path(q["path"])).mode() == "draft":
        agent.native_workflow = True
    created = await agent.create_session(
        prompt_text,
        title="Garage work " + q["id"][:8],
        tags=["project:" + q["name"]],
        structured_output_schema=OUTPUT_SCHEMA,
    )
    run = created.session_id
    prompt = (agent.data_dir / "runs" / run / "prompt.txt").read_bytes()
    require(
        prompt.startswith(prompt_text.encode() + b"\n\nWork only in "),
        "Run started but its saved prompt differs. Inspect Garage runs.",
    )
    return dict(run=run, state="working", worktree=str(agent.data_dir / "worktrees" / run))


async def poll(q):
    agent = runner(q)
    run = q["run"]
    require(re.fullmatch("[0-9a-f]{32}", run), "Invalid run identifier.")
    meta = json.loads((agent.data_dir / "runs" / run / "run.json").read_text())
    require(
        meta["no_push"] is True
        and meta["agent"] == q["agent"]
        and meta["branch"] == "garage/" + run
        and meta["worktree"] == str(agent.data_dir / "worktrees" / run)
        and meta["title"] == "Garage work " + q["id"][:8],
        "Run mismatch. Automatic polling stopped.",
    )
    state = await agent.get_session(run)
    result = state.structured_output or {}
    return dict(
        state=str(state.status),
        summary=result.get("summary"),
        tests=result.get("test_result"),
        risk=result.get("risk"),
        reviewURL=result.get("pr_url"),
    )


async def fetch_context(q):
    """One explicit, bounded read. No project, conversation or draft is sent."""
    c = q["connector"]
    kind = c["kind"]
    ref = q.get("resource", "").strip()
    key = q.get("credential", "")
    if kind == "github":
        key = key or os.getenv("GARAGE_GITHUB_TOKEN", "")
        require(key, "Save a GitHub token before reading an issue.")
        match = re.fullmatch(
            r"(?:https://github\.com/)?([A-Za-z0-9_-]+)/([A-Za-z0-9_.-]+)(?:#|/(?:issues|pull)/)([1-9][0-9]*)/?",
            ref,
        )
        require(match and match[2] not in (".", ".."), "Enter owner/repository#123 or a GitHub issue or PR URL.")
        repo = f"{match[1]}/{match[2]}"
        url = f"https://api.github.com/repos/{repo}/issues/{match[3]}"
    elif kind == "devin":
        key = key or os.getenv("DEVIN_API_KEY", "")
        org = c.get("organization") or os.getenv("DEVIN_ORG_ID", "")
        require(key and re.fullmatch(r"[\w-]{1,128}", org, re.ASCII), "Save a Devin key and organization ID first.")
        match = re.fullmatch(r"(?:https://app\.devin\.ai/sessions/)?([A-Za-z0-9_-]{1,160})/?", ref)
        require(match, "Enter an existing Devin session ID or session URL.")
        url = f"https://api.devin.ai/v3/organizations/{org}/sessions/{match[1]}"
    elif kind == "custom":
        target = httpx.URL(c["endpoint"])
        require(
            target.scheme == "https"
            and target.host
            and not target.userinfo
            and not target.query
            and not target.fragment
            and "\\" not in c["endpoint"],
            "Use a plain HTTPS endpoint.",
        )
        url = str(target)
    else:
        raise Refused("Unknown connector.")
    if c.get("hasKey"):
        require(q.get("credential"), "The Keychain credential is unavailable.")
    headers = {"Accept": "application/json, text/plain, text/markdown", "Accept-Encoding": "identity"}
    if key:
        headers["Authorization"] = "Bearer " + key
    try:
        async with httpx.AsyncClient(timeout=12, trust_env=False, follow_redirects=False) as client:
            async with client.stream("GET", url, headers=headers) as response:
                if response.is_redirect:
                    raise Refused("Redirect blocked. Use the final HTTPS address.")
                require(
                    response.is_success,
                    f"Read failed (HTTP {response.status_code}). Check the address and access permissions.",
                )
                mime = response.headers.get("content-type", "").split(";")[0].lower()
                require(
                    mime in ("application/json", "text/plain", "text/markdown") or mime.endswith("+json"),
                    "Expected JSON, plain text or Markdown.",
                )
                payload = bytearray()
                async for chunk in response.aiter_bytes():
                    require(
                        len(payload) + len(chunk) <= 262144,
                        "Response exceeds 256 KiB. Choose a smaller resource.",
                    )
                    payload.extend(chunk)
        raw = payload.decode("utf-8")
        if kind == "github":
            issue = json.loads(raw)
            title = f"{repo} #{match[3]} · {issue['title']}"
            body = f"{issue['state']}\n\n{issue.get('body') or ''}"
        elif kind == "devin":
            session = json.loads(raw)
            title = session.get("title") or f"Devin · {match[1]}"
            summary = (session.get("structured_output") or {}).get("summary") or session.get("status_detail") or ""
            body = f"{session['status']}\n\n{summary}"
        else:
            title = c["name"]
            body = raw
        require(body.strip(), "This source returned no readable content.")
        require(
            not key or (key not in body and key not in title),
            "Response contains the connector credential. Import blocked.",
        )
        return dict(title=redact_text(title), content=redact_text(body))
    except (httpx.HTTPError, ValueError, KeyError, TypeError, AttributeError):
        raise Refused("Could not read this source. Check its address, permissions and response format.") from None


async def handle(q):
    op = q["op"]
    if op == "workflowSettings":
        cfg = github_flow.read_settings()
        repo = ""
        if q.get("path"):
            try:
                repo = github_flow.Workflow(Path(q["path"])).repo
            except github_flow.FlowError:
                pass
        if q.get("scope"):
            mode = q["workflowMode"]
            require(mode in ("draft", "local", "inherit"), "Invalid mode.")
            if q["scope"] == "global":
                require(mode != "inherit", "Choose a default.")
                if not cfg["owner"]:
                    cfg["owner"] = github_flow.run(Path.home(), "gh", "api", "user", "--jq", ".login")
                cfg["mode"] = mode
            else:
                require(repo and repo == q["workflowRepo"], "Project remote changed.")
                if mode == "inherit":
                    cfg["projects"].pop(repo, None)
                else:
                    cfg["projects"][repo] = mode
            github_flow.save(github_flow.config_path(), cfg)
        return dict(
            workflowSettings=dict(
                owner=cfg["owner"], mode=cfg["mode"], repo=repo, override=cfg["projects"].get(repo, "inherit")
            )
        )
    if op == "workflowHealth":
        flow = github_flow.Workflow(Path(q["path"]))
        row = flow.health()
        return dict(
            summary=f"{flow.repo or 'No GitHub origin'} · {row['branch']} · "
            + ("Local edits" if row["dirty"] else "Clean")
            + (f" · {row['ahead']} ahead, {row['behind']} behind" if row["upstream"] else " · No tracking branch")
            + (" · Draft PR" if flow.mode() == "draft" else " · Local only")
        )
    if op == "workflowChecks":
        return dict(summary=github_flow.Workflow(Path(q["path"])).checks(q["resource"]))
    if op == "workflowFinish":
        key = q.get("workspaceID") or q["id"].replace("-", "").lower()
        require(re.fullmatch("[a-f0-9]{32}", key), "Invalid workspace.")
        tree = runner(q).data_dir / "worktrees" / key
        flow = github_flow.Workflow(tree)
        source = github_flow.Workflow(Path(q["path"]))
        require(
            not tree.is_symlink()
            and flow.root == tree
            and flow.repo == source.repo
            and flow.git("branch", "--show-current") == "garage/" + key
            and flow.git("rev-parse", "--path-format=absolute", "--git-common-dir")
            == source.git("rev-parse", "--path-format=absolute", "--git-common-dir"),
            "Workspace changed.",
        )
        require(flow.mode() == "draft", "Publication disabled.")
        url = flow.finish(q["id"].replace("-", "").lower())
        return (
            dict(reviewURL=url)
            if url.startswith("https://")
            else dict(warning=url if url.startswith("Local") else None)
        )
    if op == "readConnector":
        return await fetch_context(q)
    if op == "folder":
        path = q["path"]
        require(Path(path).is_dir() and os.access(path, os.R_OK | os.X_OK), "Choose an accessible folder.")
        repo = q.get("repo", "")
        base = q["base"] if repo else git(path, "branch", "--show-current")
        ready = bool(base and checkout(path, repo, base))
        if repo:
            require(
                ready,
                "This checkout needs the project's GitHub origin and local base branch. The previous folder is unchanged.",
            )
        return dict(
            base=base if ready else None,
            ready=ready,
            warning=None if ready else "Folder saved. Local runs require a Git checkout with a committed branch.",
        )
    if op == "scan":
        try:
            rows = projects()
            warning = None
        except Exception:
            rows, warning = [], "Could not load Garage projects. Check ~/.garage/projects.toml."
        return dict(
            projects=rows,
            githubConfigured=bool(os.getenv("GARAGE_GITHUB_TOKEN")),
            devinConfigured=bool(os.getenv("DEVIN_API_KEY") and os.getenv("DEVIN_ORG_ID")),
            codex=bool(executable("codex")),
            claude=bool(executable("claude-code")),
            warning=warning,
        )
    if op == "issuePolicy":
        return await issue_policy(settings(q), q.get("issueMode"))
    if op == "sync":
        return dict(items=inbox(settings(q)) if q["repo"] else [], ready=checkout(q["path"], q["repo"], q["base"]))
    if op in ("approve", "decline"):
        return await decide(settings(q), q)
    if op == "poll":
        return await poll(q)
    text = q["text"]
    require(text.strip() and "\0" not in text, "Enter a request without null characters.")
    require(
        not re.search(
            r"(?i)(?:\b(?:sk-|gh[pousr]_|github_pat_|gar_|AKIA)[\w-]{12,}|-----BEGIN [^\n]*PRIVATE KEY|\b(?:bearer\s+|(?:password|api_key|token)\s*[:=]\s*)\S{6,})",
            text,
        ),
        "Possible credential in the handoff. Remove it before sending.",
    )
    if op in ("preview", "codexWorkspace"):
        if q["agent"] == "devin":
            await preview(settings(q), text)
        else:
            require(executable(q["agent"]), "Install this harness or check its path.")
            require(checkout(q["path"], q["repo"], q["base"]), "Check checkout, GitHub origin and local branch.")
            require(len(text.encode()) <= 98304, "Local handoffs accept up to 96 KiB. Draft retained.")
        if op == "codexWorkspace":
            require(q["agent"] == "codex", "Expected Codex.")
            return live_workspace(q)
        return {}
    if op == "send":
        return await ask(settings(q), text) if q["agent"] == "devin" else await local(q)
    raise Refused("Unknown operation.")


def main():
    os.umask(0o077)
    q = json.load(sys.stdin)
    allowed = dict(os.environ)
    load_dotenv(Path.home() / ".garage" / ".env")
    # Cache settings only for the adapter. Restore the clean launch environment before children.
    config = dict(os.environ)
    os.environ.clear()
    os.environ.update(allowed)
    for key, value in config.items():
        if key.startswith(("GARAGE_LOCAL_", "GARAGE_CLAUDE_", "GARAGE_CODEX_")) or key in (
            "GARAGE_DATA_DIR",
            "GARAGE_PROJECTS",
            "GARAGE_PORT",
        ):
            os.environ[key] = value
    if q["op"] in ("readConnector", "scan", "sync", "approve", "decline") or q.get("agent") == "devin":
        for key in (
            "GARAGE_GITHUB_TOKEN",
            "DEVIN_API_KEY",
            "DEVIN_ORG_ID",
            "GARAGE_DISPATCH",
            "GARAGE_INTAKE",
            "GARAGE_REPORT",
            "GARAGE_MAX_NEW_ISSUES_PER_DAY",
        ):
            if key in config:
                os.environ[key] = config[key]
    if q["op"] in ("approve", "decline") or (q["op"] in ("send", "preview") and q.get("agent") == "devin"):
        if q.get("credential"):
            os.environ["GARAGE_GITHUB_TOKEN"] = q.pop("credential")
        elif q["op"] == "preview" and q.get("connector", {}).get("hasKey"):
            # Preview only formats the request. Read the key on confirmation.
            os.environ["GARAGE_GITHUB_TOKEN"] = "preview-only"
    with contextlib.redirect_stdout(io.StringIO()):
        return asyncio.run(handle(q))


if __name__ == "__main__":
    try:
        response = main()
    except (Refused, github_flow.FlowError) as e:
        response = {"error": str(e)}
    except LocalCapacityError:
        response = {"error": "All local execution slots are busy."}
    except Exception as e:
        response = {
            "error": f"Garage could not confirm the operation ({type(e).__name__}). Check the inbox or runs before retrying."
        }
    print(json.dumps(response))
