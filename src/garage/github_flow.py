"""Shared local GitHub workflow. Only publish an enrolled feature branch, never merge or deploy."""

from __future__ import annotations
import os
import re
import sys
import json
import uuid
import argparse
import tempfile
import subprocess
from typing import Any
from pathlib import Path


class FlowError(Exception):
    """The checkout needs attention before it can be published."""


def check(ok: object, message: str) -> None:
    """Fail without copying credentials or command output into a chat."""
    if not ok:
        raise FlowError(message)


def config_path() -> Path:
    """Keep publication consent outside repositories."""
    return Path.home() / ".garage" / "workflow.json"


def read_settings() -> dict[str, Any]:
    """Keep unconfigured machines local."""
    path = config_path()
    if not path.exists():
        return {"mode": "local", "owner": "", "projects": {}}
    data: dict[str, Any] = json.loads(path.read_text())
    check(
        data.get("mode") in ("draft", "local") and isinstance(data.get("projects"), dict), "Invalid workflow settings"
    )
    return data


def save(path: Path, data: dict[str, Any]) -> None:
    """Atomically save one settings or checkout record."""
    path.parent.mkdir(parents=True, exist_ok=True, mode=0o700)
    with tempfile.NamedTemporaryFile(mode="w", dir=path.parent, delete=False) as tmp:
        json.dump(data, tmp, indent=2, sort_keys=True)
    os.replace(tmp.name, path)


def run(path: Path, *cmd: str) -> str:
    """Use the user's Git and gh credentials, without interactive prompts or shell interpolation."""
    env = dict(os.environ, GH_PROMPT_DISABLED="1", GIT_TERMINAL_PROMPT="0", GH_HOST="github.com")
    for key in ("GH_TOKEN", "GITHUB_TOKEN", "GH_REPO", "GARAGE_GITHUB_TOKEN", "DEVIN_API_KEY"):
        env.pop(key, None)
    try:
        result = subprocess.run(cmd, cwd=path, capture_output=True, timeout=35, env=env)
    except (OSError, subprocess.TimeoutExpired) as e:
        raise FlowError(f"Could not run {cmd[0]} {cmd[1]}. Check connectivity and installation.") from e
    check(result.returncode == 0, f"{cmd[0]} {cmd[1]} failed. Check credentials, branch and network.")
    return result.stdout.decode("utf-8", errors="replace").rstrip("\n")


def repo_name(url: str) -> str:
    """Accept only unambiguous GitHub.com remotes."""
    match = re.fullmatch(
        r"(?:https://github\.com/|git@github\.com:|ssh://git@github\.com/)([\w-]+/[\w.-]+?)(?:\.git)?/?", url, re.ASCII
    )
    return match[1].lower() if match and match[1].split("/")[1] not in {".", ".."} else ""


SENSITIVE = re.compile(
    r"(?i)(?:^|/)(?:\.env(?:\..*)?|\.aws|\.ssh|\.npmrc|\.pypirc|credentials(?:\.\w+)?|auth\.json|id_rsa|id_ed25519|.*\.(?:p12|pfx|pem|key|sqlite3?|db)|.*accesskeys.*\.csv|workspace\.json|connectors\.json)(?:/|$)"
)
SECRET = re.compile(
    r"-----BEGIN (?:[A-Z ]+ )?PRIVATE KEY-----|(?:gh[pousr]_|github_pat_|sk-)[\w-]{24,}|AKIA[A-Z0-9]{16}|(?i:https?://[^/\s]+:[^/\s]+@|(?:password|api_key|token)\s*[:=]\s*['\"][^\s'\"]{18,})"
)


def inspect_patch(names: str, patch: str) -> None:
    """Check every outgoing commit, including secrets later removed."""
    for name in names.split("\0"):
        check(not SENSITIVE.search(name), "Sensitive filename detected. Review locally.")
    for line in patch.splitlines():
        check(
            not line.startswith(("Binary files ", "GIT binary patch")),
            "Review binary changes manually before publication.",
        )
        if line.startswith("+") or line.startswith("    "):
            check(not SECRET.search(line), "Potential secret in outgoing history. Review locally.")


