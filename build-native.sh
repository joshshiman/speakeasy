#!/bin/bash
# Build the Swift helper and put it where the shell looks for it.
#
# The helper used to be compiled from a list of Swift files. That list went
# stale the moment the package was split into targets, and a script that names
# sources is a script that has to be edited every time the code moves. So:
# build the product, take the binary from SwiftPM, and copy it.
set -euo pipefail

ROOT="$(cd "$(dirname "$0")" && pwd)"
OUT="$ROOT/app/native/bin"
RESOURCES="$ROOT/app/src-tauri/resources"

mkdir -p "$OUT" "$RESOURCES"

swift build --package-path "$ROOT" --product speakeasy-native --configuration release

BIN="$(swift build --package-path "$ROOT" --product speakeasy-native \
       --configuration release --show-bin-path)/speakeasy-native"

if [ ! -x "$BIN" ]; then
  echo "build-native.sh: swift build did not produce $BIN" >&2
  exit 1
fi

install -m 0755 "$BIN" "$OUT/speakeasy-native"
install -m 0755 "$BIN" "$RESOURCES/speakeasy-native"

echo "helper: $OUT/speakeasy-native"
