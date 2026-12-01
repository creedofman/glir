#!/bin/bash
# Generates a small demo library (1-second silent MP3s) with enough genre/era variety for Genius tests and tours.
# Usage: scripts/make-genius-demo.sh <out-dir>
set -e
OUT="${1:?out dir}"; mkdir -p "$OUT"
FF="ffmpeg -nostdin -hide_banner -loglevel error -y"
n=0
album() { # artist album year genre count
  local artist="$1" album="$2" year="$3" genre="$4" count="$5"
  local dir="$OUT/$artist/$album"; mkdir -p "$dir"
  for i in $(seq 1 "$count"); do
    n=$((n+1))
    local title="$album Song $i"
    $FF -f lavfi -i "anullsrc=r=44100:cl=mono" -t 1 -c:a libmp3lame -q:a 9 -id3v2_version 3 \
      -metadata title="$title" -metadata artist="$artist" -metadata album_artist="$artist" \
      -metadata album="$album" -metadata date="$year" -metadata genre="$genre" -metadata track="$i/$count" \
      "$dir/$(printf %02d "$i") $title.mp3"
  done
}
album "Northbound Static" "Signal Fires" 1994 "Rock" 6
album "Northbound Static" "Cold Front" 1996 "Rock" 5
album "The Paper Lanterns" "Harbor Lights" 1995 "Alternative Rock" 6
album "Gravel Choir" "Rust Belt" 1997 "Rock" 5
album "Wick & Ember" "Burn Rate" 1993 "Hard Rock" 4
album "Velvet Mile" "Long Road" 1974 "Rock" 5
album "Velvet Mile" "Dust Roads" 1977 "Rock" 5
album "Ezra Cole Trio" "Late Set" 1958 "Jazz" 5
album "Ezra Cole Trio" "Blue Room" 1959 "Jazz" 5
album "Lila Monroe" "Smoke & Satin" 1956 "Jazz" 4
album "The Velvet Arcade" "Neon Summer" 2006 "Pop" 6
album "Kiki Bright" "Glow Up" 2007 "Pop" 6
album "Marisol Vega" "Copper Sky" 2007 "Folk" 5
echo "$n demo tracks in $OUT"
