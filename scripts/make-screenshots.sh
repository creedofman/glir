#!/bin/bash
# Regenerates docs/screenshots using throwaway libraries, a simulated CD, and a FAT32 disk image.
# Test mode (GLIR_LIBRARY_ROOT) ignores real players, so your devices are never touched or shown.
# Needs: build/Glir.app, ffmpeg, network access (MusicBrainz) for the lookup shot.
set -e
cd "$(dirname "$0")/.."
export PATH=/usr/local/bin:/opt/homebrew/bin:$PATH
APP=build/Glir.app/Contents/MacOS/Glir
OUT=docs/screenshots
T=/tmp/glir-shots
rm -rf "$T"; mkdir -p "$T/shots" "$OUT"
bash scripts/make-demo-library.sh "$T/src" >/dev/null
bash scripts/make-lookup-testset.sh "$T/lookup" >/dev/null
bash scripts/make-fake-cd.sh "$T/cd" >/dev/null
hdiutil create -size 300m -fs 'MS-DOS FAT32' -volname GLIRTEST "$T/dev.dmg" >/dev/null
hdiutil attach "$T/dev.dmg" >/dev/null

run() {  # run <max seconds> VAR=value...
  local secs=$1; shift
  env GLIR_LIBRARY_ROOT="$T/lib-$RANDOM" GLIR_DEMO_DIR="$T/shots" "$@" "$APP" > "$T/run.log" 2>&1 &
  local pid=$!
  for _ in $(seq "$secs"); do sleep 1; grep -q "demo done" "$T/run.log" && break; done
  kill "$pid" 2>/dev/null || true; wait "$pid" 2>/dev/null || true
  grep -v "snapshot written" "$T/run.log" || true
}
run 60 GLIR_IMPORT="$T/src" GLIR_DEMO_INFO=1
run 70 GLIR_IMPORT="$T/src" GLIR_DEMO_DEVICE=/Volumes/GLIRTEST
run 45 GLIR_IMPORT="$T/lookup" GLIR_DEMO_LOOKUP=1
run 45 GLIR_DEMO_CD="$T/cd"
hdiutil detach /Volumes/GLIRTEST >/dev/null || true

cp "$T/shots/2-library-playing.png" "$OUT/library.png"
cp "$T/shots/9-info-single.png"     "$OUT/info.png"
cp "$T/shots/8-device-synced.png"   "$OUT/device.png"
cp "$T/shots/12-lookup.png"         "$OUT/lookup.png"
cp "$T/shots/16-cd-done.png"        "$OUT/cd.png"
ls -la "$OUT"
