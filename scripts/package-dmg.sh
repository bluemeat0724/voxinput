#!/bin/sh
set -eu
cd "$(dirname "$0")/.."
mkdir -p "$PWD/.build"
staging="$(mktemp -d "$PWD/.build/VoxInput-dmg.XXXXXX")"
trap 'rm -rf "$staging"' EXIT
trap 'exit 1' HUP INT TERM
payload="$staging/payload"
sh scripts/build-app.sh --release "$payload" "$@"
app="$payload/VoxInput.app"
/usr/bin/codesign --verify --strict -R='identifier "local.audio-input"' "$app"
"$app/Contents/MacOS/VoxInput" --self-check
version="$(/usr/libexec/PlistBuddy -c 'Print :CFBundleShortVersionString' "$app/Contents/Info.plist")"
name="VoxInput-${version}-macOS-arm64"
ln -s /Applications "$payload/Applications"
cp -R "$PWD/scripts/resources/third-party-licenses" "$payload/Third-Party Licenses"
image="$name.dmg"
hdiutil create -volname "VoxInput $version" -srcfolder "$payload" -format UDZO "$staging/$image" >/dev/null
(cd "$staging" && shasum -a 256 "$image" > "$image.sha256")

dist="$PWD/.build/dist"
mkdir -p "$dist"
(
    /usr/bin/lockf 9
    # Publish the checksum last so an interrupted replacement leaves no stale hash.
    rm -f "$dist/$image.sha256"
    mv -f "$staging/$image" "$dist/"
    mv -f "$staging/$image.sha256" "$dist/"
) 9>"$PWD/.build/.package-dmg.lock"
printf '%s\n' "$dist/$image" "$dist/$image.sha256"
