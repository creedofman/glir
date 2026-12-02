#!/bin/bash
# Builds Glir and wraps the binary into build/Glir.app
# Usage: scripts/build-app.sh [debug|release] [--universal]
#   --universal   build arm64 + x86_64 in one binary (SwiftPM multi-arch; used for releases)
# Environment:
#   GLIR_APP_OUT       output bundle path (default build/Glir.app)
#   GLIR_BUNDLE_ID     bundle identifier (default local.user.glir)
#   GLIR_VERSION       version, e.g. 1.2.3 (default: git describe, else 0.0.0-dev)
#   GLIR_BUILD         build number (default: git commit count)
#   GLIR_SIGN_IDENTITY Developer ID Application identity; unset = ad-hoc signing
set -euo pipefail
cd "$(dirname "$0")/.."
CONFIG=debug; ARCHS=()
for a in "$@"; do case "$a" in
  debug|release) CONFIG="$a" ;;
  --universal) ARCHS=(--arch arm64 --arch x86_64) ;;
  *) echo "unknown argument: $a"; exit 2 ;;
esac; done
. scripts/_version.sh; resolve_version
MIN_MACOS=$(sed -nE 's/.*\.macOS\(\.v([0-9]+)\).*/\1/p' Package.swift | head -1)
[ -n "$MIN_MACOS" ] || { echo "cannot read minimum macOS from Package.swift"; exit 1; }
if ! swift build -c "$CONFIG" ${ARCHS[@]+"${ARCHS[@]}"} > /tmp/glir-swiftbuild.log 2>&1; then
  grep -E "error:" /tmp/glir-swiftbuild.log | sort -u
  echo "BUILD FAILED (full log: /tmp/glir-swiftbuild.log)"
  exit 1
fi
BIN="$(swift build -c "$CONFIG" ${ARCHS[@]+"${ARCHS[@]}"} --show-bin-path)/Glir"
[ -x "$BIN" ] || { echo "BUILD FAILED"; exit 1; }
# GLIR_APP_OUT / GLIR_BUNDLE_ID let a throwaway test copy be built elsewhere without touching build/Glir.app
APP="${GLIR_APP_OUT:-build/Glir.app}"
BUNDLE_ID="${GLIR_BUNDLE_ID:-local.user.glir}"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
cp "$BIN" "$APP/Contents/MacOS/Glir"
# AppleScript dictionary (Glir.sdef; see README ▸ Scripting)
cp Resources/Glir.sdef "$APP/Contents/Resources/Glir.sdef"
# app icon
iconutil -c icns branding/Glir.iconset -o "$APP/Contents/Resources/Glir.icns"
# bundled helper tools (vendor/README.md): ffmpeg + ffprobe (scripts/fetch-ffmpeg.sh), fpcalc (scripts/fetch-fpcalc.sh)
TOOLS=()
for tool in ffmpeg ffprobe fpcalc; do
  if [ -f "vendor/$tool" ]; then cp "vendor/$tool" "$APP/Contents/Resources/$tool"; TOOLS+=("$APP/Contents/Resources/$tool")
  else echo "note: vendor/$tool missing - run scripts/fetch-ffmpeg.sh / fetch-fpcalc.sh (the app falls back to Homebrew copies)"; fi
done
cp THIRD_PARTY_NOTICES.md LICENSE "$APP/Contents/Resources/"
# licence texts + About-panel credits (the standard About panel shows Credits.html automatically)
rm -rf "$APP/Contents/Resources/licenses"; cp -R licenses "$APP/Contents/Resources/licenses"
cp Resources/Credits.html "$APP/Contents/Resources/Credits.html"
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
  <key>CFBundleShortVersionString</key><string>$GLIR_VERSION_SHORT</string>
  <key>CFBundleVersion</key><string>$GLIR_BUILD_NUM</string>
  <key>LSMinimumSystemVersion</key><string>$MIN_MACOS.0</string>
  <key>NSHighResolutionCapable</key><true/>
  <key>NSPrincipalClass</key><string>NSApplication</string>
  <key>NSAppleScriptEnabled</key><true/>
  <key>OSAScriptingDefinition</key><string>Glir.sdef</string>
  <key>NSLocalNetworkUsageDescription</key><string>Glir shares your library with other Macs on your local network and plays libraries they share.</string>
  <key>NSBonjourServices</key><array><string>_glir._tcp</string></array>
  <key>NSAppleEventsUsageDescription</key><string>Glir uses scripting only when you run an AppleScript that controls it or another app.</string>
  <key>NSHumanReadableCopyright</key><string>Copyright (c) 2026 Alex (creedofman). MIT licensed. Includes third-party software; see Credits and THIRD_PARTY_NOTICES.md.</string>
  <key>CFBundleGetInfoString</key><string>Glir $GLIR_VERSION_FULL</string>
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
# Signing: helpers first (inside-out), then the app. GLIR_SIGN_IDENTITY set = Developer ID + hardened runtime + timestamp.
if [ -n "${GLIR_SIGN_IDENTITY:-}" ]; then
  for t in ${TOOLS[@]+"${TOOLS[@]}"}; do
    codesign --force --options runtime --timestamp --sign "$GLIR_SIGN_IDENTITY" "$t"
  done
  codesign --force --options runtime --timestamp --entitlements Resources/Glir.entitlements --sign "$GLIR_SIGN_IDENTITY" "$APP"
  codesign --verify --deep --strict "$APP"
  echo "signed with Developer ID identity (hardened runtime)"
else
  for t in ${TOOLS[@]+"${TOOLS[@]}"}; do codesign --force --sign - "$t" >/dev/null 2>&1 || true; done
  codesign --force --sign - "$APP" >/dev/null 2>&1 || true
  echo "ad-hoc signed (set GLIR_SIGN_IDENTITY for a distributable build; spctl will reject ad-hoc builds)"
fi
echo "version $GLIR_VERSION_FULL ($GLIR_BUILD_NUM), min macOS $MIN_MACOS"
case "$APP" in /*) echo "BUILD OK: $APP" ;; *) echo "BUILD OK: $(pwd)/$APP" ;; esac
