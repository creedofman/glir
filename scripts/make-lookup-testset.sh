#!/bin/bash
# Badly-tagged copies of real albums (silent audio) for testing Look Up Online / Get Album Artwork.
# Usage: scripts/make-lookup-testset.sh <out-dir>
set -e
OUT="${1:?out dir}"; mkdir -p "$OUT"
FF="ffmpeg -nostdin -hide_banner -loglevel error -y"
mk() { # dir file seconds title artist album track
  mkdir -p "$OUT/$1"
  $FF -f lavfi -i "anullsrc=r=44100:cl=mono" -t "$3" -c:a libmp3lame -q:a 9 -id3v2_version 3 \
    -metadata title="$4" -metadata artist="$5" -metadata album="$6" ${7:+-metadata track="$7"} "$OUT/$1/$2"
}
# 1) OK Computer ripped with no track names: "Track 01" etc., lower-case artist/album, real lengths.
i=0
for len in 284 383 268 265 299 262 117 231 285 229 260 325; do i=$((i+1))
  n=$(printf %02d $i)
  mk "ok computer rip" "Track $n.mp3" $len "Track $n" "radiohead" "ok computer" $i
done
# 2) Nevermind, correctly named but no artwork (for Get Album Artwork).
i=0
for t in "Smells Like Teen Spirit" "In Bloom" "Come as You Are" "Breed"; do i=$((i+1))
  mk "nevermind" "$i $t.mp3" 30 "$t" "Nirvana" "Nevermind" $i
done
# 3) A lone single with a typo, for song-mode lookup.
mk "singles" "karma.mp3" 264 "Karma Police" "Radiohead" "" ""
echo "test set in $OUT"
