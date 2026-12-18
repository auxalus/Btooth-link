#!/bin/bash
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
cd "$ROOT"

if [[ -d "/Applications/Xcode.app/Contents/Developer" ]]; then
    export DEVELOPER_DIR="/Applications/Xcode.app/Contents/Developer"
fi

swift build -c release --product MacLink
BIN_DIR="$(swift build -c release --show-bin-path)"

APP="$ROOT/dist/MacLink.app"
rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"

cp "$BIN_DIR/MacLink" "$APP/Contents/MacOS/MacLink"
cp "$ROOT/Resources/Info.plist" "$APP/Contents/Info.plist"
cp "$ROOT/Sources/MacLinkApp/Resources/buds_t310.png" "$APP/Contents/Resources/buds_t310.png"

if [[ -d "$BIN_DIR/MacLink_MacLinkApp.bundle" ]]; then
    cp -R "$BIN_DIR/MacLink_MacLinkApp.bundle" "$APP/Contents/Resources/"
fi

swift "$ROOT/scripts/generate-icon.swift" "$APP/Contents/Resources"
codesign --force --sign - "$APP"
codesign --verify --deep --strict "$APP"

echo "Built $APP"
