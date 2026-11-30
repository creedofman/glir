#!/bin/bash
# Launch Glir against a throwaway test library, import a folder, play, and snapshot the window.
# Usage: scripts/dev-run.sh <import-folder> [snapshot-delay-seconds]
cd "$(dirname "$0")/.."
# stop only a previous *test* instance (never the copy you're using)
[ -f /tmp/glir-test.pid ] && kill "$(cat /tmp/glir-test.pid)" 2>/dev/null; sleep 0.5
rm -rf /tmp/glir-testlib /tmp/glir-snap.png
export GLIR_LIBRARY_ROOT=/tmp/glir-testlib
export GLIR_IMPORT="$1"
export GLIR_PLAY=1
export GLIR_SNAPSHOT=/tmp/glir-snap.png
export GLIR_SNAPSHOT_DELAY="${2:-12}"
nohup build/Glir.app/Contents/MacOS/Glir > /tmp/glir-run.log 2>&1 &
echo $! > /tmp/glir-test.pid
echo "pid $!"
