#!/bin/bash
# Generates a demo music folder (silent MP3s, invented artists) for screenshots and testing.
# Usage: scripts/make-demo-library.sh <out-dir>
# GLIR_DEMO_TONES=1 synthesises audible tones (for visualizer / equalizer screenshots) instead of silence.
# Everything here is generated: invented artists, synthetic audio, and test-pattern cover art (no real recordings or artwork).
set -e
OUT="${1:?out dir}"; mkdir -p "$OUT"
FF="ffmpeg -nostdin -hide_banner -loglevel error -y"
TMP=$(mktemp -d)
n=0
if [ "${GLIR_DEMO_TONES:-}" = 1 ]; then TONES=1; else TONES=0; fi
album() { # artist album year genre pattern title...
  local artist="$1" album="$2" year="$3" genre="$4" pat="$5"; shift 5
  local dir="$OUT/$artist/$album"; mkdir -p "$dir"
  $FF -f lavfi -i "$pat=size=500x500" -frames:v 1 -q:v 3 "$TMP/art.jpg"
  local total=$# i=0
  for title in "$@"; do i=$((i+1)); n=$((n+1))
    local dur=$(( 150 + (n * 37) % 170 ))
    local src="anullsrc=r=44100:cl=mono"
    if [ "$TONES" = 1 ]; then local f=$((196 + (n * 29) % 200)); src="aevalsrc=0.25*sin(2*PI*$f*t)*(0.6+0.4*sin(2*PI*1.5*t))+0.15*sin(2*PI*$((f*3/2))*t)+0.1*sin(2*PI*$((f*2))*t):s=44100:d=$dur"; fi
    $FF -f lavfi -i "$src" -i "$TMP/art.jpg" -map 0:a -map 1:v -t $dur -c:v copy \
      -disposition:v attached_pic -c:a libmp3lame -q:a 9 -id3v2_version 3 \
      -metadata title="$title" -metadata artist="$artist" -metadata album_artist="$artist" \
      -metadata album="$album" -metadata date="$year" -metadata genre="$genre" -metadata track="$i/$total" \
      "$dir/$(printf %02d $i) $title.mp3"
  done
}
album "The Paper Lanterns" "Harbor Lights" 2004 "Indie Rock" testsrc2 \
  "Lighthouse Keeper" "Saltwater Letters" "Harbor Lights" "Northern Ferry" "Fog Signal" "Anchors Away (For Now)" "Low Tide"
album "Marisol Vega" "Copper Sky" 2007 "Folk" smptebars \
  "Copper Sky" "Dust on the Dashboard" "Mesa Lullaby" "Two-Lane Prayer" "Juniper Smoke" "Coyote Moon"
album "Northbound Static" "Signal Fires" 2002 "Alternative" mandelbrot \
  "Signal Fires" "Radio Silence" "Overpass" "Static Hearts" "Frequency" "Last Transmission" "Cold Front" "Antenna"
album "Juniper & Ash" "Slow Thaw" 2005 "Acoustic" rgbtestsrc \
  "Slow Thaw" "Porch Swing" "Kettle On" "February Light" "Woodsmoke"
album "The Velvet Arcade" "Neon Summer" 2006 "Pop" testsrc \
  "Neon Summer" "Roller Rink" "Glow Stick Hearts" "Midnight Arcade" "Pinball Wizardry" "Strobe" "Summer's End"
album "Ezra Cole Trio" "Late Set" 1999 "Jazz" yuvtestsrc \
  "Blue Room" "Late Set" "Brushes" "After Hours" "Last Call Waltz"
rm -rf "$TMP"
echo "$n demo tracks in $OUT"
