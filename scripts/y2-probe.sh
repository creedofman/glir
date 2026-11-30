#!/bin/bash
# Glir — Milestone 1: inspect the Innioasis Y2's microSD card.
# READ-ONLY: lists structure, playlists, hidden/database files. Writes nothing.
# Usage:  bash y2-probe.sh /Volumes/<CARD_NAME>

CARD="${1%/}"
if [ -z "$CARD" ] || [ ! -d "$CARD" ]; then
  echo "Usage: bash y2-probe.sh /Volumes/<CARD_NAME>"; echo "Mounted volumes:"; ls -1 /Volumes; exit 1
fi

echo "== Volume info =="
diskutil info "$CARD" | grep -E "Volume Name|File System Personality|Volume Total Space|Volume Free Space|Allocation Block Size|Device Location|Protocol" | sed 's/^ */  /'

echo; echo "== Top level (incl. hidden) =="
ls -la "$CARD" | sed 's/^/  /'

echo; echo "== Folder tree, 3 levels deep (first 120 dirs) =="
find "$CARD" -maxdepth 3 -type d ! -path '*/.Spotlight-V100*' ! -path '*/.fseventsd*' ! -path '*/.Trashes*' 2>/dev/null | head -120 | sed "s|^$CARD|  .|"

echo; echo "== File counts by extension =="
find "$CARD" -type f ! -name '._*' 2>/dev/null | sed -n 's/.*\.\([^./]*\)$/\1/p' | tr 'A-Z' 'a-z' | sort | uniq -c | sort -rn | head -25 | sed 's/^/  /'

echo; echo "== Possible device database / index / config files =="
find "$CARD" -maxdepth 3 -type f \( -iname '*.db' -o -iname '*.sqlite*' -o -iname '*.dat' -o -iname '*.idx' -o -iname '*.ini' -o -iname '*.cfg' -o -iname '*.json' -o -iname '*.xml' -o -iname '*.bin' \) 2>/dev/null | while read -r f; do
  printf "  %-70s %s bytes\n" "${f#$CARD}" "$(stat -f%z "$f")"
done

echo; echo "== Playlists found (.m3u / .m3u8 / .pls) =="
find "$CARD" -type f \( -iname '*.m3u' -o -iname '*.m3u8' -o -iname '*.pls' \) ! -name '._*' 2>/dev/null | while read -r p; do
  echo "  --- ${p#$CARD}  ($(file -b "$p"))"
  head -12 "$p" | cat -v | sed 's/^/      /'
done

echo; echo "== macOS junk files (AppleDouble ._*, .DS_Store) =="
echo "  ._* files:     $(find "$CARD" -name '._*' 2>/dev/null | wc -l | tr -d ' ')"
echo "  .DS_Store:     $(find "$CARD" -name '.DS_Store' 2>/dev/null | wc -l | tr -d ' ')"

echo; echo "== Sample of 5 music files with tag/art info =="
find "$CARD" -type f \( -iname '*.mp3' -o -iname '*.flac' -o -iname '*.m4a' \) ! -name '._*' 2>/dev/null | head -5 | while read -r f; do
  echo "  ${f#$CARD}"
  if command -v ffprobe >/dev/null; then
    ffprobe -v error -show_entries format_tags=title,artist,album,track:stream=codec_name,width,height -of compact "$f" 2>/dev/null | sed 's/^/      /'
  fi
done
echo; echo "Done. Paste this output back to Claude."
