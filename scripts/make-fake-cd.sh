#!/bin/bash
# Simulates a mounted audio CD for testing: a folder with macOS's .TOC.plist and "N Audio Track.aiff" files.
# The TOC is OK Computer's (US CD), so MusicBrainz identifies it by Disc ID. Tracks are 4 s of silence.
# Usage: scripts/make-fake-cd.sh <out-dir>
set -e
OUT="${1:?out dir}"; mkdir -p "$OUT"
/usr/bin/python3 - "$OUT" <<'PY'
import plistlib, sys
offsets = [150, 21636, 50551, 70783, 90795, 113395, 133171, 142126, 159578, 181123, 198419, 218045]
leadout = 242387
tracks = [{"Point": i + 1, "Start Block": o - 150, "Data": False, "Session Number": 1} for i, o in enumerate(offsets)]
session = {"First Track": 1, "Last Track": 12, "Leadout Block": leadout - 150, "Session Number": 1, "Track Array": tracks}
with open(sys.argv[1] + "/.TOC.plist", "wb") as f:
    plistlib.dump({"Sessions": [session]}, f)
PY
for i in $(seq 1 12); do
  ffmpeg -nostdin -loglevel error -y -f lavfi -i "anullsrc=r=44100:cl=stereo" -t 4 -c:a pcm_s16be "$OUT/$i Audio Track.aiff"
done
echo "fake CD in $OUT"
