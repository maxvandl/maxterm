#!/bin/zsh
# Builds dist/MaxTerm.app (via bundle.sh) and packs it into a DMG with an Applications link:
# dist/MaxTerm.dmg for this Mac's architecture, dist/MaxTerm-<arch>.dmg when ARCH is set.
# Usage: [ARCH=arm64|x86_64|intel|universal] [SIGN_IDENTITY=… NOTARY_PROFILE=…] scripts/dmg.sh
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
SIGN="${SIGN_IDENTITY:--}"
TIMESTAMP=(); [[ "$SIGN" == - ]] || TIMESTAMP=(--timestamp)
codesign --force "${TIMESTAMP[@]}" --sign "$SIGN" "$DMG"
# NOTARY_PROFILE is a keychain profile made with `xcrun notarytool store-credentials`. Apple scans the DMG and
# the ticket is stapled to it, so Gatekeeper opens the app without a prompt, offline too.
if [[ -n "${NOTARY_PROFILE:-}" ]]; then
  xcrun notarytool submit "$DMG" --keychain-profile "$NOTARY_PROFILE" --wait
  xcrun stapler staple "$DMG"      # fails, and stops the script, when Apple rejected the submission
fi
echo "built $DMG"