class Workflow:
    """One repository and its per-worktree publication record."""

    def __init__(self, path: Path):
        """Resolve repository identity from the checkout, never the agent prompt."""
        self.root = Path(run(path, "git", "rev-parse", "--show-toplevel"))
        self.record = Path(self.git("rev-parse", "--absolute-git-dir")) / "garage-publication.json"
        self.repo = (
            repo_name(self.git("remote", "get-url", "--all", "origin"))
            if "origin" in self.git("remote").splitlines()
            else ""
        )

    def git(self, *args: str) -> str:
        """Run a command in this checkout."""
        return run(self.root, "git", *args)

    def mode(self) -> str:
        """Opt in by account or an explicit personal repository override."""
        cfg = read_settings()
        if not self.repo:
            return "local"
        default = cfg["mode"] if self.repo.split("/")[0] == cfg.get("owner", "").lower() else "local"
        return str(cfg["projects"].get(self.repo, default))

    def target(self) -> str:
        """Verify both the signed-in account and the actual push destination."""
        check(self.mode() == "draft", "Local only. Check workflow settings and GitHub origin.")
        check(
            repo_name(self.git("remote", "get-url", "--push", "--all", "origin")) == self.repo,
            "Push destination differs from origin.",
        )
        check(
            run(self.root, "gh", "api", "user", "--jq", ".login").lower() == read_settings()["owner"].lower(),
            "GitHub account changed.",
        )
        info = json.loads(run(self.root, "gh", "api", "repos/" + self.repo))
        check(
            info["full_name"].lower() == self.repo and info["permissions"]["push"] and not info["archived"],
            "Repository is unavailable or read-only.",
        )
        return str(info["default_branch"])

    def fetch(self) -> tuple[str, str]:
        """Fetch without changing a local branch or its in-progress edits."""
        base = self.target()
        self.git("fetch", "--no-tags", "origin", f"refs/heads/{base}:refs/remotes/origin/{base}")
        return base, self.git("rev-parse", "refs/remotes/origin/" + base)

    def enroll(self, base: str, sha: str) -> None:
        """Record clean, fresh branches only."""
        branch = self.git("branch", "--show-current")
        check(
            re.fullmatch(r"(?:garage|codex)/[a-zA-Z0-9_.-]+", branch) and branch != base,
            "Expected a dedicated feature branch.",
        )
        check(
            self.git("rev-parse", "HEAD") == sha and not self.git("status", "--porcelain"),
            "Use a clean worktree from the fetched base.",
        )
        save(self.record, {"repo": self.repo, "base": base, "start": sha, "branch": branch})

    def start(self, name: str) -> Path:
        """Leave the user's current checkout untouched."""
        check(re.fullmatch(r"[a-z0-9][a-z0-9-]{0,50}", name), "Use a short lowercase task name.")
        base, sha = self.fetch()
        slug = name + "-" + uuid.uuid4().hex[:10]
        tree = Path.home() / ".garage" / "worktrees" / slug
        self.git("worktree", "add", "-b", "codex/" + slug, str(tree), sha)
        Workflow(tree).enroll(base, sha)
        return tree

    def finish(self, turn: str) -> str:
        """Accept a named set of files only from the just-completed turn."""
        self.context()
        check(re.fullmatch("[a-f0-9]{32}", turn), "Invalid turn.")
        marker = self.root / (".garage-review-" + turn + ".json")
        if not marker.exists():
            return (
                "No checkpoint requested"
                if not self.git("status", "--porcelain")
                else "Local changes only. No review manifest."
            )
        check(not marker.is_symlink() and marker.stat().st_size <= 65536, "Invalid review manifest.")
        check(not self.git("ls-files", "--", marker.name), "Review manifest must be untracked.")
        data = json.loads(marker.read_text())
        check(
            isinstance(data.get("files"), list)
            and all(isinstance(x, str) for x in data["files"])
            and isinstance(data.get("title"), str)
            and data["title"].strip()
            and data.get("tests") == "passed",
            "Keep changes local until checks pass.",
        )
        check(marker.name not in data["files"], "Do not publish review metadata.")
        marker.unlink()
        if data["files"]:
            self.checkpoint(data["title"], data["files"])
        return self.publish()

    def context(self) -> dict[str, str]:
        """Confirm the recorded destination before acting."""
        check(self.record.exists(), "No managed worktree. Start a new task.")
        data: dict[str, str] = json.loads(self.record.read_text())
        branch = self.git("branch", "--show-current")
        check(
            data["repo"] == self.repo
            and branch == data["branch"]
            and branch != data["base"]
            and re.fullmatch(r"(?:garage|codex)/[a-zA-Z0-9_.-]+", branch),
            "Branch or repository changed.",
        )
        self.git("merge-base", "--is-ancestor", data["start"], "HEAD")
        return data

    def checkpoint(self, title: str, files: list[str]) -> None:
        """Commit only named task files, preserving any unrelated index."""
        self.context()
        check(
            files and not self.git("diff", "--cached", "--name-only"),
            "Specify task files and review existing staged changes first.",
        )
        for name in files:
            p = Path(name)
            check(
                not p.is_absolute()
                and ".." not in p.parts
                and not (self.root / p).is_dir()
                and not SENSITIVE.search(name),
                "Name individual non-sensitive files.",
            )
        check("\n" not in title and not SECRET.search(title), "Review the commit subject.")
        self.git("--literal-pathspecs", "add", "--", *files)
        self.git("diff", "--cached", "--check")
        inspect_patch(
            self.git("diff", "--cached", "--name-only", "-z"),
            self.git("diff", "--cached", "--no-ext-diff", "--no-textconv"),
        )
        email = read_settings().get("email")
        identity = ["-c", "user.email=" + email] if email else []
        self.git(*identity, "commit", "-m", title)

    def publish(self) -> str:
        """Push the exact reviewed commit, open one draft PR and report its URL."""
        data = self.context()
        head = self.git("rev-parse", "HEAD")
        check(
            not self.git("status", "--porcelain"),
            "Pending edits. Checkpoint only the intended files before publishing.",
        )
        if head == data["start"]:
            return "No changes"
        check(self.target() == data["base"], "Default branch changed. Review the destination.")
        branch = data["branch"]
        commits = self.git("rev-list", "--reverse", data["start"] + ".." + head).splitlines()
        check(
            not self.git("rev-list", "--merges", data["start"] + ".." + head),
            "Review mixed branch history before publishing.",
        )
        for commit in commits:
            inspect_patch(
                self.git("diff", "--name-only", "--no-renames", "-z", commit + "^", commit),
                self.git("show", "--format=medium", "--no-ext-diff", "--no-textconv", commit),
            )
        self.git("diff", "--check", data["start"], head)
        existing = json.loads(
            run(
                self.root,
                "gh",
                "pr",
                "list",
                "--repo",
                self.repo,
                "--head",
                branch,
                "--state",
                "all",
                "--json",
                "url,state,baseRefName,isCrossRepository,autoMergeRequest",
            )
        )
        check(
            not existing
            or (
                len(existing) == 1
                and not existing[0]["isCrossRepository"]
                and existing[0]["state"] == "OPEN"
                and existing[0]["baseRefName"] == data["base"]
                and not existing[0]["autoMergeRequest"]
            ),
            "PR is closed, ambiguous or has auto-merge enabled. Start a fresh task.",
        )
        self.git(
            "-c",
            "push.followTags=false",
            "-c",
            "remote.origin.mirror=false",
            "push",
            "--no-follow-tags",
            "origin",
            head + ":refs/heads/" + branch,
        )
        url = (
            existing[0]["url"]
            if existing
            else run(
                self.root,
                "gh",
                "pr",
                "create",
                "--draft",
                "--repo",
                self.repo,
                "--base",
                data["base"],
                "--head",
                branch,
                "--title",
                self.git("log", "-1", "--format=%s", head)[:150],
                "--body",
                "Automated checkpoint. Review the diff and CI results. Merge and deployment each require explicit approval.",
            )
        )
        check(
            re.fullmatch(r"https://github\.com/" + re.escape(self.repo) + r"/pull/\d+", url, re.I),
            "Check the PR on GitHub.",
        )
        save(self.record, {**data, "url": url, "published": head})
        return str(url)

    def checks(self, url: str) -> str:
        """Read the current GitHub verdict without granting merge authority."""
        check(
            re.fullmatch(r"https://github\.com/" + re.escape(self.repo) + r"/pull/\d+", url, re.I),
            "Unexpected PR URL.",
        )
        pr = json.loads(run(self.root, "gh", "pr", "view", url, "--json", "state,statusCheckRollup"))
        if pr["state"] != "OPEN":
            return str(pr["state"]).lower()
        jobs = pr["statusCheckRollup"] or []
        verdicts = [j.get("conclusion") or j.get("state") or "PENDING" for j in jobs]
        if any(v in ("FAILURE", "ERROR", "CANCELLED", "TIMED_OUT", "ACTION_REQUIRED", "STALE") for v in verdicts):
            return "CI needs attention"
        if not jobs:
            return "No checks reported"
        return "CI passed" if all(v in ("SUCCESS", "SKIPPED", "NEUTRAL") for v in verdicts) else "CI pending"

    def health(self) -> dict[str, Any]:
        """Report local changes and tracking status without mutating the checkout."""
        branch = self.git("branch", "--show-current")
        upstream = self.git("for-each-ref", "--format=%(upstream:short)", "refs/heads/" + branch) if branch else ""
        counts = self.git("rev-list", "--left-right", "--count", f"HEAD...{upstream}").split() if upstream else []
        result: dict[str, Any] = {
            "repo": self.repo,
            "branch": branch,
            "mode": self.mode(),
            "dirty": bool(self.git("status", "--porcelain")),
            "upstream": upstream,
            "ahead": int(counts[0]) if counts else None,
            "behind": int(counts[1]) if counts else None,
        }
        if self.record.exists():
            data = self.context()
            result.update(
                url=data.get("url"), unpublished=self.git("rev-parse", "HEAD") != data.get("published", data["start"])
            )
        return result


