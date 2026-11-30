#!/bin/bash
# Builds Glir and wraps the binary into build/Glir.app
# Usage: scripts/build-app.sh [debug|release]
set -euo pipefail
cd "$(dirname "$0")/.."
CONFIG="${1:-debug}"
if ! swift build -c "$CONFIG" > /tmp/glir-swiftbuild.log 2>&1; then
  grep -E "error:" /tmp/glir-swiftbuild.log | sort -u
  echo "BUILD FAILED (full log: /tmp/glir-swiftbuild.log)"
  exit 1
fi
BIN="$(swift build -c "$CONFIG" --show-bin-path)/Glir"
[ -x "$BIN" ] || { echo "BUILD FAILED"; exit 1; }
APP="build/Glir.app"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
cp "$BIN" "$APP/Contents/MacOS/Glir"
# app icon
iconutil -c icns branding/Glir.iconset -o "$APP/Contents/Resources/Glir.icns"
# bundled helper tools (fpcalc from Chromaprint, see vendor/README.md)
[ -f vendor/fpcalc ] || echo "note: vendor/fpcalc missing — run scripts/fetch-fpcalc.sh to enable Identify by Sound"
for tool in vendor/fpcalc; do
  [ -f "$tool" ] && cp "$tool" "$APP/Contents/Resources/" && codesign --force --sign - "$APP/Contents/Resources/$(basename "$tool")" >/dev/null 2>&1
done
cat > "$APP/Contents/Info.plist" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
  <key>CFBundleName</key><string>Glir</string>
  <key>CFBundleDisplayName</key><string>Glir</string>
  <key>CFBundleIdentifier</key><string>local.alex.glir</string>
  <key>CFBundleExecutable</key><string>Glir</string>
  <key>CFBundlePackageType</key><string>APPL</string>
  <key>CFBundleIconFile</key><string>Glir</string>
  <key>CFBundleShortVersionString</key><string>0.1</string>
  <key>CFBundleVersion</key><string>1</string>
  <key>LSMinimumSystemVersion</key><string>14.0</string>
  <key>NSHighResolutionCapable</key><true/>
  <key>NSPrincipalClass</key><string>NSApplication</string>
</dict></plist>
PLIST
codesign --force --sign - "$APP" >/dev/null 2>&1 || true
echo "BUILD OK: $(pwd)/$APP"
