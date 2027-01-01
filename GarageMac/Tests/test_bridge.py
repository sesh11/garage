import io
import os
import sys
import json
import asyncio
import tempfile
import unittest
import contextlib
import subprocess
from pathlib import Path
from datetime import datetime, timezone
from unittest.mock import patch


sys.path.insert(0, str(Path(__file__).resolve().parents[1] / "Bridge"))
engine = Path(os.environ["GARAGE_PYTHON_ROOT"])
sys.path[:0] = [str(engine / "src"), str(engine / "packages/garage-sdk/src")]
import httpx
import garage_mac as bridge

from garage.report import LABELS


class GitHub:
    issues = {}

    def __init__(self, repo, token):
        assert token == "fake"
        self.repo = repo

    async def ensure_labels(self, *args):
        pass

    async def list_issues(self, *args):
        return list(self.issues.values())

    async def create_issue(self, title, body, labels):
        n = len(self.issues) + 1
        self.issues[n] = bridge.IssueRecord(
            number=n,
            title=title,
            body=body,
            labels=labels,
            state="open",
            url=f"https://github.com/{self.repo}/issues/{n}",
            created_at=datetime.now(timezone.utc),
        )
        return self.issues[n]

    async def get_issue(self, n):
        return self.issues[n]

    async def add_labels(self, n, labels):
        self.issues[n].labels.extend(labels)

    async def remove_label(self, n, label):
        self.issues[n].labels.remove(label)

    async def comment(self, *args):
        pass

    async def update_issue(self, n, **kwargs):
        self.issues[n].state = kwargs["state"]


