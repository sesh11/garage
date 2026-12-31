#!/bin/bash
# Run after offline verification, when ready for the existing live poller to resume.
set -euo pipefail
cd "$(dirname "$0")"
uv="$HOME/.local/bin/uv"
export UV_TOOL_DIR="$HOME/.local/share/uv/tools" UV_TOOL_BIN_DIR="$HOME/.local/bin"
plist="$HOME/Library/LaunchAgents/ai.garage.serve.plist"
if [[ ${1:-} == --stage-only ]]; then
    export UV_TOOL_DIR="$PWD/build/uv-fixture/tools" UV_TOOL_BIN_DIR="$PWD/build/uv-fixture/bin"
else
    if [[ "$(plutil -extract ProgramArguments.5 raw -o - "$plist")" != "$UV_TOOL_DIR/garage/bin/garage" ]]; then
        echo "Unexpected Garage service path. Nothing changed." >&2
        exit 1
    fi
    echo "This installs the two local wheels and restarts the Garage LaunchAgent."
    echo "Live polling will resume. Already-approved work can start and incur charges."
    read -r -p "Type activate to proceed, or press Return to cancel. " reply
    [[ "$reply" == activate ]] || exit 0
fi
"$uv" tool install --offline --force --reinstall-package garage --reinstall-package garage-sdk \
    --with "$PWD"/build/wheels/garage_sdk-*.whl "$PWD"/build/wheels/garage-*.whl
"$UV_TOOL_DIR/garage/bin/python" -IB -c '
from garage_sdk.api import MAX_REQUEST_CHARS
from garage_sdk import redact_text
from garage import cli
assert MAX_REQUEST_CHARS == 30000 and len(redact_text("x" * 7000)) == 7000
'
if [[ ${1:-} == --stage-only ]]; then
    echo "Isolated install verified. No service changes."
    exit 0
fi
"$UV_TOOL_DIR/garage/bin/garage" service restart
port=$(plutil -extract EnvironmentVariables.GARAGE_PORT raw -o - "$plist")
"$UV_TOOL_DIR/garage/bin/python" -IB - "$port" <<'PY'
import httpx,sys,time
with httpx.Client(trust_env=False,timeout=2) as client:
    for _ in range(30):
        try:
            response = client.get(f"http://127.0.0.1:{int(sys.argv[1])}/api/health")
            if response.json().get("full_request_chars")==30000:
                print("Garage now supports 30,000 characters including selected memory. Review your draft again.")
                break
        except (httpx.HTTPError, ValueError):
            pass
        time.sleep(1)
    else:
        sys.exit("Long-request support was not confirmed. Check the service before filing.")
PY
