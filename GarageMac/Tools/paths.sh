# Source from the Mac project root. Linked worktrees share this Git directory.
common=$(git rev-parse --path-format=absolute --git-common-dir)
source_root=$(dirname "$common")
engine_root="${GARAGE_PYTHON_ROOT:-$(dirname "$source_root")/garage-python}"
if [[ ! -d "$engine_root/src/garage" || ! -d "$engine_root/packages/garage-sdk/src/garage_sdk" ]]; then
    echo "Set GARAGE_PYTHON_ROOT to the local Python Garage checkout." >&2
    exit 1
fi
