"""Install the personal flow CLI, skill, policy and optional read-only Codex hook."""

import os
import json
import shlex
import shutil
import tempfile
import subprocess
from pathlib import Path


ROOT = Path(__file__).resolve().parents[1]
HOME = Path.home()
CODEX = Path(os.environ.get("CODEX_HOME", HOME / ".codex"))
SKILL = HOME / ".agents/skills/github-workflow"
SOURCE = ROOT / "skills/github-workflow"
BIN = HOME / ".local/bin/github-flow"
POLICY = HOME / ".garage/workflow.json"


def install() -> None:
    """Preserve user configuration and back up every replaced file."""
    os.umask(0o077)
    account = json.loads(subprocess.check_output(["gh", "api", "--hostname", "github.com", "user"]))
    policy = (
        json.loads(POLICY.read_text())
        if POLICY.exists()
        else {
            "owner": account["login"],
            "mode": "draft",
            "projects": {},
            "email": f"{account['id']}+{account['login']}@users.noreply.github.com",
        }
    )
    if policy["owner"].lower() != account["login"].lower():
        raise SystemExit("Existing workflow account differs from gh. No changes made.")
    instructions = CODEX / "AGENTS.md"
    original = instructions.read_text() if instructions.exists() else ""
    if "## Development workflow" not in original:
        original = (original.rstrip() + "\n\n" + (SOURCE / "global.md").read_text()).lstrip()
    hooks = CODEX / "hooks.json"
    config = json.loads(hooks.read_text()) if hooks.exists() else {}
    stop = config.setdefault("hooks", {}).setdefault("Stop", [])
    command = "python3 -B " + shlex.quote(str(SKILL / "stop.py"))
    if not any(h.get("command") == command for group in stop for h in group["hooks"]):
        stop.append({"hooks": [{"type": "command", "command": command, "timeout": 10}]})
    files = {
        SKILL / "SKILL.md": (SOURCE / "SKILL.md").read_text(),
        SKILL / "github_flow.py": (ROOT / "src/garage/github_flow.py").read_text(),
        SKILL / "stop.py": (SOURCE / "stop.py").read_text(),
        BIN: "#!/bin/sh\nexec python3 -IB " + shlex.quote(str(SKILL / "github_flow.py")) + ' "$@"\n',
        POLICY: json.dumps(policy, indent=2) + "\n",
        instructions: original,
        hooks: json.dumps(config, indent=2) + "\n",
    }
    backup = HOME / ".garage/workflow-backups"
    backup.mkdir(parents=True, exist_ok=True)
    folder = Path(tempfile.mkdtemp(dir=backup))
    for dst, text in files.items():
        if dst.is_symlink():
            raise SystemExit(f"Refusing to overwrite symlink {dst}")
        if dst.exists() and dst.read_text() == text:
            continue
        if dst.exists():
            shutil.copy2(dst, folder / dst.name)
        dst.parent.mkdir(parents=True, exist_ok=True)
        with tempfile.NamedTemporaryFile(mode="w", dir=dst.parent, delete=False) as tmp:
            tmp.write(text)
        Path(tmp.name).chmod(0o700 if dst == BIN else 0o600)
        os.replace(tmp.name, dst)
    print(f"Installed for {policy['owner']}. Backups in {folder}")


if __name__ == "__main__":
    install()
