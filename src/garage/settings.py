"""Garage runtime configuration."""

import os
from pathlib import Path
from dataclasses import dataclass

from garage_sdk.api import normalize_repo
from garage_sdk.manifest import Manifest, load_manifest
from garage.agents._codex import MODES
from garage.incidents.base import parse_duration


@dataclass(frozen=True)
class GarageSettings:
    """Resolved manifest and environment settings for Garage."""

    manifest: Manifest
    manifest_dir: Path
    repo: str
    events_dir: Path | None
    retention_days: int
    rules_path: Path | None
    detector: str
    data_dir: Path
    report: bool
    dispatch: bool
    github_token: str | None
    max_new_issues_per_day: int
    devin_api_key: str | None
    devin_org_id: str | None
    devin_api_base_url: str
    devin_max_acu: int
    dispatch_interval_s: float
    outpost: str | None
    lookback_s: float
    poll_interval_s: float
    host: str
    port: int
    bridge_token: str | None
    local_timeout_s: float = 3600
    local_max_concurrent: int = 2
    codex_path: str = "codex"
    codex_mode: str = "never"
    approval_mode: str = "ask"
    claude_path: str = "claude"
    local_model: str | None = None
    claude_allowed_tools: str = "Read,Edit,Write,Bash,Glob,Grep"
    local_repo_path: Path | None = None
    project: str = ""
    ledger_path: Path | None = None
    intake: bool = False
    intake_interval_s: float = 60
    max_open: int = 10
    max_attempts: int = 5
    planner_agent: str = "claude-code"
    planner_model: str | None = "opus"

    @property
    def needs_approval(self) -> bool:
        """Whether new work waits for the owner (``"triage"`` in ``[policy].needs_approval``, the default)."""
        return "triage" in self.manifest.policy.needs_approval

    @property
    def intake_cursor(self) -> Path:
        """Where this project's new-issue watcher remembers how far it has read, next to the dispatch ledger."""
        return self.dispatch_ledger.parent / "intake.json"

    @property
    def dispatch_ledger(self) -> Path:
        """Where this project's dispatch ledger lives."""
        return self.ledger_path or self.data_dir / "dispatch.json"


def _duration_env(name: str, default: str) -> float:
    value = os.getenv(name)
    if value is None or not value.strip():
        value = default
    try:
        return parse_duration(value.strip()).total_seconds()
    except ValueError as exc:
        raise ValueError(f"{name} must be a duration such as 30m, 1h or 6h") from exc


def _int_env(name: str, default: int) -> int:
    value = os.getenv(name)
    if value is None or not value.strip():
        return default
    try:
        return int(value)
    except ValueError as exc:
        raise ValueError(f"{name} must be an integer") from exc


def _positive_int_env(name: str, default: int) -> int:
    value = _int_env(name, default)
    if value < 1:
        raise ValueError(f"{name} must be at least 1")
    return value


def _bool_env(name: str, default: bool) -> bool:
    value = os.getenv(name)
    if value is None or not value.strip():
        return default
    normalized = value.strip().lower()
    if normalized in ("1", "true", "yes", "on"):
        return True
    if normalized in ("0", "false", "no", "off"):
        return False
    raise ValueError(f"{name} must be a boolean")


PLANNER_AGENTS = ("devin", "claude-code", "codex")
DEFAULT_PLANNER_MODELS = {"claude-code": "opus"}


def _planner(manifest: Manifest) -> tuple[str, str | None]:
    """Resolve the planner agent and model: env, then the manifest (with any project entry applied), then defaults."""
    agent = (os.getenv("GARAGE_PLANNER_AGENT") or "").strip() or manifest.planner.agent
    if agent not in PLANNER_AGENTS:
        raise ValueError(f"planner agent must be one of {', '.join(PLANNER_AGENTS)}, not {agent!r}")
    configured = manifest.planner.model if agent == manifest.planner.agent else None
    model = (os.getenv("GARAGE_PLANNER_MODEL") or "").strip() or configured
    return agent, model or DEFAULT_PLANNER_MODELS.get(agent)


def _manifest_relative_path(value: str | None, manifest_dir: Path) -> Path | None:
    if value is None:
        return None
    path = Path(value).expanduser()
    return path if path.is_absolute() else manifest_dir / path


def settings_from_env(manifest_path: Path | None = None) -> GarageSettings:
    """Load settings from a manifest and GARAGE environment variables."""
    selected_manifest = manifest_path or Path(os.getenv("GARAGE_MANIFEST") or "./garage.toml")
    selected_manifest = selected_manifest.expanduser().resolve()
    manifest = load_manifest(selected_manifest)
    return settings_for_manifest(manifest, selected_manifest.parent)


