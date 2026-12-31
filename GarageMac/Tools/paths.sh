# Prefer the engine in the same Git revision. Also support standalone Mac checkouts.
common=$(git rev-parse --path-format=absolute --git-common-dir)
source_root=$(dirname "$common")
default_engine="$(dirname "$source_root")/garage-python"
if [[ -d ../src/garage && -d ../packages/garage-sdk ]]; then
    default_engine=$(cd .. && pwd)
fi
engine_root="${GARAGE_PYTHON_ROOT:-$default_engine}"
if [[ ! -d "$engine_root/src/garage" || ! -d "$engine_root/packages/garage-sdk/src/garage_sdk" ]]; then
    echo "Set GARAGE_PYTHON_ROOT to the local Python Garage checkout." >&2
    exit 1
fi
