#!/bin/bash
set -eu
cd "$(dirname "$0")"
mkdir -p build/cache
export CLANG_MODULE_CACHE_PATH="$PWD/build/cache"
swiftc Sources/Workspace/*.swift Tests/WorkspaceTests/main.swift -o build/workspace-tests
build/workspace-tests
source Tools/paths.sh
GARAGE_PYTHON_ROOT="$engine_root" "$engine_root/.venv/bin/python" -IB Tests/test_bridge.py