class Tests(unittest.IsolatedAsyncioTestCase):
    def setUp(self):
        tmp = tempfile.TemporaryDirectory()
        self.addCleanup(tmp.cleanup)
        self.root = Path(tmp.name).resolve()
        self.repo = self.root / "src"
        self.repo.mkdir()
        self.f = self.root / "projects.toml"
        self.f.write_text('[[project]]\nname="fixture"\nrepo="test/repo"\nagent="devin"\n')
        self.enterContext(
            patch.dict(
                os.environ,
                dict(
                    HOME=str(self.root),
                    PATH="/usr/bin:/bin",
                    GARAGE_DATA_DIR=str(self.root / "data"),
                    GARAGE_GITHUB_TOKEN="fake",
                    GARAGE_PROJECTS=str(self.f),
                    GIT_CONFIG_NOSYSTEM="1",
                ),
                clear=True,
            )
        )
        GitHub.issues.clear()
        self.enterContext(patch.object(bridge, "GitHubIssues", GitHub))
        self.enterContext(patch.object(bridge.cli, "GitHubIssues", GitHub))
        self.transport = httpx.MockTransport(self.respond)
        self.enterContext(patch.object(httpx.AsyncClient, "_transport_for_url", return_value=self.transport))
        self.health = {"ok": True, "projects": ["fixture"], "full_request_chars": 30000}
        self.enterContext(contextlib.redirect_stdout(io.StringIO()))
        self.q = dict(
            name="fixture", repo="test/repo", agent="devin", op="send", text="Check the first line.\n\n第二行 🚀"
        )

    async def test_codex_workspace(self):
        def git(*args):
            subprocess.run(["/usr/bin/git", "-C", self.repo, *args], check=True, capture_output=True)

        git("init", "-b", "main")
        git(
            "-c",
            "user.name=Test",
            "-c",
            "user.email=test@example.invalid",
            "commit",
            "--allow-empty",
            "-m",
            "fixture",
        )
        os.environ["GARAGE_CODEX_PATH"] = str(Path(__file__).parent / "fake-codex")
        q = dict(
            op="codexWorkspace",
            path=str(self.repo),
            repo="",
            agent="codex",
            text="Hello",
            base="main",
            id="a" * 32,
        )
        response = await bridge.handle(q)
        tree = Path(response["worktree"])
        self.assertNotEqual(tree, self.repo)
        (tree / "pending").write_text("Keep me")
        q.update(workspaceID=q["id"], id="b" * 32)
        self.assertEqual(await bridge.handle(q), response)
        self.assertEqual((tree / "pending").read_text(), "Keep me")
        with self.assertRaises(bridge.Refused):
            await bridge.handle(dict(q, workspaceID="../other"))
        with self.assertRaises(bridge.Refused):
            await bridge.handle(dict(q, workspaceID="f" * 32))
        self.assertFalse((self.repo / "pending").exists())

    async def test_shared_workflow(self):
        def git(*args):
            return subprocess.check_output(["git", "-C", self.repo, *args], text=True).strip()

        git("init", "-b", "main")
        git("config", "user.name", "Test")
        git("config", "user.email", "test@example.invalid")
        git("commit", "--allow-empty", "-m", "base")
        sha = git("rev-parse", "HEAD")
        git("remote", "add", "origin", "git@github.com:example/project.git")
        flow = bridge.github_flow
        flow.save(flow.config_path(), {"owner": "example", "mode": "draft", "projects": {}})
        settings = dict(
            op="workflowSettings",
            path=str(self.repo),
            scope="repo",
            workflowRepo="example/project",
            workflowMode="local",
        )
        self.assertEqual((await bridge.handle(settings))["workflowSettings"]["override"], "local")
        self.assertEqual(flow.Workflow(self.repo).mode(), "local")
        settings["workflowMode"] = "inherit"
        await bridge.handle(settings)
        self.assertEqual(flow.Workflow(self.repo).mode(), "draft")
        os.environ["GARAGE_CODEX_PATH"] = str(Path(__file__).parent / "fake-codex")
        q = dict(
            op="codexWorkspace",
            path=str(self.repo),
            repo="",
            agent="codex",
            text="Feature",
            base="main",
            id="a" * 32,
            workflow=True,
        )
        with patch.object(flow.Workflow, "fetch", return_value=("main", sha)):
            response = await bridge.handle(q)
        self.assertTrue(response["managed"])
        tree = Path(response["worktree"])
        (tree / "feature.txt").write_text("work")
        (tree / (".garage-review-" + q["id"] + ".json")).write_text(
            json.dumps({"title": "Feature", "files": ["feature.txt"], "tests": "passed"})
        )
        with patch.object(
            flow.Workflow, "publish", return_value="https://github.com/example/project/pull/1"
        ) as publish:
            receipt = await bridge.handle(dict(q, op="workflowFinish"))
            self.assertTrue(receipt["reviewURL"].endswith("/1"))
            publish.assert_called_once()
        self.assertFalse((self.repo / "feature.txt").exists())
        self.assertFalse(flow.Workflow(tree).health()["dirty"])
        with patch.object(flow.Workflow, "fetch") as fetch:
            local = await bridge.handle(dict(q, id="b" * 32, workflow=False))
            self.assertFalse(local["managed"])
            fetch.assert_not_called()

    async def test_folder_choices(self):
        folder = dict(op="folder", path=str(self.repo))
        result = await bridge.handle(folder)
        self.assertFalse(result["ready"])
        self.assertIsNone(result["base"])
        with self.assertRaises(bridge.Refused):
            await bridge.handle(dict(folder, repo="test/repo", base="main"))

        def git(*args):
            subprocess.run(["/usr/bin/git", "-C", self.repo, *args], check=True, capture_output=True)

        git("init", "-b", "test-branch")
        git(
            "-c",
            "user.name=Test",
            "-c",
            "user.email=test@example.invalid",
            "commit",
            "--allow-empty",
            "-m",
            "fixture",
        )
        self.assertEqual((await bridge.handle(folder))["base"], "test-branch")
        git("remote", "add", "origin", "https://github.com/test/repo.git")
        self.assertTrue((await bridge.handle(dict(folder, repo="test/repo", base="test-branch")))["ready"])
        with self.assertRaises(bridge.Refused):
            await bridge.handle(dict(folder, repo="wrong/name", base="test-branch"))

    async def test_connectors_private_read(self):
        def read(request):
            self.assertEqual(request.method, "GET")
            self.assertFalse(request.content)
            self.assertNotIn("confidential draft", str(request.url))
            self.assertEqual(request.headers["Authorization"], "Bearer fixture-key")
            if request.url.host == "api.github.com":
                self.assertEqual(request.url.path, "/repos/test/repo/issues/77")
                return httpx.Response(200, json=dict(title="Test issue", state="open", body="Project notes"))
            if request.url.host == "api.devin.ai":
                self.assertEqual(request.url.path, "/v3/organizations/org_test/sessions/session-1")
                return httpx.Response(200, json=dict(status="finished", structured_output={"summary": "Done"}))
            self.assertEqual(str(request.url), "https://example.invalid/data")
            return httpx.Response(200, text="Read me")

        for kind, ref, expected in [
            ("github", "https://github.com/test/repo/pull/77", "Project notes"),
            ("devin", "session-1", "Done"),
            ("custom", "", "Read me"),
        ]:
            with patch.object(httpx.AsyncClient, "_transport_for_url", return_value=httpx.MockTransport(read)):
                connector = dict(
                    kind=kind, organization="org_test", endpoint="https://example.invalid/data", name="Test"
                )
                response = await bridge.handle(
                    dict(
                        op="readConnector",
                        connector=connector,
                        resource=ref,
                        credential="fixture-key",
                        text="confidential draft",
                    )
                )
                self.assertIn(expected, response["content"])
                self.assertNotIn("fixture-key", str(response))

    async def test_custom_rejects_secrets_unsafe_urls_and_redirects(self):
        connector = dict(kind="custom", name="Handbook", endpoint="https://example.invalid/context")
        query = dict(op="readConnector", connector=connector, credential="sensitive-fake-key")
        for url in [
            "http://example.invalid/",
            "https://user:pass@example.invalid",
            "https://example.invalid/?secret=value",
        ]:
            with self.assertRaises(bridge.Refused):
                await bridge.handle(dict(query, connector=dict(connector, endpoint=url)))
        for response in [
            httpx.Response(302, headers={"location": "https://other.invalid"}),
            httpx.Response(200, text="sensitive-fake-key"),
            httpx.Response(200, text="a" * 262145),
            httpx.Response(403, text="no access"),
        ]:
            with patch.object(
                httpx.AsyncClient, "_transport_for_url", return_value=httpx.MockTransport(lambda r: response)
            ):
                with self.assertRaises(bridge.Refused) as err:
                    await bridge.handle(query)
                self.assertNotIn("sensitive-fake-key", str(err.exception))

    def respond(self, request):
        if request.url.host == "127.0.0.1" and request.url.path == "/api/health":
            self.assertEqual(request.method, "GET")
            self.assertFalse(request.content)
            self.assertNotIn("authorization", request.headers)
            return httpx.Response(200, json=self.health)
        self.fail(f"Unexpected HTTP call {request.url.path}")

    async def test_old_service_refuses_long_handoff(self):
        self.health.pop("full_request_chars")
        with self.assertRaisesRegex(bridge.Refused, "running Garage"):
            await bridge.handle(dict(self.q, text="long " * 1100))
        self.assertFalse(GitHub.issues)
        self.assertFalse((self.root / "data" / "garage.db").exists())

    async def test_proposal_to_approval(self):
        receipt = await bridge.handle(self.q)
        self.assertEqual(receipt["state"], "awaiting_approval")
        self.assertEqual(len(GitHub.issues), 1)
        self.assertIn("> 第二行 🚀", GitHub.issues[1].body)
        decision = dict(self.q, op="approve", issue=1, item=receipt["item"])
        before = GitHub.issues[1].body
        GitHub.issues[1].body = before[:121]
        with self.assertRaises(bridge.Refused):
            await bridge.handle(decision)
        GitHub.issues[1].body = before + "additional instruction"
        with self.assertRaises(bridge.Refused):
            await bridge.handle(decision)
        GitHub.issues[1].body = before
        await bridge.handle(decision)
        self.assertIn("garage:ready-for-fix", GitHub.issues[1].labels)
        with self.assertRaises(bridge.Refused):
            await bridge.handle(decision)
        s = bridge.settings(self.q)
        s.dispatch_ledger.parent.mkdir(parents=True, exist_ok=True)
        s.dispatch_ledger.write_text(
            json.dumps(
                {"records": [{"issue": 1, "pr_url": "https://github.com/test/repo/pull/2", "pr_state": "open"}]}
            )
        )
        rows = bridge.inbox(s)
        self.assertEqual(rows[0]["prState"], "open")
        self.assertEqual(rows[0]["state"], "approved")

    async def test_server_session_and_policy(self):
        receipt = await bridge.handle(self.q)
        q = dict(self.q, op="approve", item=receipt["item"], issue=1, approveSession=True)
        requests = []

        def respond(request):
            requests.append(request.url.path)
            self.assertEqual(request.url.host, "127.0.0.1")
            self.assertNotIn("authorization", request.headers)
            if request.url.path.endswith("/approve-session"):
                self.assertEqual(json.loads(request.content), {})
                return httpx.Response(200, json={"state": "approved"})
            if request.url.path == "/api/approvals/mode":
                self.assertEqual(request.url.params["project"], "fixture")
                self.assertEqual(request.url.params["mode"], "auto")
                return httpx.Response(200, json={"ok": True})
            return httpx.Response(
                200,
                json={
                    "policies": [
                        {"project": "elsewhere", "mode": "ask", "grants": []},
                        {"project": "fixture", "mode": "auto", "grants": []},
                    ]
                },
            )

        with patch.object(httpx.AsyncClient, "_transport_for_url", return_value=httpx.MockTransport(respond)):
            result = await bridge.handle(dict(self.q, op="issuePolicy", issueMode="auto"))
            self.assertEqual(result["issuePolicy"]["mode"], "auto")
            await bridge.handle(q)
            self.assertEqual(requests[-1], "/api/items/" + receipt["item"] + "/approve-session")
            GitHub.issues[1].body += " changed"
            with self.assertRaises(bridge.Refused):
                await bridge.handle(q)
            self.assertEqual(len(requests), 3)
            self.assertNotIn("garage:ready-for-fix", GitHub.issues[1].labels)

    async def test_decline(self):
        receipt = await bridge.handle(self.q)
        await bridge.handle(dict(self.q, op="decline", issue=1, item=receipt["item"]))
        self.assertEqual(GitHub.issues[1].state, "closed")
        self.assertEqual(bridge.inbox(bridge.settings(self.q))[0]["state"], "declined")

    async def test_block_loss_and_credentials(self):
        for text in (
            "界" * 30001,
            "line\r\nline",
            "Bearer secret-data",
            "\x00",
            "<!-- factory-request: item_fake -->",
            "<!-- garage-priority: 10 -->",
            "<!-- garage-attempts:start -->",
            "x" * 7000 + " name@example.com",
        ):
            with self.subTest(length=len(text)), self.assertRaises(bridge.Refused):
                await bridge.handle(dict(self.q, text=text))
        self.assertFalse(GitHub.issues)
        self.assertFalse((self.root / "data" / "garage.db").exists())

    async def test_local_agents(self):
        def git(*args):
            subprocess.run(["/usr/bin/git", "-C", self.repo, *args], check=True, capture_output=True)

        git("init", "-b", "main")
        git("config", "user.name", "Test")
        git("config", "user.email", "fake@example.invalid")
        git("commit", "--allow-empty", "-m", "initial")
        fake = self.root / "fake"
        fake.write_text(
            "#!"
            + sys.executable
            + "\n"
            + """
from pathlib import Path
import sys,json,os
assert "GARAGE_GITHUB_TOKEN" not in os.environ
args=sys.argv
codex="exec" in args
prompt=args[-1] if codex else args[2]
Path("received").write_bytes(prompt.encode())
result={"summary":"All checks passed.","test_result":"passed","risk":"low","pr_url":None}
if codex: Path(args[args.index("-o")+1]).write_text(json.dumps(result))
else: print(json.dumps({"type":"result","structured_output":result}))
"""
        )
        fake.chmod(0o700)
        del os.environ["GARAGE_GITHUB_TOKEN"]
        for agent in ("codex", "claude-code"):
            os.environ["GARAGE_CODEX_PATH"] = os.environ["GARAGE_CLAUDE_PATH"] = str(fake)
            text = "--new\n" + ("abc 🚀\n" * 2500) + "full last line  "
            q = dict(self.q, repo="", agent=agent, base="main", path=str(self.repo), text=text, id="abc12345")
            receipt = await bridge.handle(q)
            directory = self.root / "data" / "runs" / receipt["run"]
            for _ in range(150):
                if (directory / "exit_code").exists():
                    break
                await asyncio.sleep(0.05)
            self.assertEqual((directory / "exit_code").read_text(), "0")
            received = (Path(receipt["worktree"]) / "received").read_bytes()
            self.assertTrue(received.startswith(b"Request\n" + text.encode() + b"\n\nWork only in "))
            result = await bridge.handle(dict(q, op="poll", run=receipt["run"]))
            self.assertEqual(result["state"], "finished")
            self.assertEqual(result["tests"], "passed")
            self.assertFalse((self.repo / "received").exists())
            with self.assertRaises(bridge.Refused):
                await bridge.handle(dict(q, op="poll", id="different", run=receipt["run"]))


