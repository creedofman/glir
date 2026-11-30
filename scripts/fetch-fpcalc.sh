#!/bin/bash
# Downloads Chromaprint's official fpcalc release binary into vendor/ (enables Identify by Sound).
# The binary is LGPL-2.1 and is not committed to this repository; see THIRD_PARTY_NOTICES.md.
set -euo pipefail
cd "$(dirname "$0")/.."
VERSION=1.6.2
case "$(uname -m)" in
  x86_64) FLAVOR=x86_64; SHA=5f7b21964163e9e1719ca76d89e71873e2bdba87e9c01d1bcb06da67132da2bb ;;
  arm64)  FLAVOR=arm64;  SHA="" ;;   # not pinned yet: verify the printed hash against the release page
  *) echo "unsupported architecture $(uname -m)"; exit 1 ;;
esac
NAME="chromaprint-fpcalc-$VERSION-macos-$FLAVOR"
URL="https://github.com/acoustid/chromaprint/releases/download/v$VERSION/$NAME.tar.gz"
TMP=$(mktemp -d); trap 'rm -rf "$TMP"' EXIT
echo "Downloading $URL"
curl -fsSL "$URL" -o "$TMP/fpcalc.tgz"
GOT=$(shasum -a 256 "$TMP/fpcalc.tgz" | cut -d' ' -f1)
if [ -n "$SHA" ] && [ "$GOT" != "$SHA" ]; then echo "SHA-256 mismatch: $GOT"; exit 1; fi
[ -z "$SHA" ] && echo "SHA-256 (unpinned): $GOT"
tar -xzf "$TMP/fpcalc.tgz" -C "$TMP"
mkdir -p vendor
cp "$TMP/$NAME/fpcalc" vendor/fpcalc
chmod +x vendor/fpcalc
vendor/fpcalc -version
