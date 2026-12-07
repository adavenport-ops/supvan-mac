#!/usr/bin/env bash
# Build "Supvan Print.app" from the SwiftPM executable: release build, bundle
# with Info.plist (Bluetooth usage description), ad-hoc signature.
set -euo pipefail
cd "$(dirname "$0")/.."

APP="dist/Supvan Print.app"
swift build -c release --product SupvanPrintApp
swift build -c release --product supvan-mcp
swift build -c release --product supvan-preview
BIN="$(swift build -c release --show-bin-path)/SupvanPrintApp"

rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
cp "$BIN" "$APP/Contents/MacOS/SupvanPrint"
cp "$(dirname "$BIN")/supvan-mcp" "$APP/Contents/MacOS/supvan-mcp"
codesign --force --sign - "$APP/Contents/MacOS/supvan-mcp"
cp "$(dirname "$BIN")/supvan-preview" "$APP/Contents/MacOS/supvan-preview"
codesign --force --sign - "$APP/Contents/MacOS/supvan-preview"
# SwiftPM resource bundles (fonts, templates, icons). They go in
# Contents/Resources, not the bundle root: codesign rejects files at the root,
# and SupvanLabels looks in Contents/Resources first (LabelResources.swift).
for b in "$(dirname "$BIN")"/*.bundle; do [ -e "$b" ] && cp -R "$b" "$APP/Contents/Resources/"; done
cp Resources/App-Info.plist "$APP/Contents/Info.plist"
cp Resources/AppIcon.icns "$APP/Contents/Resources/"
# Marketing version comes from the latest v* tag (0.1.0 until the first tag);
# CFBundleVersion must be numeric (notarisation, LaunchServices), so it is the
# commit count; the short hash goes in SupvanGitCommit for bug reports.
VERSION="$(git describe --tags --abbrev=0 --match 'v[0-9]*' 2>/dev/null || echo 0.1.0)"
BUILD="$(git rev-list --count HEAD 2>/dev/null || echo 0)"
COMMIT="$(git rev-parse --short HEAD 2>/dev/null || echo unknown)"
/usr/libexec/PlistBuddy -c "Delete :SupvanGitCommit" "$APP/Contents/Info.plist" 2>/dev/null || true
/usr/libexec/PlistBuddy -c "Add :SupvanGitCommit string ${COMMIT}" "$APP/Contents/Info.plist" || true
/usr/libexec/PlistBuddy -c "Set :CFBundleShortVersionString ${VERSION#v}" "$APP/Contents/Info.plist" || true
/usr/libexec/PlistBuddy -c "Set :CFBundleVersion ${BUILD}" "$APP/Contents/Info.plist" \
  || /usr/libexec/PlistBuddy -c "Add :CFBundleVersion string ${BUILD}" "$APP/Contents/Info.plist" || true
codesign --force --sign - "$APP"
echo "Built $APP"