class RoundTrip(unittest.TestCase):
    """Real CLI, inbox, GitHub and Devin clients with a closed in-memory HTTP transport."""

    def respond(self, req):
        method, path = req.method, req.url.path
        data = json.loads(req.content) if req.content else {}
        if req.url.host == "127.0.0.1" and method == "GET" and path == "/api/health":
            self.assertFalse(req.content)
            self.assertNotIn("authorization", req.headers)
            return httpx.Response(200, json=self.health)
        if req.url.host == "api.devin.ai":
            self.assertEqual((method, path), ("POST", "/v3/organizations/fake-org/sessions"))
            self.sessions.append(data)
            return httpx.Response(
                201, json={"session_id": "fake-session", "url": "https://example.invalid/fake", "status": "new"}
            )
        self.assertEqual(req.url.host, "api.github.com")
        self.assertTrue(path.startswith("/repos/test/repo/"))
        endpoint = path.removeprefix("/repos/test/repo/")

        def response():
            return {**self.issue, "labels": [{"name": v} for v in self.issue["labels"]]}

        if method == "GET" and endpoint == "labels":
            return httpx.Response(200, json=[{"name": v} for v in LABELS])
        if method == "GET" and endpoint == "issues":
            label = req.url.params["labels"]
            return httpx.Response(200, json=[response()] if self.issue and label in self.issue["labels"] else [])
        if method == "POST" and endpoint == "issues":
            self.assertEqual(req.headers["authorization"], "Bearer " + self.filing_token)
            self.assertIsNone(self.issue)
            self.issue = {
                **data,
                "number": 40,
                "state": "open",
                "created_at": "2026-11-22T18:53:39Z",
                "html_url": "https://github.com/test/repo/issues/40",
            }
            return httpx.Response(201, json=response())
        if method == "GET" and endpoint == "issues/40":
            return httpx.Response(200, json=response())
        if method == "POST" and endpoint == "issues/40/labels":
            self.issue["labels"].extend(data["labels"])
        elif method == "DELETE" and endpoint.startswith("issues/40/labels/"):
            label = endpoint.split("/")[-1]
            if label not in self.issue["labels"]:
                return httpx.Response(404)
            self.issue["labels"].remove(label)
        elif method == "POST" and endpoint == "issues/40/comments":
            self.assertNotIn("Current request", data["body"])
        else:
            self.fail(f"Unexpected request {method} {endpoint}")
        return httpx.Response(200, json={})

    def test_issue_40(self):
        base = Path(__file__).resolve().parents[1]
        original = (base / "Tests/Fixtures/02-plan-every-request.md").read_text().removesuffix("\n")
        for name in ("issue40", "issue40-memory"):
            with self.subTest(name=name), tempfile.TemporaryDirectory() as tmp:
                self.issue = None
                self.sessions = []
                root = Path(tmp)
                garage = root / ".garage"
                garage.mkdir()
                (garage / "projects.toml").write_text('[[project]]\nname="fixture"\nrepo="test/repo"\nagent="devin"\n')
                (garage / ".env").write_text(
                    "GARAGE_DISPATCH=true\nGARAGE_GITHUB_TOKEN=fake\nDEVIN_API_KEY=fake\nDEVIN_ORG_ID=fake-org\n"
                )
                q = json.loads((base / "build" / (name + ".json")).read_bytes())
                text = q["text"]
                if name == "issue40":
                    self.assertEqual(text, original)
                else:
                    memory = "Keep tests offline. Verify the complete Unicode payload 🚀.\n" * 65 + "Last memory line."
                    self.assertEqual(
                        text, "Project memory — Test guidance\n" + memory + "\n\nCurrent request\n" + original
                    )
                    self.assertGreater(len(text), 6000)
                self.assertNotIn("NEVER INCLUDE", text)
                # Independent reconstruction, deliberately not using the production renderer.
                quoted = "\n".join("> " + line if line else ">" for line in text.split("\n"))

                def call(op, **kwargs):
                    with patch("sys.stdin", io.StringIO(json.dumps(dict(q, op=op, **kwargs)))):
                        return bridge.main()

                with (
                    patch.dict(os.environ, {"HOME": tmp, "PATH": "/usr/bin:/bin"}, clear=True),
                    patch.object(
                        httpx.AsyncClient, "_transport_for_url", return_value=httpx.MockTransport(self.respond)
                    ),
                ):
                    from garage.ui import UiProject, create_app

                    async def health():
                        app = create_app(projects=[UiProject("fixture", None, None)])
                        async with httpx.AsyncClient(
                            transport=httpx.ASGITransport(app=app), base_url="http://localhost"
                        ) as c:
                            return (await c.get("/api/health")).json()

                    with patch.object(httpx.AsyncClient, "_transport_for_url", lambda client, url: client._transport):
                        self.health = asyncio.run(health())
                    self.assertEqual(call("preview"), {})
                    self.assertIsNone(self.issue)
                    self.filing_token = "keychain-fixture" if name.endswith("-memory") else "fake"
                    receipt = call("send", credential=self.filing_token if name.endswith("-memory") else None)
                    self.assertNotIn("keychain-fixture", json.dumps([self.issue, receipt]))
                    self.assertEqual(receipt["state"], "awaiting_approval")
                    self.assertIn("garage:proposed", self.issue["labels"])
                    self.assertIn("\n\n" + quoted + "\n\n", self.issue["body"])
                    self.assertEqual(call("sync")["items"][0]["text"], text)
                    dispatcher = bridge.cli.build_dispatcher(bridge.settings(q))
                    self.assertIsNotNone(dispatcher)
                    self.assertEqual(asyncio.run(dispatcher.poll_once()), [])
                    self.assertEqual(self.sessions, [])
                    args = dict(issue=40, item=receipt["item"])
                    body = self.issue["body"]
                    self.issue["body"] = body[:500]
                    with self.assertRaises(bridge.Refused):
                        call("approve", **args)
                    self.issue["body"] = body
                    self.assertEqual(call("approve", **args), {})
                    self.assertIn("garage:ready-for-fix", self.issue["labels"])
                    self.assertNotIn("garage:proposed", self.issue["labels"])
                    asyncio.run(dispatcher.poll_once())
                    self.assertEqual(len(self.sessions), 1)
                    sent = self.sessions[0]
                    self.assertEqual(sent["repos"], ["test/repo"])
                    self.assertIn("project:fixture", sent["tags"])
                    self.assertIn("<<<\n" + bridge.redact_text(body).strip() + "\n>>>", sent["prompt"])
                    recovered = (
                        sent["prompt"].split("Filed automatically by garage.\n\n", 1)[1].split("\n\nRequest `", 1)[0]
                    )
                    self.assertEqual(recovered, quoted)
                    self.assertEqual("\n".join(line[2:] for line in recovered.split("\n")).encode(), text.encode())
                    self.assertEqual(call("sync")["items"][0]["session"], "https://example.invalid/fake")
                    print(
                        f"{name}: {len(text)} characters, {len(text.encode())} UTF-8 bytes, issue {len(body)}, Devin prompt {len(sent['prompt'])}, exact match"
                    )


if __name__ == "__main__":
    unittest.main(verbosity=2)
