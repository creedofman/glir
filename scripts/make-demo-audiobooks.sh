#!/bin/bash
# Generates demo audiobooks (silent, invented titles): one chaptered M4B and one 3-part MP3 book.
# Usage: scripts/make-demo-audiobooks.sh <out-dir>
set -e
OUT="${1:?out dir}"; mkdir -p "$OUT"
FF="ffmpeg -nostdin -hide_banner -loglevel error -y"
TMP=$(mktemp -d)

# M4B with three chapters and a cover
$FF -f lavfi -i "gradients=size=500x500:c0=0x2a4d69:c1=0xe8c170" -frames:v 1 -q:v 3 "$TMP/a.jpg"
cat > "$TMP/meta.txt" <<'M'
;FFMETADATA1
title=The Lantern Road
artist=Wren Halloway
album_artist=Wren Halloway
album=The Lantern Road
date=2019
genre=Audiobook
[CHAPTER]
TIMEBASE=1/1000
START=0
END=600000
title=Chapter 1: The Gate
[CHAPTER]
TIMEBASE=1/1000
START=600000
END=1200000
title=Chapter 2: The Ferry
[CHAPTER]
TIMEBASE=1/1000
START=1200000
END=1800000
title=Chapter 3: Home Again
M
$FF -f lavfi -i "anullsrc=r=22050:cl=mono" -t 1800 -c:a aac -b:a 32k "$TMP/a.m4a"
$FF -i "$TMP/a.m4a" -i "$TMP/meta.txt" -i "$TMP/a.jpg" -map 0:a -map 2:v -map_metadata 1 -map_chapters 1 \
    -c:a copy -c:v mjpeg -disposition:v attached_pic "$OUT/The Lantern Road.m4b"

# MP3 book in three parts
mkdir -p "$OUT/Tide Clocks"
$FF -f lavfi -i "gradients=size=500x500:c0=0x5b2a69:c1=0x9fe8c1" -frames:v 1 -q:v 3 "$TMP/b.jpg"
for i in 1 2 3; do
  $FF -f lavfi -i "anullsrc=r=22050:cl=mono" -i "$TMP/b.jpg" -map 0:a -map 1:v -t 420 -c:v copy \
      -disposition:v attached_pic -c:a libmp3lame -q:a 9 -id3v2_version 3 \
      -metadata title="Part $i" -metadata artist="Odile Marsh" -metadata album_artist="Odile Marsh" \
      -metadata album="Tide Clocks" -metadata genre="Audiobook" -metadata track="$i/3" -metadata date=2021 \
      "$OUT/Tide Clocks/0$i Part $i.mp3"
done
rm -rf "$TMP"
echo "demo audiobooks in $OUT"
