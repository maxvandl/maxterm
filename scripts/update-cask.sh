#!/bin/sh
# Sets version, sha256 and the GitHub repository in Casks/maxterm.rb.
# Usage: scripts/update-cask.sh <version> <sha256> <owner/repo>
set -eu
cd "$(dirname "$0")/.."
[ $# -eq 3 ] || { echo "usage: $0 <version> <sha256> <owner/repo>" >&2; exit 1; }
version="$1"; sha="$2"; repo="$3"
tmp="$(mktemp)"
sed -E \
  -e "s|^  version \".*\"|  version \"$version\"|" \
  -e "s|^  sha256 .*|  sha256 \"$sha\"|" \
  -e "s|github\.com/[^/\"]+/[^/\"]+/releases|github.com/$repo/releases|" \
  -e "s|^  homepage \"https://github\.com/[^\"]+\"|  homepage \"https://github.com/$repo\"|" \
  Casks/maxterm.rb > "$tmp"
mv "$tmp" Casks/maxterm.rb
