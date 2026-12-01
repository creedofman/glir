#!/bin/bash
# Downloads pinned static ffmpeg + ffprobe builds (x86_64 and arm64) into vendor/ as universal binaries.
# Sources (third-party builds, GPL; see THIRD_PARTY_NOTICES.md):
#   x86_64: https://evermeet.cx/ffmpeg   arm64: https://www.osxexperts.net
# Every download is verified against vendor/ffmpeg.sha256 (checked in). Unpinned or mismatching files fail the script.
# To bump a version: change the URLs below, run with GLIR_FFMPEG_PRINT_HASHES=1 to print the new hashes,
# review them, and update vendor/ffmpeg.sha256.
set -euo pipefail
cd "$(dirname "$0")/.."
X86_FFMPEG_URL="https://evermeet.cx/ffmpeg/ffmpeg-9.1.zip"
X86_FFPROBE_URL="https://evermeet.cx/ffmpeg/ffprobe-9.1.zip"
ARM_FFMPEG_URL="https://www.osxexperts.net/ffmpeg91arm.zip"
ARM_FFPROBE_URL="https://www.osxexperts.net/ffprobe91arm.zip"
PINS=vendor/ffmpeg.sha256
TMP=$(mktemp -d); trap 'rm -rf "$TMP"' EXIT
mkdir -p vendor "$TMP/dl"

fetch() { # url outname
  curl -fsSL --retry 6 --retry-delay 20 --retry-all-errors -A "glir-build-script" "$1" -o "$TMP/dl/$2"
  local got want
  got=$(shasum -a 256 "$TMP/dl/$2" | cut -d' ' -f1)
  if [ "${GLIR_FFMPEG_PRINT_HASHES:-}" = 1 ]; then echo "$got  $2"; return 0; fi
  want=$(awk -v n="$2" '$2==n {print $1}' "$PINS" 2>/dev/null || true)
  [ -n "$want" ] || { echo "No pinned SHA-256 for $2 in $PINS (got $got)"; exit 1; }
  [ "$got" = "$want" ] || { echo "SHA-256 mismatch for $2: got $got, expected $want"; exit 1; }
}
unpack() { # zip dir
  mkdir -p "$TMP/$2"; unzip -q -o "$TMP/dl/$1" -d "$TMP/$2"
}

fetch "$X86_FFMPEG_URL"  ffmpeg-x86_64.zip
fetch "$X86_FFPROBE_URL" ffprobe-x86_64.zip
fetch "$ARM_FFMPEG_URL"  ffmpeg-arm64.zip
fetch "$ARM_FFPROBE_URL" ffprobe-arm64.zip
[ "${GLIR_FFMPEG_PRINT_HASHES:-}" = 1 ] && exit 0

for t in ffmpeg ffprobe; do
  unpack "$t-x86_64.zip" "x86_$t"; unpack "$t-arm64.zip" "arm_$t"
  X=$(find "$TMP/x86_$t" -type f -name "$t" | head -1); A=$(find "$TMP/arm_$t" -type f -name "$t" | head -1)
  [ -n "$X" ] && [ -n "$A" ] || { echo "$t not found in archive"; exit 1; }
  lipo -create "$X" "$A" -output "vendor/$t"
  chmod +x "vendor/$t"
  codesign --force --sign - "vendor/$t" >/dev/null 2>&1 || true
  echo "vendor/$t: $(lipo -archs "vendor/$t")"
done
