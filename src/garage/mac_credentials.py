"""Optional Garage for Mac login Keychain integration for the background service."""

import re
import sys
import json
import logging
import subprocess
from pathlib import Path
from dataclasses import replace

from garage.settings import GarageSettings


logger = logging.getLogger(__name__)
KEYCHAIN_SERVICE = "com.sesh11.GarageMac.connectors"


def _read_key(account: str) -> str | None:
    try:
        found = subprocess.run(
            ["/usr/bin/security", "find-generic-password", "-s", KEYCHAIN_SERVICE, "-a", account, "-w"],
            capture_output=True,
            check=False,
            text=True,
            timeout=30,
        )
        if found.returncode == 0 and found.stdout.strip():
            return found.stdout.strip()
    except (OSError, subprocess.SubprocessError):
        pass
    logger.warning("Cannot read the selected %s key. Grant Keychain access and restart Garage.", account)
    return None


def service_credentials(projects: list[GarageSettings]) -> list[GarageSettings]:
    """Resolve only opted-in credentials on service startup. Never export them to child processes."""
    if sys.platform != "darwin":
        return projects
    path = Path.home() / "Library/Application Support/Garage for Mac/Connectors.json"
    if not path.is_file():
        return projects
    try:
        entries = json.loads(path.read_text(encoding="utf-8"))["entries"]
        selected = {
            c["id"]: c
            for c in entries
            if c["id"] in ("github", "devin")
            and c["kind"] == c["id"]
            and c.get("hasKey") is True
            and c.get("shareWithService") is True
        }
    except (OSError, TypeError, KeyError, ValueError, AttributeError):
        logger.warning("Could not load Garage for Mac connector preferences.")
        return projects
    if "github" in selected:
        token = _read_key("github")
        projects = [replace(p, github_token=token) for p in projects]
    if "devin" in selected:
        org = selected["devin"].get("organization")
        if not isinstance(org, str) or not re.fullmatch(r"[a-zA-Z0-9_-]{1,128}", org):
            raise ValueError("Invalid organization in Garage for Mac settings.")
        key = _read_key("devin")
        projects = [
            replace(p, devin_api_key=key, devin_org_id=org, devin_api_base_url="https://api.devin.ai")
            for p in projects
        ]
    return projects
