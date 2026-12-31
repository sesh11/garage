#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")"
source Tools/paths.sh
flags=""
case ${1:-dev} in
  dev) name="Garage Dev"; executable=GarageDev; flags="-D GARAGE_DEV" ;;
  production) name=Garage; executable=Garage ;;
  *) echo "Usage: ./build.sh [dev|production]" >&2; exit 2 ;;
esac
mkdir -p build/cache
stage=$(mktemp -d "$PWD/build/stage.XXXXXX")
app="$stage/$name.app"
mkdir -p "$app/Contents/MacOS" "$app/Contents/Resources"
export CLANG_MODULE_CACHE_PATH="$PWD/build/cache"
swiftc $flags -j 6 -swift-version 5 -parse-as-library -target arm64-apple-macosx14.0 Sources/Workspace/*.swift Sources/Garage/*.swift -o "$app/Contents/MacOS/$executable"
plist="$app/Contents/Info.plist"
cp Info.plist "$plist"
if [[ $name == Garage ]]; then
  plutil -replace CFBundleIdentifier -string com.sesh11.GarageMac "$plist"
  plutil -replace CFBundleName -string Garage "$plist"
  plutil -replace CFBundleExecutable -string Garage "$plist"
fi
revision=$(git rev-parse HEAD)
if [[ -n $(git status --porcelain) ]]; then revision="$revision-dirty"; fi
plutil -insert GarageRevision -string "$revision" "$plist"
cp Bridge/garage_mac.py "$app/Contents/Resources/"
engine="$app/Contents/Resources/engine"
mkdir -p "$engine"
rsync -a --exclude __pycache__ --exclude '*.pyc' "$engine_root"/src/garage "$engine_root"/packages/garage-sdk/src/garage_sdk "$engine/"
cp "$engine_root"/LICENSE "$engine/"
swift $flags Tools/Icon.swift "$app/Contents/Resources/Garage.icns"
codesign --force --sign - "$app"
codesign --verify --strict "$app"
if [[ $name == "Garage Dev" ]]; then
  if [[ -e "build/$name.app" ]]; then mv "build/$name.app" "$stage/previous.bundle"; fi
  mv "$app" "build/$name.app"
  app="$PWD/build/$name.app"
fi
echo "$app"
