#!/bin/zsh
# Releases from this Mac: tests, the three DMGs, tag v<version>, GitHub Release, cask update.
# Much faster than the Release workflow, which waits for macOS runners and compiles from scratch.
# Usage: scripts/release.sh <version>   (or VERSION=1.2.3 make release)
set -euo pipefail
cd "$(dirname "$0")/.."

VERSION="${1:-${VERSION:-}}"
[[ "$VERSION" =~ '^[0-9]+\.[0-9]+\.[0-9]+$' ]] || { echo "usage: $0 <version>, e.g. 1.2.3" >&2; exit 1; }
TAG="v$VERSION"
export VERSION

# Release exactly what is on origin/main: no local edits, no unpushed or missing commits, no reused tag.
[[ "$(git branch --show-current)" == main ]] || { echo "not on main" >&2; exit 1; }
[[ -z "$(git status --porcelain)" ]] || { echo "working tree is not clean" >&2; exit 1; }
git fetch --quiet --tags origin main
[[ "$(git rev-parse HEAD)" == "$(git rev-parse origin/main)" ]] || { echo "main differs from origin/main" >&2; exit 1; }
! git rev-parse -q --verify "refs/tags/$TAG" >/dev/null || { echo "tag $TAG already exists" >&2; exit 1; }
REPO="$(gh repo view --json nameWithOwner -q .nameWithOwner)"

swift test

# universal goes last: it reuses the two per-architecture builds made just before it.
for arch in arm64 x86_64 universal; do
  ARCH=$arch scripts/dmg.sh
  [[ "$(/usr/libexec/PlistBuddy -c 'Print :CFBundleShortVersionString' dist/MaxTerm.app/Contents/Info.plist)" == "$VERSION" ]]
  codesign --verify --deep --strict dist/MaxTerm.app
  hdiutil verify -quiet "dist/MaxTerm-$arch.dmg"
done
(cd dist && shasum -a 256 MaxTerm-arm64.dmg MaxTerm-x86_64.dmg MaxTerm-universal.dmg > SHA256SUMS.txt)
SHA="$(shasum -a 256 dist/MaxTerm-universal.dmg | cut -d' ' -f1)"

git tag "$TAG"
git push --quiet origin "$TAG"
gh release create "$TAG" dist/MaxTerm-arm64.dmg dist/MaxTerm-x86_64.dmg dist/MaxTerm-universal.dmg dist/SHA256SUMS.txt \
  --repo "$REPO" --verify-tag --title "MaxTerm $TAG" --notes "MaxTerm $TAG

- MaxTerm-universal.dmg: Apple Silicon and Intel
- MaxTerm-arm64.dmg: Apple Silicon
- MaxTerm-x86_64.dmg: Intel

The app is signed ad-hoc and not notarized: on first launch, right-click MaxTerm.app → Open."

scripts/update-cask.sh "$VERSION" "$SHA" "$REPO"
git commit --quiet -m "Cask: MaxTerm $VERSION" Casks/maxterm.rb
git push --quiet origin main
echo "released $TAG: https://github.com/$REPO/releases/tag/$TAG"