def main() -> None:
    """CLI entrypoint shared with the personal Codex skill."""
    parser = argparse.ArgumentParser()
    sub = parser.add_subparsers(dest="action", required=True)
    sub.add_parser("start").add_argument("slug")
    commit = sub.add_parser("checkpoint")
    commit.add_argument("title")
    commit.add_argument("files", nargs="+")
    sub.add_parser("publish")
    sub.add_parser("health").add_argument("paths", nargs="*")
    sub.add_parser("checks")
    args = parser.parse_args()
    if args.action == "health":
        for path in args.paths or ["."]:
            try:
                print(json.dumps({"path": path, **Workflow(Path(path)).health()}))
            except FlowError as e:
                print(json.dumps({"path": path, "error": str(e)}))
        return
    flow = Workflow(Path.cwd())
    if args.action == "start":
        print(flow.start(args.slug))
    elif args.action == "checkpoint":
        flow.checkpoint(args.title, args.files)
    elif args.action == "publish":
        print(flow.publish())
    else:
        url = flow.context().get("url")
        check(url, "No pull request recorded.")
        sys.exit(subprocess.call(["gh", "pr", "checks", str(url), "--watch", "--interval", "10"]))


if __name__ == "__main__":
    try:
        main()
    except FlowError as error:
        sys.exit(str(error))
