#!/bin/bash
# Build SpeakEasy.app from Sources/main.swift
#
# Note: keep this file ASCII-only. A non-ASCII character immediately after a
# bare $VAR reference can get absorbed into the variable name.
set -euo pipefail

cd "$(dirname "$0")"

APP="build/SpeakEasy.app"
NAME="SpeakEasy"

rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"

ARCH="$(uname -m)"   # arm64 on Apple silicon, x86_64 on Intel

echo "Compiling for ${ARCH}..."
swiftc -O \
  -target "${ARCH}-apple-macos12.0" \
  -framework AppKit \
  -framework Carbon \
  -o "${APP}/Contents/MacOS/${NAME}" \
  Sources/*.swift

cp Info.plist "${APP}/Contents/Info.plist"

# Menu bar icons (template images; macOS recolors them for light/dark).
cp Resources/MenuBarIcon.png Resources/MenuBarIcon@2x.png \
   "${APP}/Contents/Resources/"

# Dock icon. sips and iconutil ship with macOS, so no extra tooling needed.
# Regenerate Resources/icon-source.png with Tools/make-icons.py if the art changes.
echo "Building icon..."
ICONSET="build/AppIcon.iconset"
rm -rf "${ICONSET}"
mkdir -p "${ICONSET}"
while read -r PX NAME; do
  [ -z "${PX}" ] && continue
  sips -z "${PX}" "${PX}" Resources/icon-source.png \
       --out "${ICONSET}/${NAME}.png" >/dev/null
done <<'ICONS'
16 icon_16x16
32 icon_16x16@2x
32 icon_32x32
64 icon_32x32@2x
128 icon_128x128
256 icon_128x128@2x
256 icon_256x256
512 icon_256x256@2x
512 icon_512x512
1024 icon_512x512@2x
ICONS
iconutil -c icns "${ICONSET}" -o "${APP}/Contents/Resources/AppIcon.icns"
rm -rf "${ICONSET}"

# Ad-hoc signature. Keeps macOS from re-prompting and keeps the hotkey
# registration and window level stable across rebuilds.
codesign --force --sign - "${APP}" >/dev/null 2>&1 || \
  echo "note: ad-hoc codesign skipped (not fatal)"

echo
echo "Built ${APP}"
echo
echo "Run it:     open ${APP}"
echo "Install it: cp -R ${APP} /Applications/"
