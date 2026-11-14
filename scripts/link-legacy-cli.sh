#!/bin/sh
# After `swift build`, create AudioInput -> VoxInput in the product directory
# so existing CLI paths keep working. This is a symlink, not a second bundle.
set -eu
cd "$(dirname "$0")/.."
export CLANG_MODULE_CACHE_PATH="$PWD/.build/ModuleCache"
bin_path="$(swift build --manifest-cache local --show-bin-path "$@")"
if [ ! -e "$bin_path/VoxInput" ] && [ ! -L "$bin_path/VoxInput" ]; then
    printf '%s\n' "Build VoxInput first (swift build). Missing: $bin_path/VoxInput" >&2
    exit 1
fi
ln -sfn VoxInput "$bin_path/AudioInput"
printf '%s\n' "$bin_path/AudioInput"
