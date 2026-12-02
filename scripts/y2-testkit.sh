#!/bin/bash
# Glir — Milestone 1: write a small test library to the Y2's microSD card so we can
# learn exactly what the player expects (art sizes, tag versions, sorting, playlist paths).
#
# Writes ONLY:  <card>/GlirTest/...   and   <card>/GlirTest-PL-*.m3u[8]
#               and <card>/Playlists/GlirTest-PL-dotdot.m3u
# Deletes nothing. Remove it all later by deleting those items.
#
# Needs ffmpeg (brew install ffmpeg).
# Usage:  bash y2-testkit.sh /Volumes/<CARD_NAME>
#         bash y2-testkit.sh --local ./out     (build into a local folder, for a dry run)

set -e
export COPYFILE_DISABLE=1   # stop macOS from writing ._ AppleDouble files

if [ "$1" = "--local" ]; then CARD="${2%/}"; mkdir -p "$CARD"; else CARD="${1%/}"; fi
if [ -z "$CARD" ] || [ ! -d "$CARD" ]; then
  echo "Usage: bash y2-testkit.sh /Volumes/<CARD_NAME>"; ls -1 /Volumes 2>/dev/null; exit 1
fi
command -v ffmpeg >/dev/null || { echo "ffmpeg not found — brew install ffmpeg"; exit 1; }

ROOT="$CARD/GlirTest"
if [ -e "$ROOT" ]; then echo "$ROOT already exists — delete it first to rebuild."; exit 1; fi
TMP=$(mktemp -d)
FF="ffmpeg -nostdin -hide_banner -loglevel error -y"

# ---- cover images -------------------------------------------------------
$FF -f lavfi -i "testsrc2=size=500x500"   -frames:v 1 -q:v 3 "$TMP/art500.jpg"
$FF -f lavfi -i "testsrc2=size=1400x1400" -frames:v 1 -q:v 3 "$TMP/art1400.jpg"
$FF -f lavfi -i "smptebars=size=500x500"  -frames:v 1        "$TMP/art500.png"
$FF -f lavfi -i "mandelbrot=size=500x500" -frames:v 1 -q:v 3 "$TMP/art500b.jpg"

FREQ=300
# make_track <outfile> <id3ver 3|4> <art file or ""> <title> <artist> <album> <albumartist> <track or ""> <disc or ""> <compilation 0|1>
make_track() {
  local out="$1" ver="$2" art="$3" title="$4" artist="$5" album="$6" aa="$7" trk="$8" disc="$9" comp="${10}"
  FREQ=$((FREQ + 40))
  local args=(-f lavfi -i "sine=frequency=$FREQ:duration=6")
  if [ -n "$art" ]; then
    args+=(-i "$art" -map 0:a -map 1:v -c:v copy -disposition:v attached_pic
           -metadata:s:v title="Album cover" -metadata:s:v comment="Cover (front)")
  fi
  args+=(-c:a libmp3lame -q:a 2 -id3v2_version "$ver"
         -metadata title="$title" -metadata artist="$artist" -metadata album="$album"
         -metadata album_artist="$aa" -metadata genre="Test" -metadata date="2026")
  [ -n "$trk" ]  && args+=(-metadata track="$trk")
  [ -n "$disc" ] && args+=(-metadata disc="$disc")
  [ "$comp" = 1 ] && args+=(-metadata compilation=1)
  mkdir -p "$(dirname "$out")"
  $FF "${args[@]}" "$out"
}

