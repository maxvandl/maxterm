#!/bin/zsh
# Builds dist/MaxTerm.app: release binary, AppIcon.icns, Packaging/Info.plist, SwiftPM resource bundles,
# ad-hoc signature with the hardened runtime.
# Usage: [ARCH=arm64|x86_64|intel|universal] [SIGN_IDENTITY=…] scripts/bundle.sh   (default: this Mac's architecture)
set -euo pipefail
cd "$(dirname "$0")/.."

ARCH="${ARCH:-}"
case "$ARCH" in
  "")         ARCH_FLAGS=() ;;
  arm64)      ARCH_FLAGS=(--arch arm64) ;;
  x86_64|intel) ARCH_FLAGS=(--arch x86_64) ;;
  universal)  ARCH_FLAGS=(--arch arm64 --arch x86_64) ;;
  *) echo "unknown ARCH '$ARCH' (use arm64, x86_64, intel or universal)" >&2; exit 1 ;;
esac

APP=dist/MaxTerm.app
rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
if [[ "$ARCH" == universal ]]; then
  # One build per architecture, joined with lipo: `swift build` with two --arch flags switches to the
  # Xcode build system, which cannot resolve SwiftTerm's build plugin.
  # Each binary is copied aside because some toolchains build every architecture into the same folder.
  THIN="$(mktemp -d)"
  for a in arm64 x86_64; do
    swift build -c release --arch $a
    BIN="$(swift build -c release --arch $a --show-bin-path)"
    cp "$BIN/MaxTerm" "$THIN/$a"
  done
  lipo -create "$THIN/arm64" "$THIN/x86_64" -output "$APP/Contents/MacOS/MaxTerm"
  rm -rf "$THIN"
else
  swift build -c release "${ARCH_FLAGS[@]}"
  BIN="$(swift build -c release "${ARCH_FLAGS[@]}" --show-bin-path)"
  cp "$BIN/MaxTerm" "$APP/Contents/MacOS/MaxTerm"
fi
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
# SIGN_IDENTITY names a "Developer ID Application: …" certificate for a build Apple can notarize, which also
# needs a secure timestamp; without it the signature is ad-hoc.
SIGN="${SIGN_IDENTITY:--}"
TIMESTAMP=(); [[ "$SIGN" == - ]] || TIMESTAMP=(--timestamp)
codesign --force --deep --options runtime "${TIMESTAMP[@]}" --sign "$SIGN" "$APP"
echo "built $APP ($(lipo -archs "$APP/Contents/MacOS/MaxTerm"))"
