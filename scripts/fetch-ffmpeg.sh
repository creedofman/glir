#!/bin/bash
# Downloads pinned static ffmpeg + ffprobe builds (x86_64 and arm64) into vendor/ as universal binaries.
# Sources (third-party builds, GPL; see THIRD_PARTY_NOTICES.md):
#   x86_64: https://evermeet.cx/ffmpeg   arm64: https://www.osxexperts.net
# Every download is verified against vendor/ffmpeg.sha256 (checked in). Unpinned or mismatching files fail the script.
# To bump a version: change the URLs below, run with GLIR_FFMPEG_PRINT_HASHES=1 to print the new hashes,
# review them, and update vendor/ffmpeg.sha256.
#
# Fallback: if an upstream download fails (site down, DNS, timeout), the same ffmpeg/ffprobe 9.1 universal
# binaries are taken from the pinned Glir release DMG below, which shipped exactly these builds. The DMG is
# pinned in vendor/ffmpeg.sha256 too. A hash MISMATCH never falls back: it fails the script.
# When you bump ffmpeg, point FALLBACK_DMG_URL at the first release that ships the new version (or remove it).
set -euo pipefail
cd "$(dirname "$0")/.."
X86_FFMPEG_URL="https://evermeet.cx/ffmpeg/ffmpeg-9.1.zip"
X86_FFPROBE_URL="https://evermeet.cx/ffmpeg/ffprobe-9.1.zip"
ARM_FFMPEG_URL="https://www.osxexperts.net/ffmpeg91arm.zip"
ARM_FFPROBE_URL="https://www.osxexperts.net/ffprobe91arm.zip"
FALLBACK_DMG_URL="https://github.com/creedofman/glir/releases/download/v0.1.5/Glir-0.1.5.dmg"
FALLBACK_DMG_NAME="Glir-0.1.5.dmg"
PINS=vendor/ffmpeg.sha256
DOWNLOAD_FAILED=75   # distinguishes "could not download" (fall back) from "wrong file" (fail)
TMP=$(mktemp -d); MNT=""
cleanup() { [ -n "$MNT" ] && hdiutil detach -quiet "$MNT" 2>/dev/null; rm -rf "$TMP"; }
trap cleanup EXIT
mkdir -p vendor "$TMP/dl"

fetch() { # url outname [retries]
  curl -fsSL --retry "${3:-6}" --retry-delay 20 --retry-all-errors -A "glir-build-script" "$1" -o "$TMP/dl/$2" \
    || { echo "Download failed: $1" >&2; return $DOWNLOAD_FAILED; }
  local got want
  got=$(shasum -a 256 "$TMP/dl/$2" | cut -d' ' -f1)
  if [ "${GLIR_FFMPEG_PRINT_HASHES:-}" = 1 ]; then echo "$got  $2"; return 0; fi
  want=$(awk -v n="$2" '$2==n {print $1}' "$PINS" 2>/dev/null || true)
  [ -n "$want" ] || { echo "No pinned SHA-256 for $2 in $PINS (got $got)" >&2; exit 1; }
  [ "$got" = "$want" ] || { echo "SHA-256 mismatch for $2: got $got, expected $want" >&2; exit 1; }
}
unpack() { # zip dir
  mkdir -p "$TMP/$2"; unzip -q -o "$TMP/dl/$1" -d "$TMP/$2"
}
finish() { # binary: make it executable, ad-hoc sign it (build-app.sh signs it properly), report its slices
  chmod +x "vendor/$1"
  codesign --force --sign - "vendor/$1" >/dev/null 2>&1 || true
  echo "vendor/$1: $(lipo -archs "vendor/$1")"
}

# Upstream: download the four zips, then glue each tool's two slices into a universal binary.
upstream() {
  local rc=0
  fetch "$X86_FFMPEG_URL"  ffmpeg-x86_64.zip  || return $?
  fetch "$X86_FFPROBE_URL" ffprobe-x86_64.zip || return $?
  fetch "$ARM_FFMPEG_URL"  ffmpeg-arm64.zip   || return $?
  fetch "$ARM_FFPROBE_URL" ffprobe-arm64.zip  || return $?
  [ "${GLIR_FFMPEG_PRINT_HASHES:-}" = 1 ] && exit 0
  for t in ffmpeg ffprobe; do
    unpack "$t-x86_64.zip" "x86_$t" && unpack "$t-arm64.zip" "arm_$t" || { echo "could not unpack $t" >&2; exit 1; }
    X=$(find "$TMP/x86_$t" -type f -name "$t" | head -1); A=$(find "$TMP/arm_$t" -type f -name "$t" | head -1)
    [ -n "$X" ] && [ -n "$A" ] || { echo "$t not found in archive" >&2; exit 1; }
    lipo -create "$X" "$A" -output "vendor/$t" || exit 1
    finish "$t"
  done
  return $rc
}

# Fallback: copy the universal binaries out of the pinned release DMG.
from_release_dmg() {
  echo "Falling back to the ffmpeg/ffprobe shipped in $FALLBACK_DMG_NAME" >&2
  fetch "$FALLBACK_DMG_URL" "$FALLBACK_DMG_NAME" 3 || { echo "Fallback download failed too" >&2; exit 1; }
  MNT=$(mktemp -d)
  hdiutil attach -nobrowse -readonly -noautoopen -mountpoint "$MNT" "$TMP/dl/$FALLBACK_DMG_NAME" >/dev/null || { echo "could not open $FALLBACK_DMG_NAME" >&2; exit 1; }
  for t in ffmpeg ffprobe; do
    local src="$MNT/Glir.app/Contents/Resources/$t"
    [ -f "$src" ] || { echo "$t not found in $FALLBACK_DMG_NAME" >&2; exit 1; }
    cp "$src" "vendor/$t" || exit 1
    codesign --remove-signature "vendor/$t" 2>/dev/null || true
    for arch in x86_64 arm64; do
      lipo -archs "vendor/$t" | tr ' ' '\n' | grep -qx "$arch" || { echo "vendor/$t has no $arch slice" >&2; exit 1; }
    done
    finish "$t"
  done
}

rc=0
upstream || rc=$?
if [ "$rc" = "$DOWNLOAD_FAILED" ] && [ "${GLIR_FFMPEG_PRINT_HASHES:-}" != 1 ]; then
  from_release_dmg
elif [ "$rc" != 0 ]; then
  exit "$rc"
fi
