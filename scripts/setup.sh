#!/bin/sh
set -eu
cd "$(dirname "$0")/.."
vendor=.build/vendor
mkdir -p "$vendor/include"
release=sherpa-onnx-v2.0.1-osx-arm64-static-no-tts-lib
model=sherpa-onnx-sense-voice-zh-en-ja-ko-yue-int8-2024-07-17

part_file=""
trap 'if [ -n "$part_file" ]; then rm -f "$part_file"; fi' EXIT
trap 'exit 1' HUP INT TERM

download() {
    if [ ! -f "$2" ]; then
        part_file="$2.part"
        curl --proto '=https' --tlsv1.2 --fail --location --retry 2 --output "$part_file" "$1"
        printf '%s  %s\n' "$3" "$part_file" | shasum -a 256 -c -
        mv "$part_file" "$2"
        part_file=""
    else
        printf '%s  %s\n' "$3" "$2" | shasum -a 256 -c -
    fi
}

download "https://github.com/k2-fsa/sherpa-onnx/releases/download/v2.0.1/$release.tar.bz2" \
    "$vendor/sherpa.tar.bz2" 69413605e7d0d1286d40fbf66e898f7abb53f350d6057cbd154ea2e3f1437d2a
download "https://raw.githubusercontent.com/k2-fsa/sherpa-onnx/v2.0.1/sherpa-onnx/c-api/c-api.h" \
    "$vendor/include/c-api.h" 5698f38ba09ad2bdf085c56a6cbbd7741acf15e25f4ce5c7097b9702cadf437f
tar -xf "$vendor/sherpa.tar.bz2" -C "$vendor"

if [ "${1:-}" = "--model" ]; then
    download "https://github.com/k2-fsa/sherpa-onnx/releases/download/asr-models/$model.tar.bz2" \
        "$vendor/sensevoice.tar.bz2" 7d1efa2138a65b0b488df37f8b89e3d91a60676e416f515b952358d83dfd347e
    tar -xf "$vendor/sensevoice.tar.bz2" -C "$vendor"
    destination="$HOME/Library/Application Support/audio_input/models/sensevoice-small"
    mkdir -p "$destination"
    for file in model.int8.onnx tokens.txt; do
        if [ ! -f "$destination/$file" ]; then
            cp "$vendor/$model/$file" "$destination/$file.part"
            mv "$destination/$file.part" "$destination/$file"
        fi
    done
fi