def settings_for_manifest(manifest: Manifest, manifest_dir: Path, *, project_overrides: bool = True) -> GarageSettings:
    """Combine one manifest with GARAGE environment variables.

    ``project_overrides`` applies the per-project variables (``GARAGE_REPO``, ``GARAGE_EVENTS_DIR`` and
    ``GARAGE_LOCAL_REPO_PATH``); a projects file turns them off because they cannot name a project.
    """
    events_value = (os.getenv("GARAGE_EVENTS_DIR") if project_overrides else None) or manifest.signals.path
    if events_value is None:
        events_dir = None
    else:
        events_dir = _manifest_relative_path(events_value, manifest_dir)

    data_dir = Path(os.getenv("GARAGE_DATA_DIR", "~/.garage")).expanduser()
    rules_path = _manifest_relative_path(manifest.detect.rules, manifest_dir)
    lookback_s = _duration_env("GARAGE_LOOKBACK", "24h")
    poll_interval_s = _duration_env("GARAGE_POLL_INTERVAL", "30s")
    planner_agent, planner_model = _planner(manifest)

    codex_mode = os.getenv("GARAGE_CODEX_MODE") or "never"
    if codex_mode not in MODES:
        raise ValueError(f"GARAGE_CODEX_MODE must be one of {', '.join(MODES)}")
    approval_mode = os.getenv("GARAGE_APPROVAL_MODE") or "ask"
    if approval_mode not in ("ask", "auto", "full-access"):
        raise ValueError("GARAGE_APPROVAL_MODE must be ask, auto, or full-access")
    return GarageSettings(
        approval_mode=approval_mode,
        codex_mode=codex_mode,
        manifest=manifest,
        manifest_dir=manifest_dir,
        repo=normalize_repo((os.getenv("GARAGE_REPO") if project_overrides else None) or manifest.app.repo),
        events_dir=events_dir,
        retention_days=manifest.signals.retention_days,
        rules_path=rules_path,
        detector=manifest.detect.detector,
        data_dir=data_dir,
        report=_bool_env("GARAGE_REPORT", False),
        dispatch=_bool_env("GARAGE_DISPATCH", False),
        github_token=os.getenv("GARAGE_GITHUB_TOKEN") or None,
        max_new_issues_per_day=_int_env("GARAGE_MAX_NEW_ISSUES_PER_DAY", manifest.report.max_new_issues_per_day),
        devin_api_key=os.getenv("DEVIN_API_KEY") or None,
        devin_org_id=os.getenv("DEVIN_ORG_ID") or None,
        devin_api_base_url=os.getenv("DEVIN_API_BASE_URL", "https://api.devin.ai"),
        devin_max_acu=_int_env("GARAGE_DEVIN_MAX_ACU", 5),
        dispatch_interval_s=_duration_env("GARAGE_DISPATCH_INTERVAL", manifest.dispatch.interval),
        outpost=manifest.dispatch.outpost,
        lookback_s=lookback_s,
        poll_interval_s=poll_interval_s,
        host=os.getenv("GARAGE_HOST", "127.0.0.1"),
        port=_int_env("GARAGE_PORT", 8770),
        bridge_token=os.getenv("GARAGE_BRIDGE_TOKEN") or None,
        local_timeout_s=_duration_env("GARAGE_LOCAL_TIMEOUT", "1h"),
        local_max_concurrent=_int_env("GARAGE_LOCAL_MAX_CONCURRENT", 2),
        codex_path=os.getenv("GARAGE_CODEX_PATH", "codex"),
        claude_path=os.getenv("GARAGE_CLAUDE_PATH", "claude"),
        local_model=os.getenv("GARAGE_LOCAL_MODEL") or None,
        claude_allowed_tools=os.getenv("GARAGE_CLAUDE_ALLOWED_TOOLS", "Read,Edit,Write,Bash,Glob,Grep"),
        local_repo_path=_manifest_relative_path(
            os.getenv("GARAGE_LOCAL_REPO_PATH") if project_overrides else None, manifest_dir
        ),
        project=manifest.app.id,
        intake=_bool_env("GARAGE_INTAKE", False),
        intake_interval_s=_duration_env("GARAGE_INTAKE_INTERVAL", "60s"),
        max_open=_positive_int_env("GARAGE_MAX_OPEN", manifest.dispatch.max_open),
        max_attempts=_positive_int_env("GARAGE_MAX_ATTEMPTS", manifest.dispatch.max_attempts),
        planner_agent=planner_agent,
        planner_model=planner_model,
    )
