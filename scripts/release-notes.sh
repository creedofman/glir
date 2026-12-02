#!/bin/bash
# Prints GitHub release notes for a version: its CHANGELOG.md section, then install/verify/licence blocks.
# Usage: scripts/release-notes.sh <version> [status-line]      (version without the leading "v")
# If CHANGELOG.md has no section for the version, falls back to the commit subjects since the previous tag.
set -euo pipefail
cd "$(dirname "$0")/.."
VER="${1:?usage: release-notes.sh <version> [status-line]}"
STATUS="${2:-}"

body=$(awk -v v="$VER" '
  $0 ~ "^## \\[" v "\\]" { on=1; next }
  on && (/^## \[/ || /^\[[^]]+\]: /) { exit }
  on { print }
' CHANGELOG.md 2>/dev/null | sed -e :a -e '/^\n*$/{$d;N;ba' -e '}')

if [ -z "$(printf '%s' "$body" | tr -d '[:space:]')" ]; then
  prev=$(git describe --tags --abbrev=0 "v$VER^" 2>/dev/null || true)
  range="${prev:+$prev..}v$VER"
  [ -n "$(git tag -l "v$VER")" ] || range="${prev:+$prev..}HEAD"
  body="### Changes"$'\n'"$(git log --no-merges --pretty='- %s' "$range" 2>/dev/null | grep -v '^- Merge ' || true)"
fi

cat <<EOF
$body

---

### Install
1. Download **Glir-$VER.dmg** below, open it and drag **Glir** to **Applications**.
2. Open Glir. The app is signed with a Developer ID and notarized by Apple, so it opens without extra steps.
3. Requires macOS 14 or later. Runs natively on Apple Silicon and Intel.

### Verify the download
\`\`\`
shasum -a 256 -c Glir-$VER.dmg.sha256
\`\`\`

### Licences and source
Glir is MIT licensed. The app bundles ffmpeg, LAME and fpcalc as separate programs under their own licences
(see \`THIRD_PARTY_NOTICES.md\` inside the DMG). The corresponding source is attached as
\`glir-third-party-sources-$VER.tar.gz\`.

Full history: [CHANGELOG.md](https://github.com/creedofman/glir/blob/main/CHANGELOG.md)${STATUS:+

<sub>Build status: $STATUS</sub>}
EOF
