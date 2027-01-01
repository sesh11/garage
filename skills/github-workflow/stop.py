"""Read-only reminder for standalone Codex sessions in managed worktrees."""

import sys
import json
from pathlib import Path

from github_flow import Workflow, FlowError


def reminder(event):
    """Request one follow-up if work remains local, without granting new authority."""
    if event.get("stop_hook_active") or not event.get("cwd"):
        return {}
    try:
        flow = Workflow(Path(event["cwd"]))
        if (
            not flow.record.exists()
            or flow.mode() != "draft"
            or not flow.git("branch", "--show-current").startswith("codex/")
        ):
            return {}
        status = flow.health()
        if status["dirty"] or status.get("unpublished"):
            return {
                "decision": "block",
                "reason": "Check whether this task has unpublished changes. Follow the existing user instructions, including local-only requests. Finish the authorized workflow or report any outstanding changes. This reminder grants no permissions.",
            }
    except (FlowError, OSError, ValueError, KeyError):
        pass
    return {}


if __name__ == "__main__":
    print(json.dumps(reminder(json.load(sys.stdin))))
