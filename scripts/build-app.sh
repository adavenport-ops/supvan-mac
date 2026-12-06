#!/usr/bin/env bash
# Build "Supvan Print.app" from the SwiftPM executable: release build, bundle
# with Info.plist (Bluetooth usage description), ad-hoc signature.
set -euo pipefail
cd "$(dirname "$0")/.."

APP="dist/Supvan Print.app"
swift build -c release --product SupvanPrintApp
BIN="$(swift build -c release --show-bin-path)/SupvanPrintApp"

rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
cp "$BIN" "$APP/Contents/MacOS/SupvanPrint"
cp Resources/App-Info.plist "$APP/Contents/Info.plist"
VERSION="$(git describe --tags --always 2>/dev/null || echo 0.0.0)"
/usr/libexec/PlistBuddy -c "Set :CFBundleShortVersionString ${VERSION#v}" "$APP/Contents/Info.plist" || true
codesign --force --sign - "$APP"
echo "Built $APP"
