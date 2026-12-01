#!/bin/bash
set -euo pipefail

ROOT="$(cd "$(dirname "$0")" && pwd)"
ARCH="$(uname -m)"
TARGET="${ARCH}-apple-macos12.0"
OUT="$ROOT/app/native/bin"
mkdir -p "$OUT"
swiftc -O \
  -target "$TARGET" \
  -framework AppKit \
  -framework Carbon \
  -o "$OUT/speakeasy-native" \
   "$ROOT/Sources/Model.swift" \
   "$ROOT/Sources/Pane.swift" \
   "$ROOT/Sources/PowerPoint.swift" \
   "$ROOT/app/native/main.swift"
mkdir -p "$ROOT/app/src-tauri/resources"
cp "$OUT/speakeasy-native" "$ROOT/app/src-tauri/resources/speakeasy-native"
