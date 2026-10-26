#!/bin/zsh
# Builds dist/MaxTerm.app (via bundle.sh) and packs it into a DMG with an Applications link:
# dist/MaxTerm.dmg for this Mac's architecture, dist/MaxTerm-<arch>.dmg when ARCH is set.
# Usage: [ARCH=arm64|x86_64|intel|universal] scripts/dmg.sh
set -euo pipefail
cd "$(dirname "$0")/.."

scripts/bundle.sh
case "${ARCH:-}" in
  "")    DMG=dist/MaxTerm.dmg ;;
  intel) DMG=dist/MaxTerm-x86_64.dmg ;;
  *)     DMG="dist/MaxTerm-$ARCH.dmg" ;;
esac
STAGE="$(mktemp -d)/MaxTerm"
mkdir -p "$STAGE"
cp -R dist/MaxTerm.app "$STAGE/"
ln -s /Applications "$STAGE/Applications"
rm -f "$DMG"
hdiutil create -volname MaxTerm -srcfolder "$STAGE" -fs HFS+ -format UDZO -ov "$DMG" >/dev/null
rm -rf "$(dirname "$STAGE")"
codesign --force --sign - "$DMG"
echo "built $DMG"
