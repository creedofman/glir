#!/bin/bash
# Notarizes a signed DMG (or .app zip) with Apple's notary service, then staples and validates the ticket.
# Usage: scripts/notarize.sh dist/Glir-1.2.3.dmg
# Environment (App Store Connect API key; values are never printed):
#   GLIR_NOTARY_KEY_PATH  path to the AuthKey_XXXX.p8 file
#   GLIR_NOTARY_KEY_ID    key ID
#   GLIR_NOTARY_ISSUER    issuer UUID
set -euo pipefail
FILE="${1:-}"
[ -n "$FILE" ] && [ -f "$FILE" ] || { echo "usage: notarize.sh <file.dmg>"; exit 2; }
missing=()
for v in GLIR_NOTARY_KEY_PATH GLIR_NOTARY_KEY_ID GLIR_NOTARY_ISSUER; do [ -n "${!v:-}" ] || missing+=("$v"); done
if [ ${#missing[@]} -gt 0 ]; then echo "missing environment variables: ${missing[*]}"; exit 1; fi
[ -f "$GLIR_NOTARY_KEY_PATH" ] || { echo "GLIR_NOTARY_KEY_PATH does not point to a file"; exit 1; }
LOG=$(mktemp); trap 'rm -f "$LOG"' EXIT
if ! xcrun notarytool submit "$FILE" --key "$GLIR_NOTARY_KEY_PATH" --key-id "$GLIR_NOTARY_KEY_ID" \
     --issuer "$GLIR_NOTARY_ISSUER" --wait --output-format plist > "$LOG" 2>&1; then
  echo "notarytool failed:"; sed -E 's/(key-id|issuer)[^<]*//I' "$LOG" | tail -20; exit 1
fi
STATUS=$(/usr/libexec/PlistBuddy -c 'Print :status' "$LOG" 2>/dev/null || echo unknown)
ID=$(/usr/libexec/PlistBuddy -c 'Print :id' "$LOG" 2>/dev/null || echo unknown)
echo "notarization $ID: $STATUS"
if [ "$STATUS" != "Accepted" ]; then
  xcrun notarytool log "$ID" --key "$GLIR_NOTARY_KEY_PATH" --key-id "$GLIR_NOTARY_KEY_ID" --issuer "$GLIR_NOTARY_ISSUER" 2>&1 | tail -40 || true
  exit 1
fi
xcrun stapler staple "$FILE"
xcrun stapler validate "$FILE"
echo "NOTARIZED + STAPLED: $FILE"
