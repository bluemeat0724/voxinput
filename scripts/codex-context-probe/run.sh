#!/bin/sh
set -eu
cd "$(dirname "$0")/../.."

executable="$HOME/Applications/VoxInput 开发版.app/Contents/MacOS/VoxInput"
if [ ! -x "$executable" ] || [ Sources/AudioInput/Enhancement/CodexContextProbe.swift -nt "$executable" ]; then
    sh scripts/build-app.sh
fi
exec "$executable" --codex-context-probe "$@"
