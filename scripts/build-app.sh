#!/bin/sh
set -eu
cd "$(dirname "$0")/.."
app="$PWD/.build/VoxInput.app"
legacy_app="$PWD/.build/AudioInput.app"

check_stopped() {
    processes="$(ps -axo comm=)"
    for comm in \
        "$app/Contents/MacOS/VoxInput" \
        "$app/Contents/MacOS/AudioInput" \
        "$legacy_app/Contents/MacOS/VoxInput" \
        "$legacy_app/Contents/MacOS/AudioInput"
    do
        if printf '%s\n' "$processes" | grep -Fxq "$comm"; then
            printf '%s\n' "Quit VoxInput before replacing its app bundle." >&2
            exit 1
        fi
    done
}

link_legacy_cli() {
    bin_dir="$1"
    if [ -e "$bin_dir/VoxInput" ] || [ -L "$bin_dir/VoxInput" ]; then
        ln -sfn VoxInput "$bin_dir/AudioInput"
    fi
}

check_stopped
identity="${AUDIO_INPUT_SIGNING_IDENTITY:-}"
if [ -z "$identity" ]; then
    identity="$(/usr/bin/security find-identity -p codesigning | awk \
        '/^[[:space:]]*[0-9]+\) [[:xdigit:]]+ "AudioInput Local Signing"/ && !seen[$2]++ { print $2 }')"
    if [ -z "$identity" ]; then
        printf '%s\n' "Run sh scripts/create-signing-identity.sh once to set up local signing." >&2
        exit 1
    fi
fi
if ! printf '%s\n' "$identity" | grep -Eq '^[0-9A-Fa-f]{40}$' ||
    [ "$(printf '%s\n' "$identity" | wc -l | tr -d ' ')" -ne 1 ]; then
    printf '%s\n' "Expected one signing certificate fingerprint. Set AUDIO_INPUT_SIGNING_IDENTITY to its SHA-1 fingerprint." >&2
    exit 1
fi
export CLANG_MODULE_CACHE_PATH="$PWD/.build/ModuleCache"
swift build -c release --manifest-cache local -debug-info-format none "$@"
bin_path="$(swift build -c release --manifest-cache local --show-bin-path "$@")"
binary="$bin_path/VoxInput"
link_legacy_cli "$bin_path"
staging="$(mktemp -d "$PWD/.build/VoxInput.XXXXXX")"
trap 'rm -rf "$staging"' EXIT
bundle="$staging/VoxInput.app"
mkdir -p "$bundle/Contents/MacOS" "$bundle/Contents/Resources"
cp scripts/Info.plist "$bundle/Contents/Info.plist"
cp "$binary" "$bundle/Contents/MacOS/VoxInput"
ln -sfn VoxInput "$bundle/Contents/MacOS/AudioInput"
cp scripts/resources/recognition-test.wav scripts/resources/StatusVTemplate.pdf "$bundle/Contents/Resources/"
iconset="$staging/VoxInput.iconset"
mkdir "$iconset"
for size in 16 32 128 256 512; do
    /usr/bin/sips -z "$size" "$size" scripts/resources/serif.png --out "$iconset/icon_${size}x${size}.png" >/dev/null
    pixels=$((size * 2))
    /usr/bin/sips -z "$pixels" "$pixels" scripts/resources/serif.png --out "$iconset/icon_${size}x${size}@2x.png" >/dev/null
done
/usr/bin/iconutil -c icns "$iconset" -o "$bundle/Contents/Resources/VoxInput.icns"
/usr/bin/codesign --force --sign "$identity" --timestamp=none "$bundle"
/usr/bin/codesign --verify --strict "$bundle"
check_stopped
rm -rf "$app"
# Only replace the local .build compatibility path. Never touch /Applications.
if [ -L "$legacy_app" ] || [ -e "$legacy_app" ]; then
    rm -rf "$legacy_app"
fi
mv "$bundle" "$app"
ln -sfn VoxInput.app "$legacy_app"
printf '%s\n' "$app"
