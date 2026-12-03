#!/bin/sh
set -eu
cd "$(dirname "$0")/../.."

source="$PWD/scripts/codex-context-probe/main.swift"
runner="$PWD/scripts/codex-context-probe/run.sh"
build="$PWD/.build/codex-context-probe"
app="$build/VoxInput Codex Context Probe.app"
executable="$app/Contents/MacOS/CodexContextProbe"
stamp="$build/signed"

if [ ! -x "$executable" ] || [ ! -f "$stamp" ] || [ "$source" -nt "$stamp" ] || [ "$runner" -nt "$stamp" ]; then
    mkdir -p "$app/Contents/MacOS"
    rm -f "$stamp"
    cat > "$app/Contents/Info.plist" <<'PLIST'
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
    <key>CFBundleName</key>
    <string>VoxInput Codex Context Probe</string>
    <key>CFBundleIdentifier</key>
    <string>local.voxinput.codex-context-probe</string>
    <key>CFBundleExecutable</key>
    <string>CodexContextProbe</string>
    <key>CFBundlePackageType</key>
    <string>APPL</string>
    <key>CFBundleVersion</key>
    <string>1</string>
    <key>LSUIElement</key>
    <true/>
</dict>
</plist>
PLIST
    swiftc -swift-version 6 -parse-as-library -module-cache-path "$build/module-cache" "$source" -o "$executable"
    codesign --force --sign - "$app"
    touch "$stamp"
fi

exec "$executable" "$@"
