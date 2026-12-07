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
# Copy the versioned Help source, illustrations and linked reference files together.
mkdir -p "$APP/Contents/Resources/Help"
cp -R docs/. "$APP/Contents/Resources/Help/"
# Shortcuts actions (docs/LABEL-REQUESTS.md). SwiftPM does not run Xcode's App Intents metadata step, so run it
# here from the compiler's constant-value files. Best effort: without it the app is complete, but Shortcuts does not
# list "Preview Label" and "Request a Label". Needs Xcode (not only the Command Line Tools).
add_app_intents_metadata() {
  local dev tool xcode_version arch work
  dev="${DEVELOPER_DIR:-$(xcode-select -p 2>/dev/null || true)}"
  tool="$dev/Toolchains/XcodeDefault.xctoolchain/usr/bin/appintentsmetadataprocessor"
  if [ ! -x "$tool" ]; then dev="/Applications/Xcode.app/Contents/Developer"; tool="$dev/Toolchains/XcodeDefault.xctoolchain/usr/bin/appintentsmetadataprocessor"; fi
  [ -x "$tool" ] || { echo "note: appintentsmetadataprocessor not found; Shortcuts actions are not packaged"; return 0; }
  xcode_version="$(plutil -extract ProductBuildVersion raw "$dev/../version.plist" 2>/dev/null || true)"
  [ -n "$xcode_version" ] || { echo "note: Xcode version unknown; Shortcuts actions are not packaged"; return 0; }
  arch="$(uname -m)"
  work="$(mktemp -d)"
  find "${SWIFTPM_BUILD_DIR:-$PWD/.build}" -path '*elease*' -path '*SupvanPrintApp*' -name '*.swiftconstvalues' 2>/dev/null > "$work/const.txt"
  if [ ! -s "$work/const.txt" ]; then rm -rf "$work"; echo "note: no constant-value files from this build; Shortcuts actions are not packaged"; return 0; fi
  ls "$PWD"/Sources/SupvanPrintApp/*.swift > "$work/sources.txt"
  if "$tool" --output "$work/out" --toolchain-dir "$dev/Toolchains/XcodeDefault.xctoolchain" --module-name SupvanPrintApp \
       --sdk-root "${SDKROOT:-$(xcrun --sdk macosx --show-sdk-path)}" --xcode-version "$xcode_version" --platform-family macOS \
       --deployment-target 14.0 --target-triple "$arch-apple-macos14.0" --source-file-list "$work/sources.txt" \
       --swift-const-vals-list "$work/const.txt" --force --quiet-warnings >/dev/null 2>&1 && [ -d "$work/out/Metadata.appintents" ]; then
    cp -R "$work/out/Metadata.appintents" "$APP/Contents/Resources/"
    echo "Packaged Shortcuts actions (Metadata.appintents)"
  else
    echo "note: App Intents metadata could not be generated; Shortcuts actions are not packaged"
  fi
  rm -rf "$work"
}
add_app_intents_metadata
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
