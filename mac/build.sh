#!/bin/sh
# Builds "Private Flow.app" and installs it in /Applications.
# Signs with the identity named in SIGN_IDENTITY (default "Private Flow Local"),
# so macOS keeps its Microphone and Accessibility permissions across rebuilds.
# Falls back to an ad-hoc signature, which needs those permissions granted again.
set -e
cd "$(dirname "$0")"
APP="build/Private Flow.app"
rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS"
cp Info.plist "$APP/Contents/"
swiftc -O -swift-version 5 main.swift -o "$APP/Contents/MacOS/PrivateFlow"
mkdir -p "$APP/Contents/Resources" build/AppIcon.iconset
"$APP/Contents/MacOS/PrivateFlow" --write-icon build/AppIcon.iconset
iconutil -c icns build/AppIcon.iconset -o "$APP/Contents/Resources/AppIcon.icns"
IDENTITY="${SIGN_IDENTITY:-Private Flow Local}"
codesign --force --sign "$IDENTITY" "$APP" 2>/dev/null || {
  echo "Signing identity \"$IDENTITY\" not usable; signing ad hoc"
  codesign --force --sign - "$APP"
}
pkill -x PrivateFlow 2>/dev/null || true
rm -rf "/Applications/Private Flow.app"
cp -R "$APP" /Applications/
echo "Installed /Applications/Private Flow.app"
