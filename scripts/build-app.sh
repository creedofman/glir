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
# GLIR_APP_OUT / GLIR_BUNDLE_ID let a throwaway test copy be built elsewhere without touching build/Glir.app
APP="${GLIR_APP_OUT:-build/Glir.app}"
BUNDLE_ID="${GLIR_BUNDLE_ID:-local.alex.glir}"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
cp "$BIN" "$APP/Contents/MacOS/Glir"
# AppleScript dictionary (Glir.sdef; see README ▸ Scripting)
cp Resources/Glir.sdef "$APP/Contents/Resources/Glir.sdef"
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
  <key>CFBundleIdentifier</key><string>$BUNDLE_ID</string>
  <key>CFBundleExecutable</key><string>Glir</string>
  <key>CFBundlePackageType</key><string>APPL</string>
  <key>CFBundleIconFile</key><string>Glir</string>
  <key>CFBundleShortVersionString</key><string>0.1</string>
  <key>CFBundleVersion</key><string>1</string>
  <key>LSMinimumSystemVersion</key><string>14.0</string>
  <key>NSHighResolutionCapable</key><true/>
  <key>NSPrincipalClass</key><string>NSApplication</string>
  <key>NSAppleScriptEnabled</key><true/>
  <key>OSAScriptingDefinition</key><string>Glir.sdef</string>
  <key>NSLocalNetworkUsageDescription</key><string>Glir shares your library with other Macs on your local network and plays libraries they share.</string>
  <key>NSBonjourServices</key><array><string>_glir._tcp</string></array>
  <key>NSAppTransportSecurity</key><dict>
    <key>NSAllowsLocalNetworking</key><true/>
    <key>NSAllowsArbitraryLoadsForMedia</key><true/>
    <key>NSAllowsArbitraryLoads</key><true/>
    <key>NSExceptionDomains</key><dict>
      <key>accuraterip.com</key><dict>
        <key>NSIncludesSubdomains</key><true/>
        <key>NSExceptionAllowsInsecureHTTPLoads</key><true/>
      </dict>
    </dict>
  </dict>
</dict></plist>
PLIST
codesign --force --sign - "$APP" >/dev/null 2>&1 || true
case "$APP" in /*) echo "BUILD OK: $APP" ;; *) echo "BUILD OK: $(pwd)/$APP" ;; esac
