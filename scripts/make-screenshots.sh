#!/bin/bash
# Regenerates the README screenshots in docs/images/ from demo data only:
# invented artists, synthesised audio, test-pattern cover art (scripts/make-demo-*.sh), canned lookup answers
# (scripts/make-book-lookup-stub.sh, GLIR_LOOKUP_STUB) and a throwaway library per run (GLIR_LIBRARY_ROOT).
# Snapshots are taken inside the app (one window each, no screen capture), so nothing else on your desktop appears.
# Test mode ignores real players, so your own devices and drives are never read or shown.
# Needs: a built app (default build/Glir.app; override with GLIR_SHOTS_APP=/path/to/Glir.app) and ffmpeg.
# No network access is needed.
set -e
cd "$(dirname "$0")/.."
export PATH=/usr/local/bin:/opt/homebrew/bin:$PATH
APPBUNDLE="${GLIR_SHOTS_APP:-build/Glir.app}"
APP="$APPBUNDLE/Contents/MacOS/Glir"
export PATH="$APPBUNDLE/Contents/Resources:$PATH"
OUT=docs/images
T=/tmp/glir-shots
VOL=GLIRDEMO
rm -rf "$T"; mkdir -p "$T/shots" "$OUT"
bash scripts/make-demo-library.sh "$T/src" >/dev/null
GLIR_DEMO_TONES=1 bash scripts/make-demo-library.sh "$T/tones" >/dev/null
bash scripts/make-demo-audiobooks.sh "$T/books" >/dev/null
mkdir -p "$T/onebook"; cp "$T/books/The Lantern Road.m4b" "$T/onebook/"
bash scripts/make-book-lookup-stub.sh "$T/stub" >/dev/null
hdiutil create -size 300m -fs 'MS-DOS FAT32' -volname "$VOL" "$T/dev.dmg" >/dev/null
hdiutil attach "$T/dev.dmg" >/dev/null

run() {  # run <max seconds> VAR=value...
  local secs=$1; shift
  env GLIR_LIBRARY_ROOT="$T/lib-$RANDOM" GLIR_DEMO_DIR="$T/shots" "$@" "$APP" > "$T/run.log" 2>&1 &
  local pid=$!
  for _ in $(seq "$secs"); do sleep 1; grep -q "demo done" "$T/run.log" && break; done
  sleep 1; kill "$pid" 2>/dev/null || true; wait "$pid" 2>/dev/null || true
  grep -v "snapshot written" "$T/run.log" || true
}
run 60 GLIR_IMPORT="$T/src" GLIR_DEMO_INFO=1
run 90 GLIR_IMPORT="$T/src" GLIR_DEMO_ALBUMS="$T/books" GLIR_DEMO_DEVICE="/Volumes/$VOL"
run 60 GLIR_IMPORT="$T/onebook" GLIR_DEMO_BOOKLOOKUP=1 GLIR_LOOKUP_STUB="$T/stub"
run 90 GLIR_IMPORT="$T/tones" GLIR_DEMO_MINI=1
hdiutil detach "/Volumes/$VOL" >/dev/null || true

S="$T/shots"
cp "$S/2-library-playing.png"  "$OUT/library-list.png"
cp "$S/20-album-list.png"      "$OUT/album-list.png"
cp "$S/21-grid.png"            "$OUT/album-grid.png"
cp "$S/22-audiobooks.png"      "$OUT/audiobooks.png"
cp "$S/24-device-synced.png"   "$OUT/device-y2.png"
cp "$S/22-info-audiobook.png"  "$OUT/get-info.png"
cp "$S/20-book-lookup.png"     "$OUT/lookup-audiobook.png"
cp "$S/settings.png"           "$OUT/settings.png"
cp "$S/mini-artwork.png"       "$OUT/mini-player.png"
cp "$S/equalizer.png"          "$OUT/equalizer.png"
cp "$S/visualizer-both.png"    "$OUT/visualizer.png"

# shrink big PNGs (<= ~400 KB) by palette quantisation when ffmpeg is available
if command -v ffmpeg >/dev/null; then
  for f in "$OUT"/*.png; do
    [ "$(stat -f%z "$f" 2>/dev/null || stat -c%s "$f")" -gt 400000 ] || continue
    ffmpeg -nostdin -hide_banner -loglevel error -y -i "$f" -vf "split[a][b];[a]palettegen=max_colors=192[p];[b][p]paletteuse=dither=none" "$T/q.png" && mv "$T/q.png" "$f"
  done
fi
ls -la "$OUT"
