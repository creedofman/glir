#!/bin/bash
# Glir — Milestone 1: build-environment check.
# Read-only: reports what's installed; changes nothing.
# Usage:  bash env-check.sh

ok()   { printf "  \033[32m✔\033[0m %s\n" "$1"; }
bad()  { printf "  \033[31m✘\033[0m %s\n" "$1"; }
info() { printf "    %s\n" "$1"; }

echo "== macOS / hardware =="
ok "macOS $(sw_vers -productVersion) ($(uname -m))"

echo "== Xcode toolchain =="
if xcodebuild -version >/dev/null 2>&1; then
  ok "$(xcodebuild -version | head -1) at $(xcode-select -p)"
  ok "$(swift --version 2>&1 | head -1)"
else
  bad "xcodebuild not usable — run: sudo xcode-select -s /Applications/Xcode.app"
fi

echo "== Homebrew & native libraries =="
BREW=$(command -v brew || ls "$HOME/.homebrew/bin/brew" /usr/local/bin/brew 2>/dev/null | head -1)
if [ -n "$BREW" ]; then
  ok "Homebrew: $BREW ($($BREW --prefix))"
  for pkg in lame taglib ffmpeg libdiscid chromaprint; do
    if $BREW list --versions "$pkg" >/dev/null 2>&1; then
      ok "$($BREW list --versions $pkg)"
    else
      bad "$pkg not installed"
    fi
  done
  info "Install anything missing with:"
  info "  $BREW install lame taglib ffmpeg libdiscid chromaprint"
else
  bad "Homebrew not found"
fi

echo "== Optical drive =="
DRV=$(drutil list 2>/dev/null | sed -n '2,$p')
if [ -n "$DRV" ]; then
  ok "Drive(s) found:"; echo "$DRV" | sed 's/^/      /'
  drutil status 2>/dev/null | sed 's/^/      /'
else
  bad "No optical drive detected (plug in the external drive and re-run)"
fi

echo "== Mounted external volumes =="
for v in /Volumes/*; do
  [ "$v" = "/Volumes/Macintosh HD" ] && continue
  [ -d "$v" ] || continue
  fs=$(diskutil info "$v" 2>/dev/null | awk -F: '/File System Personality/{gsub(/^ +/,"",$2);print $2}')
  printf "    %-35s %s\n" "$v" "${fs:-?}"
done
echo
echo "Done. Paste this output back to Claude."
