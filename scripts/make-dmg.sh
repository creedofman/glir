#!/bin/bash
# Packages a built Glir.app into a drag-to-Applications DMG.
# Usage: scripts/make-dmg.sh [path/to/Glir.app]      (default: $GLIR_APP_OUT or build/Glir.app)
# Environment: GLIR_VERSION (file name), GLIR_DMG_OUT (default dist/Glir-<version>.dmg),
#              GLIR_SIGN_IDENTITY (signs the DMG with Developer ID when set)
set -euo pipefail
cd "$(dirname "$0")/.."
APP="${1:-${GLIR_APP_OUT:-build/Glir.app}}"
[ -d "$APP" ] || { echo "app not found: $APP (run scripts/build-app.sh first)"; exit 1; }
. scripts/_version.sh; resolve_version
OUT="${GLIR_DMG_OUT:-dist/Glir-$GLIR_VERSION_FULL.dmg}"
mkdir -p "$(dirname "$OUT")"; rm -f "$OUT"
STAGE=$(mktemp -d); trap 'rm -rf "$STAGE"' EXIT
ditto "$APP" "$STAGE/Glir.app"
ln -s /Applications "$STAGE/Applications"
cp THIRD_PARTY_NOTICES.md LICENSE "$STAGE/"
cp -R licenses "$STAGE/licenses"
# optional volume icon: branding/Glir.iconset -> .VolumeIcon.icns
if iconutil -c icns branding/Glir.iconset -o "$STAGE/.VolumeIcon.icns" 2>/dev/null; then
  SetFile -a C "$STAGE" 2>/dev/null || true
fi
hdiutil create -quiet -volname "Glir" -srcfolder "$STAGE" -fs HFS+ -format UDZO -imagekey zlib-level=9 -ov "$OUT"
if [ -n "${GLIR_SIGN_IDENTITY:-}" ]; then
  codesign --force --timestamp --sign "$GLIR_SIGN_IDENTITY" "$OUT"
  echo "DMG signed"
else
  echo "DMG not signed (GLIR_SIGN_IDENTITY unset)"
fi
hdiutil verify -quiet "$OUT"
( cd "$(dirname "$OUT")" && shasum -a 256 "$(basename "$OUT")" > "$(basename "$OUT").sha256" )
echo "DMG OK: $(cd "$(dirname "$OUT")" && pwd)/$(basename "$OUT")"
