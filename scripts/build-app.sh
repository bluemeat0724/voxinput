#!/bin/sh
set -eu
caller_pwd="$PWD"
cd "$(dirname "$0")/.."

if [ "${1:-}" = --release ]; then
    if [ "$#" -lt 2 ]; then
        printf '%s\n' "Usage: sh scripts/build-app.sh --release STAGING_DIRECTORY" >&2
        exit 1
    fi
    case "$2" in
        /*) destination="$2" ;;
        *) destination="$caller_pwd/$2" ;;
    esac
    name=VoxInput
    shift 2
else
    destination="$HOME/Applications"
    name="VoxInput 开发版"
    set -- -Xswiftc -DVOXINPUT_DEV "$@"
fi
app="$destination/$name.app"
# Keep the verification build's identifier so macOS can reuse its grants.
dev_id=local.audio-input.phase1-check

check_stopped() {
    if [ ! -d "$app" ]; then
        return
    fi
    processes="$(ps -xo comm=)"
    if printf '%s\n' "$processes" | grep -Fxq \
        -e "$app/Contents/MacOS/VoxInput" -e "$app/Contents/MacOS/AudioInput"; then
        printf '%s\n' "Quit $name before replacing its app bundle." >&2
        exit 1
    fi
}

mkdir -p "$PWD/.build" "$destination"
# ponytail: dev and release share SwiftPM output. Use separate scratch paths if parallel builds matter.
exec 9>"$PWD/.build/.voxinput-build.lock"
/usr/bin/lockf 9
if [ "$name" != VoxInput ]; then
    exec 8>"$destination/.voxinput-dev.lock"
    /usr/bin/lockf 8
fi
if [ -e "$app" ] || [ -L "$app" ]; then
    if [ "$name" = VoxInput ] || [ -L "$app" ] ||
        [ "$(/usr/libexec/PlistBuddy -c 'Print :CFBundleIdentifier' "$app/Contents/Info.plist")" != "$dev_id" ]; then
        printf '%s\n' "Unexpected app at $app. Move it before building." >&2
        exit 1
    fi
fi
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
ln -sfn VoxInput "$bin_path/AudioInput"
staging="$(mktemp -d "$destination/.voxinput-build.XXXXXX")"
trap '
    if [ -d "$staging/previous" ] && [ ! -e "$app" ]; then
        mv "$staging/previous" "$app" || exit 1
    fi
    rm -rf "$staging"
' EXIT
trap 'exit 1' HUP INT TERM
bundle="$staging/$name.app"
mkdir -p "$bundle/Contents/MacOS" "$bundle/Contents/Resources"
plist="$bundle/Contents/Info.plist"
cp scripts/resources/Info.plist "$plist"
if [ "$name" != VoxInput ]; then
    /usr/libexec/PlistBuddy -c "Set :CFBundleIdentifier $dev_id" -c "Set :CFBundleName $name" "$plist"
fi
cp "$binary" "$bundle/Contents/MacOS/VoxInput"
ln -sfn VoxInput "$bundle/Contents/MacOS/AudioInput"
cp scripts/resources/recognition-test.wav scripts/resources/StatusVTemplate.pdf "$bundle/Contents/Resources/"
cp Sources/AudioInput/Resources/correction-models.json "$bundle/Contents/Resources/"
cp -R Sources/AudioInput/Resources/en.lproj Sources/AudioInput/Resources/zh-Hans.lproj "$bundle/Contents/Resources/"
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
if [ -d "$app" ]; then
    mv "$app" "$staging/previous"
fi
mv "$bundle" "$destination/"
printf '%s\n' "$app"
