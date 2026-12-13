#!/bin/bash
# Builds WhooshHUD.app next to this script. Needs Xcode's command-line tools (swiftc).
set -euo pipefail
cd "$(dirname "$0")"

APP=WhooshHUD.app
rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS"

# Universal binary: Apple silicon and Intel.
SRC=(main.swift Link.swift Stats.swift HUD.swift)
TMP=$(mktemp -d)
trap 'rm -rf "$TMP"' EXIT
for ARCH in arm64 x86_64; do
  swiftc -O -swift-version 5 -target "$ARCH-apple-macos13.0" -o "$TMP/WhooshHUD-$ARCH" "${SRC[@]}"
done
lipo -create -output "$APP/Contents/MacOS/WhooshHUD" "$TMP/WhooshHUD-arm64" "$TMP/WhooshHUD-x86_64"

cat > "$APP/Contents/Info.plist" <<'PLIST'
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
  <key>CFBundleName</key><string>WhooshHUD</string>
  <key>CFBundleDisplayName</key><string>WhooshHUD</string>
  <key>CFBundleIdentifier</key><string>local.whooshhud</string>
  <key>CFBundleExecutable</key><string>WhooshHUD</string>
  <key>CFBundlePackageType</key><string>APPL</string>
  <key>CFBundleShortVersionString</key><string>1.0</string>
  <key>CFBundleVersion</key><string>1</string>
  <key>LSMinimumSystemVersion</key><string>13.0</string>
  <key>LSUIElement</key><true/>
  <key>NSHighResolutionCapable</key><true/>
  <key>NSLocalNetworkUsageDescription</key>
  <string>WhooshHUD receives live ride data from MyWhoosh on your local network.</string>
</dict>
</plist>
PLIST

codesign --force --sign - "$APP"
echo "Built $(pwd)/$APP"
