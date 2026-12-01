#!/bin/bash
# Builds dist/glir-third-party-sources-<version>.tar.gz: the corresponding-source bundle for the GPL/LGPL programs
# shipped inside Glir.app (see THIRD_PARTY_NOTICES.md, "Written offer of source code").
# Downloads the pinned upstream source archives, verifies them against vendor/sources.sha256, records the configure
# line of each shipped ffmpeg/ffprobe slice, and writes SOURCES.txt. Needs network. macOS or Linux.
# Usage: scripts/fetch-third-party-sources.sh [version]     (default: $GLIR_VERSION or "dev")
set -euo pipefail
cd "$(dirname "$0")/.."
VERSION="${1:-${GLIR_VERSION:-dev}}"
OUT="dist/glir-third-party-sources-$VERSION.tar.gz"
PINS=vendor/sources.sha256
TMP=$(mktemp -d); trap 'rm -rf "$TMP"' EXIT
B="$TMP/glir-third-party-sources-$VERSION"; mkdir -p "$B/sources" "$B/build-config" dist

get() { # name url
  curl -fsSL --retry 5 --retry-delay 10 --retry-all-errors -A "glir-release-script" "$2" -o "$B/sources/$1"
  local got want; got=$(shasum -a 256 "$B/sources/$1" | cut -d' ' -f1)
  want=$(awk -v n="$1" '$2==n {print $1}' "$PINS")
  [ -n "$want" ] || { echo "no pinned SHA-256 for $1"; exit 1; }
  [ "$got" = "$want" ] || { echo "SHA-256 mismatch for $1: got $got, expected $want"; exit 1; }
  echo "ok $1"
}
get ffmpeg-9.1.tar.xz            https://ffmpeg.org/releases/ffmpeg-9.1.tar.xz
get lame-3.100.tar.gz            https://downloads.sourceforge.net/project/lame/lame/3.100/lame-3.100.tar.gz
get chromaprint-1.6.2.tar.gz     https://github.com/acoustid/chromaprint/releases/download/v1.6.2/chromaprint-1.6.2.tar.gz
get ffmpeg-build-v8.0-1.tar.gz   https://github.com/acoustid/ffmpeg-build/archive/refs/tags/v8.0-1.tar.gz
get ffmpeg-8.0.tar.xz            https://ffmpeg.org/releases/ffmpeg-8.0.tar.xz

# Configure lines of the binaries actually shipped (from vendor/ or the built app), one file per architecture slice.
BIN_DIR=""
for d in "${GLIR_APP_OUT:-build/Glir.app}/Contents/Resources" vendor; do [ -f "$d/ffmpeg" ] && { BIN_DIR="$d"; break; }; done
if [ -n "$BIN_DIR" ] && command -v lipo >/dev/null; then
  for t in ffmpeg ffprobe fpcalc; do
    [ -f "$BIN_DIR/$t" ] || continue
    for arch in x86_64 arm64; do
      lipo -thin "$arch" "$BIN_DIR/$t" -output "$TMP/$t-$arch" 2>/dev/null || continue
      { echo "# $t ($arch slice) shipped in Glir $VERSION"; echo "# sha256 of the slice: $(shasum -a 256 "$TMP/$t-$arch" | cut -d' ' -f1)"
        if [ "$t" = fpcalc ]; then strings -a "$TMP/$t-$arch" | grep -m1 -E 'Lavc|FFmpeg' || true
        else strings -a "$TMP/$t-$arch" | grep -m1 -E -e '--enable-gpl|--prefix=' || echo "(no configuration string found)"; fi
      } > "$B/build-config/$t-$arch.txt"
    done
  done
else
  echo "note: no built ffmpeg found; build-config/ will be empty" >&2
fi

cat > "$B/SOURCES.txt" <<TXT
Glir $VERSION - corresponding source for bundled GPL/LGPL programs
=================================================================
sources/ffmpeg-9.1.tar.xz           FFmpeg 9.1, from https://ffmpeg.org/releases/ (GPL v3 builds as shipped)
sources/lame-3.100.tar.gz           LAME 3.100 (libmp3lame, LGPL), from https://lame.sourceforge.io
sources/chromaprint-1.6.2.tar.gz    Chromaprint 1.6.2 (fpcalc; MIT code, LGPL 2.1 as a whole), https://github.com/acoustid/chromaprint
sources/ffmpeg-build-v8.0-1.tar.gz  acoustid/ffmpeg-build v8.0-1: recipe for the static FFmpeg that fpcalc's release build uses
sources/ffmpeg-8.0.tar.xz           FFmpeg 8.0 source used by that recipe
build-config/                       configure line of each shipped ffmpeg/ffprobe slice (fpcalc: its version string)

NOT included: the ffmpeg/ffprobe binaries are third-party static builds (x86_64: https://evermeet.cx/ffmpeg/ ;
arm64: https://www.osxexperts.net/). The exact versions and build scripts of the other libraries linked into them
(x264, x265, libvidstab, rubberband, ...) are published by those providers only on their web pages, not as a
verifiable source bundle, so this archive is NOT a complete build recipe for those binaries. See
THIRD_PARTY_NOTICES.md for the written offer; ask at https://github.com/creedofman/glir/issues.
Checksums: vendor/sources.sha256 in the Glir repository. Licence texts: licenses/ in the repository and in the app.
TXT
cp -R licenses "$B/licenses"
tar czf "$OUT" -C "$TMP" "glir-third-party-sources-$VERSION"
( cd dist && shasum -a 256 "$(basename "$OUT")" > "$(basename "$OUT").sha256" )
echo "wrote $OUT"