A="Glir Test"
# T1 — the baseline we expect to work: ID3v2.3, 500px JPEG, track numbers
for n in 1 2 3; do make_track "$ROOT/$A/T1 Baseline/0$n T1 Song $n.mp3" 3 "$TMP/art500.jpg" "T1 Song $n" "$A" "T1 Baseline" "$A" "$n/3" "" 0; done
# T2 — large 1400px art (does it display? slow? crash?)
for n in 1 2 3; do make_track "$ROOT/$A/T2 Big Art/0$n T2 Song $n.mp3" 3 "$TMP/art1400.jpg" "T2 Song $n" "$A" "T2 Big Art" "$A" "$n/3" "" 0; done
# T3 — PNG art
for n in 1 2 3; do make_track "$ROOT/$A/T3 PNG Art/0$n T3 Song $n.mp3" 3 "$TMP/art500.png" "T3 Song $n" "$A" "T3 PNG Art" "$A" "$n/3" "" 0; done
# T4 — ID3v2.4 tags
for n in 1 2 3; do make_track "$ROOT/$A/T4 ID3v24/0$n T4 Song $n.mp3" 4 "$TMP/art500b.jpg" "T4 Song $n" "$A" "T4 ID3v24" "$A" "$n/3" "" 0; done
# T5 — no track numbers; filenames deliberately out of order (c,a,b) vs titles 1,2,3
make_track "$ROOT/$A/T5 No Track Numbers/c.mp3" 3 "" "T5 Song 1" "$A" "T5 No Track Numbers" "$A" "" "" 0
make_track "$ROOT/$A/T5 No Track Numbers/a.mp3" 3 "" "T5 Song 2" "$A" "T5 No Track Numbers" "$A" "" "" 0
make_track "$ROOT/$A/T5 No Track Numbers/b.mp3" 3 "" "T5 Song 3" "$A" "T5 No Track Numbers" "$A" "" "" 0
# T6 — Unicode in names and tags
make_track "$ROOT/$A/T6 Café Ünïcode/01 Café Song.mp3"   3 "$TMP/art500.jpg" "Café Song"   "$A" "T6 Café Ünïcode" "$A" "1/2" "" 0
make_track "$ROOT/$A/T6 Café Ünïcode/02 Über Song.mp3"   3 "$TMP/art500.jpg" "Über Song"   "$A" "T6 Café Ünïcode" "$A" "2/2" "" 0
# T7 — two discs; expected order D1T1, D1T2, D2T1, D2T2
for d in 1 2; do for n in 1 2; do
  make_track "$ROOT/$A/T7 Multi Disc/$d-0$n T7 Disc$d Track$n.mp3" 3 "$TMP/art500b.jpg" "T7 Disc$d Track$n" "$A" "T7 Multi Disc" "$A" "$n/2" "$d/2" 0
done; done
# T8 — compilation: different track artists, album artist "Various Artists" — one album or three?
i=0; for art in "Alpha Band" "Bravo Singer" "Charlie Trio"; do i=$((i+1))
  make_track "$ROOT/Various Artists/T8 Compilation/0$i $art - T8 Song $i.mp3" 3 "$TMP/art500.jpg" "T8 Song $i" "$art" "T8 Compilation" "Various Artists" "$i/3" "" 1
done

# ---- playlists: same idea, five path styles --------------------------------
T1="Glir Test/T1 Baseline"; T2="Glir Test/T2 Big Art"; T4="Glir Test/T4 ID3v24"
# P1 — inside GlirTest, paths relative to the playlist file
printf '%s\n' "$T1/01 T1 Song 1.mp3" "$T2/02 T2 Song 2.mp3" "$T4/03 T4 Song 3.mp3" > "$ROOT/GlirTest-PL1-relative.m3u"
# P2 — card root, absolute paths with forward slashes
printf '%s\n' "/GlirTest/$T1/02 T1 Song 2.mp3" "/GlirTest/$T2/03 T2 Song 3.mp3" "/GlirTest/$T4/01 T4 Song 1.mp3" > "$CARD/GlirTest-PL2-root-absolute.m3u"
# P3 — card root, Windows-style backslashes + CRLF line endings
printf '%s\r\n' "\\GlirTest\\Glir Test\\T1 Baseline\\03 T1 Song 3.mp3" "\\GlirTest\\Glir Test\\T2 Big Art\\01 T2 Song 1.mp3" > "$CARD/GlirTest-PL3-backslash.m3u"
# P4 — in a /Playlists folder, ../ relative paths
mkdir -p "$CARD/Playlists"
printf '%s\n' "../GlirTest/$T1/01 T1 Song 1.mp3" "../GlirTest/$T4/02 T4 Song 2.mp3" > "$CARD/Playlists/GlirTest-PL4-dotdot.m3u"
# P5 — extended M3U8 (UTF-8) with #EXTINF and Unicode paths, card root, relative to root
{ echo "#EXTM3U"
  echo "#EXTINF:6,Glir Test - Café Song"; echo "GlirTest/Glir Test/T6 Café Ünïcode/01 Café Song.mp3"
  echo "#EXTINF:6,Glir Test - Über Song"; echo "GlirTest/Glir Test/T6 Café Ünïcode/02 Über Song.mp3"
} > "$CARD/GlirTest-PL5-extm3u-utf8.m3u8"

rm -rf "$TMP"
command -v dot_clean >/dev/null && dot_clean -m "$ROOT" 2>/dev/null || true
sync
echo "Test kit written:"; find "$ROOT" "$CARD"/GlirTest-PL* "$CARD/Playlists/GlirTest-PL4-dotdot.m3u" -type f | sed "s|^$CARD|  |" | sort
echo; echo "Now eject the card safely, put it in the Y2, let it rescan, then check that the tracks and audiobooks show up."
