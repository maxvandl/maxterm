#!/bin/zsh
# Builds dist/MaxTerm.app (via bundle.sh) and packs it into dist/MaxTerm.dmg with an Applications link.
# Usage: scripts/dmg.sh
set -euo pipefail
cd "$(dirname "$0")/.."

scripts/bundle.sh
STAGE="$(mktemp -d)/MaxTerm"
mkdir -p "$STAGE"
cp -R dist/MaxTerm.app "$STAGE/"
ln -s /Applications "$STAGE/Applications"
rm -f dist/MaxTerm.dmg
hdiutil create -volname MaxTerm -srcfolder "$STAGE" -fs HFS+ -format UDZO -ov dist/MaxTerm.dmg >/dev/null
rm -rf "$(dirname "$STAGE")"
codesign --force --sign - dist/MaxTerm.dmg
echo "built dist/MaxTerm.dmg"
