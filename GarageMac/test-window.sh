#!/bin/bash
set -eu
cd "$(dirname "$0")"
export CLANG_MODULE_CACHE_PATH="$PWD/build/cache"
mkdir -p build/cache
swiftc -j 6 -D UI_CHECK -swift-version 5 -parse-as-library -target arm64-apple-macosx14.0 Sources/Workspace/*.swift Sources/Garage/{Chat,Details,Store,Workspace,Projects,Settings,PermissionControls}.swift Tests/Window.swift -o build/WindowTest
dir=$(mktemp -d "$PWD/build/ui.XXXXX")
build/WindowTest "$dir"
build/WindowTest "$dir"
test -s "$dir/reopen.png"
test -s "$dir/workflow.png"
echo "$dir"
