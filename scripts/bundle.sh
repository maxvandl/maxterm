#!/bin/zsh
# Builds dist/MaxTerm.app: release binary, AppIcon.icns, Packaging/Info.plist, SwiftPM resource bundles,
# ad-hoc signature with the hardened runtime.
# Usage: scripts/bundle.sh
set -euo pipefail
cd "$(dirname "$0")/.."

swift build -c release
BIN="$(swift build -c release --show-bin-path)"
APP=dist/MaxTerm.app
rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
cp "$BIN/MaxTerm" "$APP/Contents/MacOS/MaxTerm"
# SwiftPM resource bundles (ours and dependencies') are looked up in Contents/Resources.
for b in "$BIN"/*.bundle(N); do cp -R "$b" "$APP/Contents/Resources/"; done

# Icon: render the PNG, then build every size macOS asks for.
ICONSET="$(mktemp -d)/AppIcon.iconset"
mkdir -p "$ICONSET"
SRC=Sources/MaxTerm/Resources/AppIcon.png
swift scripts/make-icon.swift "$SRC" >/dev/null
for s in 16 32 128 256 512; do
  sips -z $s $s "$SRC" --out "$ICONSET/icon_${s}x${s}.png" >/dev/null
  sips -z $((s * 2)) $((s * 2)) "$SRC" --out "$ICONSET/icon_${s}x${s}@2x.png" >/dev/null
done
iconutil -c icns "$ICONSET" -o "$APP/Contents/Resources/AppIcon.icns"

# Info.plist with the version filled in (VERSION env var, default: latest git tag or 0.1.0).
VERSION="${VERSION:-$(git describe --tags --abbrev=0 2>/dev/null | sed 's/^v//' || true)}"
VERSION="${VERSION:-0.1.0}"
sed "s/\$(VERSION)/$VERSION/" Packaging/Info.plist > "$APP/Contents/Info.plist"

# Hardened runtime: ignores DYLD_* injection and enforces library validation (no entitlements needed).
codesign --force --deep --options runtime --sign - "$APP"
echo "built $APP"
