#!/bin/bash
# Builds Overhear.app (release), signs it, and installs it to /Applications.
#   scripts/build-app.sh            build + install
#   scripts/build-app.sh --no-install
set -euo pipefail
cd "$(dirname "$0")/.."

swift build -c release --product Overhear
BIN=".build/release/Overhear"
APP="build/Overhear.app"

if [ ! -f Resources/AppIcon.icns ]; then
  swift scripts/make-icon.swift build/AppIcon.iconset
  iconutil -c icns build/AppIcon.iconset -o Resources/AppIcon.icns
fi

rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
cp "$BIN" "$APP/Contents/MacOS/Overhear"
cp Resources/Info.plist "$APP/Contents/Info.plist"
cp Resources/AppIcon.icns "$APP/Contents/Resources/AppIcon.icns"
cp Sources/SpeechKit/LICENSE-speech-swift "$APP/Contents/Resources/"

# A stable signing identity keeps the microphone and system-audio permissions
# across rebuilds (macOS ties them to the signature). Falls back to ad-hoc.
IDENTITY="${OVERHEAR_SIGN_IDENTITY:-$(security find-identity -v -p codesigning | awk -F'"' '/Apple Development/ {print $2; exit}')}"
codesign --force --sign "${IDENTITY:--}" --options runtime --entitlements Resources/Overhear.entitlements "$APP"
codesign --verify --strict "$APP"
echo "Built $APP (signed: ${IDENTITY:-ad-hoc})"

if [ "${1:-}" != "--no-install" ]; then
  pkill -x Overhear 2>/dev/null && sleep 1 || true
  rm -rf /Applications/Overhear.app
  cp -R "$APP" /Applications/Overhear.app
  echo "Installed /Applications/Overhear.app"
fi
