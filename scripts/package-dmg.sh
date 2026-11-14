#!/bin/sh
set -eu
cd "$(dirname "$0")/.."
app="$PWD/.build/VoxInput.app"
if [ ! -d "$app" ]; then
    printf '%s\n' "Build the app first: sh scripts/build-app.sh" >&2
    exit 1
fi
version="$(/usr/libexec/PlistBuddy -c 'Print :CFBundleShortVersionString' "$app/Contents/Info.plist")"
name="VoxInput-${version}-macOS-arm64"
staging="$(mktemp -d "$PWD/.build/VoxInput-dmg.XXXXXX")"
trap 'rm -rf "$staging"' EXIT
mkdir -p "$staging/$name"
cp -R "$app" "$staging/$name/VoxInput.app"
ln -s /Applications "$staging/$name/Applications"
cp -R "$PWD/scripts/resources/third-party-licenses" "$staging/$name/Third-Party Licenses"
image="$PWD/.build/${name}.dmg"
rm -f "$image"
hdiutil create -volname "VoxInput $version" -srcfolder "$staging/$name" -ov -format UDZO "$image" >/dev/null
(cd "$PWD/.build" && shasum -a 256 "${name}.dmg" > "${name}.dmg.sha256")
printf '%s\n' "$image"
printf '%s\n' "$image.sha256"
