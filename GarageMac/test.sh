#!/bin/bash
set -eu
cd "$(dirname "$0")"
mkdir -p build/cache
export CLANG_MODULE_CACHE_PATH="$PWD/build/cache"
swiftc Sources/Workspace/*.swift Tests/WorkspaceTests/main.swift -o build/workspace-tests
build/workspace-tests
source Tools/paths.sh
python="$engine_root/.venv/bin/python"
if [[ ! -x "$python" && -x "$source_root/.venv/bin/python" ]]; then
  python="$source_root/.venv/bin/python"
fi
GARAGE_PYTHON_ROOT="$engine_root" "$python" -IB Tests/test_bridge.py
