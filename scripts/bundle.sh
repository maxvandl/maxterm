#!/bin/zsh
# Builds dist/MaxTerm.app: release binary, AppIcon.icns, Info.plist, SwiftPM resource bundles, ad-hoc signature.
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

cat > "$APP/Contents/Info.plist" <<'PLIST'
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
  <key>CFBundleName</key><string>MaxTerm</string>
  <key>CFBundleDisplayName</key><string>MaxTerm</string>
  <key>CFBundleIdentifier</key><string>app.maxterm.MaxTerm</string>
  <key>CFBundleExecutable</key><string>MaxTerm</string>
  <key>CFBundleIconFile</key><string>AppIcon</string>
  <key>CFBundlePackageType</key><string>APPL</string>
  <key>CFBundleShortVersionString</key><string>1.0</string>
  <key>CFBundleVersion</key><string>1</string>
  <key>LSMinimumSystemVersion</key><string>13.0</string>
  <key>LSApplicationCategoryType</key><string>public.app-category.developer-tools</string>
  <key>NSHighResolutionCapable</key><true/>
  <key>NSPrincipalClass</key><string>NSApplication</string>
</dict>
</plist>
PLIST

# Hardened runtime: ignores DYLD_* injection and enforces library validation (no entitlements needed).
codesign --force --deep --options runtime --sign - "$APP"
echo "built $APP"
