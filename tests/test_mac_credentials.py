"""No real Keychain, configuration or network I/O."""

import os
import sys
import json
from pathlib import Path
from dataclasses import replace
from unittest.mock import Mock

import pytest
from conftest import example_manifest

from garage import mac_credentials
from garage.settings import settings_from_env


def test_service_keychain_is_explicit_and_scoped(monkeypatch: pytest.MonkeyPatch) -> None:
    original = replace(
        settings_from_env(example_manifest()), github_token="existing", devin_api_base_url="https://example.invalid"
    )
    monkeypatch.setattr(sys, "platform", "darwin")
    read = Mock(side_effect=lambda name: f"fixture-{name}")
    monkeypatch.setattr(mac_credentials, "_read_key", read)
    before = dict(os.environ)
    assert mac_credentials.service_credentials([original]) == [original]
    directory = Path.home() / "Library/Application Support/Garage for Mac"
    directory.mkdir(parents=True)
    file = directory / "Connectors.json"

    def write(shared: bool) -> None:
        file.write_text(
            json.dumps(
                {
                    "entries": [
                        {
                            "id": name,
                            "kind": name,
                            "hasKey": True,
                            "organization": "test_org",
                            "shareWithService": shared,
                        }
                        for name in ("github", "devin", "custom")
                    ]
                }
            )
        )

    write(False)
    assert mac_credentials.service_credentials([original]) == [original]
    read.assert_not_called()
    write(True)
    updated = mac_credentials.service_credentials([original, original])
    assert read.call_count == 2
    for p in updated:
        assert p.github_token == "fixture-github"
        assert p.devin_api_key == "fixture-devin" and p.devin_org_id == "test_org"
        assert p.devin_api_base_url == "https://api.devin.ai"
        assert p.needs_approval == original.needs_approval and p.dispatch == original.dispatch
    assert dict(os.environ) == before
    monkeypatch.setattr(mac_credentials, "_read_key", lambda name: None)
    [missing] = mac_credentials.service_credentials([original])
    assert missing.github_token is None and missing.devin_api_key is None
