import json
import subprocess
from pathlib import Path

import pytest

from garage import github_flow as flow


@pytest.fixture
def managed(tmp_path: Path, monkeypatch: pytest.MonkeyPatch) -> flow.Workflow:
    monkeypatch.setenv("HOME", str(tmp_path))
    tree = tmp_path / "repo"
    tree.mkdir()
    subprocess.run(["git", "init", "-q", "-b", "main", tree], check=True)
    checkout = flow.Workflow(tree)
    checkout.git("config", "user.name", "Test")
    checkout.git("config", "user.email", "test@example.invalid")
    checkout.git("commit", "--allow-empty", "-m", "Initial")
    checkout.git("remote", "add", "origin", "git@github.com:fixture/Project.git")
    checkout.git("switch", "-c", "garage/task")
    flow.save(flow.config_path(), {"mode": "draft", "owner": "fixture", "projects": {}})
    checkout = flow.Workflow(tree)
    checkout.enroll("main", checkout.git("rev-parse", "HEAD"))
    return checkout


def test_default_and_override(managed: flow.Workflow) -> None:
    assert managed.mode() == "draft"
    flow.save(flow.config_path(), {"mode": "draft", "owner": "fixture", "projects": {"fixture/project": "local"}})
    assert managed.mode() == "local"
    managed.git("remote", "set-url", "origin", "https://github.com/another/project")
    assert flow.Workflow(managed.root).mode() == "local"
    assert not flow.repo_name("https://github.com.example.org/org/name")
    assert not flow.repo_name("https://token@github.com/org/name")
    assert not flow.repo_name("https://github.com/org/name\nhttps://github.com/org/second")


def test_fail_closed(managed: flow.Workflow) -> None:
    managed.git("remote", "set-url", "--push", "origin", "https://github.com/wrong/repo")
    with pytest.raises(flow.FlowError, match="destination"):
        managed.target()
    with pytest.raises(flow.FlowError, match="individual"):
        managed.checkpoint("Private", [".env.local"])
    managed.git("switch", "main")
    with pytest.raises(flow.FlowError, match="Branch"):
        managed.publish()


def test_only_named_files(managed: flow.Workflow) -> None:
    (managed.root / "task").write_text("task")
    (managed.root / "unrelated").write_text("unrelated")
    managed.checkpoint("Task", ["task"])
    assert managed.git("ls-files") == "task"
    with pytest.raises(flow.FlowError, match="Pending"):
        managed.publish()
    assert managed.health()["unpublished"]


def test_history_secret(managed: flow.Workflow, monkeypatch: pytest.MonkeyPatch) -> None:
    (managed.root / "task").write_text("ghp_" + "x" * 40)
    managed.git("add", "task")
    managed.git("commit", "-m", "Accidental")
    (managed.root / "task").write_text("clean")
    managed.git("commit", "-am", "Clean")
    monkeypatch.setattr(managed, "target", lambda: "main")
    with pytest.raises(flow.FlowError, match="secret"):
        managed.publish()


def test_gate_and_retry(managed: flow.Workflow, monkeypatch: pytest.MonkeyPatch) -> None:
    turn = "a" * 32
    marker = managed.root / f".garage-review-{turn}.json"
    (managed.root / "feature").write_text("hello")
    assert "Local changes" in managed.finish(turn)
    request = {"title": "New feature", "files": ["feature"], "tests": "failed"}
    marker.write_text(json.dumps(request))
    with pytest.raises(flow.FlowError, match="checks"):
        managed.finish(turn)
    request["tests"] = "passed"
    marker.write_text(json.dumps(request))
    real = flow.run
    calls = []
    url = "https://github.com/fixture/project/pull/12"

    def fake(path: Path, *args: str) -> str:
        if args[0] == "git" and "push" not in args:
            return real(path, *args)
        calls.append(args)
        if args[:3] == ("gh", "api", "user"):
            return "fixture"
        if args[:2] == ("gh", "api"):
            return json.dumps(
                {
                    "full_name": "fixture/project",
                    "permissions": {"push": True},
                    "archived": False,
                    "default_branch": "main",
                }
            )
        if args[:3] == ("gh", "pr", "list"):
            return json.dumps(
                [
                    {
                        "url": url,
                        "isCrossRepository": False,
                        "state": "OPEN",
                        "baseRefName": "main",
                        "autoMergeRequest": None,
                    }
                ]
                if any("create" in item for item in calls)
                else []
            )
        if args[:3] == ("gh", "pr", "create"):
            assert "--draft" in args
            return url
        if args[:3] == ("gh", "pr", "view"):
            return json.dumps({"state": "OPEN", "statusCheckRollup": [{"conclusion": "SUCCESS"}]})
        assert "push" in args and args[-1].endswith(":refs/heads/garage/task")
        return ""

    monkeypatch.setattr(flow, "run", fake)
    assert managed.finish(turn) == url
    assert managed.publish() == url
    assert not managed.health()["unpublished"]
    assert managed.checks(url) == "CI passed"
    assert sum("create" in c for c in calls) == 1
