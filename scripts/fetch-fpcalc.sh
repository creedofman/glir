#!/bin/bash
# Downloads Chromaprint's official fpcalc release binaries (x86_64 + arm64) into vendor/fpcalc as a universal binary
# (enables Identify by Sound). LGPL-2.1; not committed to this repository; see THIRD_PARTY_NOTICES.md.
set -euo pipefail
cd "$(dirname "$0")/.."
VERSION=1.6.2
SHA_x86_64=5f7b21964163e9e1719ca76d89e71873e2bdba87e9c01d1bcb06da67132da2bb
SHA_arm64=f3bc56cb42d89a01237bb3f3629329e4ec75f7c1b0217acf6e9bf952ac47979b
TMP=$(mktemp -d); trap 'rm -rf "$TMP"' EXIT
for FLAVOR in x86_64 arm64; do
  NAME="chromaprint-fpcalc-$VERSION-macos-$FLAVOR"
  URL="https://github.com/acoustid/chromaprint/releases/download/v$VERSION/$NAME.tar.gz"
  var="SHA_$FLAVOR"; WANT="${!var}"
  echo "Downloading $URL"
  curl -fsSL --retry 3 "$URL" -o "$TMP/$FLAVOR.tgz"
  GOT=$(shasum -a 256 "$TMP/$FLAVOR.tgz" | cut -d' ' -f1)
  [ "$GOT" = "$WANT" ] || { echo "SHA-256 mismatch for $FLAVOR: $GOT"; exit 1; }
  tar -xzf "$TMP/$FLAVOR.tgz" -C "$TMP"
  cp "$TMP/$NAME/fpcalc" "$TMP/fpcalc-$FLAVOR"
done
mkdir -p vendor
lipo -create "$TMP/fpcalc-x86_64" "$TMP/fpcalc-arm64" -output vendor/fpcalc
chmod +x vendor/fpcalc
codesign --force --sign - vendor/fpcalc >/dev/null 2>&1 || true
echo "vendor/fpcalc: $(lipo -archs vendor/fpcalc)"
vendor/fpcalc -version
