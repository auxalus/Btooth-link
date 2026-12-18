#!/bin/bash
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
cd "$ROOT"

if [[ -d "/Applications/Xcode.app/Contents/Developer" ]]; then
    export DEVELOPER_DIR="/Applications/Xcode.app/Contents/Developer"
fi

swift build -c release --arch arm64 --arch x86_64 --product MacLink
BIN_DIR="$(swift build -c release --arch arm64 --arch x86_64 --show-bin-path)"

DIST="$ROOT/dist"
APP="$DIST/MacLink.app"
rm -rf "$APP" "$DIST/MacLink.zip" "$DIST/MacLink.dmg" "$DIST/SHA256SUMS.txt"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"

cp "$BIN_DIR/MacLink" "$APP/Contents/MacOS/MacLink"
cp "$ROOT/Resources/Info.plist" "$APP/Contents/Info.plist"
cp "$ROOT/Sources/MacLinkApp/Resources/buds_t310.png" "$APP/Contents/Resources/buds_t310.png"

if [[ -d "$BIN_DIR/MacLink_MacLinkApp.bundle" ]]; then
    cp -R "$BIN_DIR/MacLink_MacLinkApp.bundle" "$APP/Contents/Resources/"
fi

swift "$ROOT/scripts/generate-icon.swift" "$APP/Contents/Resources"
codesign --force --deep --sign - "$APP"
codesign --verify --deep --strict "$APP"

# Shareable ZIP archive
ditto -c -k --sequesterRsrc --keepParent "$APP" "$DIST/MacLink.zip"

# Shareable DMG disk image with Applications drop link + quick instructions
DMG_ROOT="$(mktemp -d "$ROOT/.build/dmg-root.XXXXXX")"
trap 'rm -rf "$DMG_ROOT"' EXIT
ditto "$APP" "$DMG_ROOT/MacLink.app"
ln -s /Applications "$DMG_ROOT/Applications"

cat > "$DMG_ROOT/Read Me.txt" <<'EOF'
MacLink — Menu Bar Controls for realme Buds T310

How to install:
1. Drag MacLink.app into the Applications folder.
2. Open MacLink from Applications (or Spotlight).
   - Because this build is not Apple Developer ID notarized, macOS may block
     opening it on first launch from an internet download.
   - To allow it: open System Settings -> Privacy & Security, scroll down,
     and click "Open Anyway" next to MacLink (or run:
     xattr -cr /Applications/MacLink.app).
3. Click "Allow" when macOS asks for Bluetooth access.
4. Click the earbuds icon in the top-right menu bar to open controls.
   Right-click the icon for Reconnect / Preview Mode / Quit.
EOF

hdiutil create -volname "MacLink" -srcfolder "$DMG_ROOT" -fs HFS+ \
    -format UDZO -ov "$DIST/MacLink.dmg"

(
    cd "$DIST"
    shasum -a 256 MacLink.dmg MacLink.zip > SHA256SUMS.txt
)

echo "Built universal app: $APP"
echo "Shareable DMG: $DIST/MacLink.dmg"
echo "Shareable ZIP: $DIST/MacLink.zip"
