#!/bin/bash
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
WIN_DIR="$ROOT/windows"
DIST="$ROOT/dist"
STAGE="$ROOT/windows/target/dist-stage"

cargo test --manifest-path "$WIN_DIR/Cargo.toml"
cargo build --manifest-path "$WIN_DIR/Cargo.toml" --release --target x86_64-pc-windows-gnu --bins

EXE="$WIN_DIR/target/x86_64-pc-windows-gnu/release/MacLink.exe"
UNINSTALL="$WIN_DIR/target/x86_64-pc-windows-gnu/release/uninstall.exe"
LOADER="$(find "$WIN_DIR/target/x86_64-pc-windows-gnu/release/build" -path '*/out/x64/WebView2Loader.dll' | head -n 1)"

if [[ ! -f "$EXE" ]]; then
    echo "Missing built executable: $EXE" >&2
    exit 1
fi
if [[ ! -f "$UNINSTALL" ]]; then
    echo "Missing uninstaller executable: $UNINSTALL" >&2
    exit 1
fi
if [[ -z "$LOADER" || ! -f "$LOADER" ]]; then
    echo "Missing WebView2Loader.dll in build output" >&2
    exit 1
fi

rm -rf "$STAGE" "$DIST/MacLink-Windows-x64.zip"
mkdir -p "$STAGE/MacLink-Windows" "$DIST"

cp "$EXE" "$STAGE/MacLink-Windows/MacLink.exe"
cp "$UNINSTALL" "$STAGE/MacLink-Windows/uninstall.exe"
cp "$LOADER" "$STAGE/MacLink-Windows/WebView2Loader.dll"

cat > "$STAGE/MacLink-Windows/Read Me.txt" <<'EOF'
MacLink for Windows — System Tray Controls for realme Buds T310

How to run:
1. Extract this entire MacLink-Windows folder (keep MacLink.exe, uninstall.exe, and WebView2Loader.dll together).
2. Double-click MacLink.exe.
3. On first launch, Windows will prompt whether to add MacLink to Startup apps so it launches automatically when you sign in.
   - You can also toggle this anytime by right-clicking the tray icon -> "Run at Windows Startup".
4. Look in the bottom-right Windows taskbar notification area (system tray / "^" overflow arrow):
   - Drag the MacLink earbuds icon onto the taskbar corner if Windows places it inside "^".
   - Left-click the icon to open/close the flyout controls; click the bottom downward arrow bar to expand/collapse extra controls.
   - Right-click the icon for Reconnect, Preview UI Mode, Find My Earbuds, Run at Windows Startup, Uninstall MacLink, or Quit.
5. Uninstall:
   - Double-click uninstall.exe (or remove MacLink from Windows Settings -> Apps -> Installed apps) to stop MacLink, remove Startup & Registry entries, and clean up program files.
6. Windows SmartScreen:
   - Because this build is not Authenticode code-signed, if Windows warns about an unrecognized app, click "More info" -> "Run anyway".
EOF

python3 - "$STAGE" "$DIST/MacLink-Windows-x64.zip" <<'PY'
import os, sys, zipfile
stage, out_zip = sys.argv[1], sys.argv[2]
with zipfile.ZipFile(out_zip, "w", compression=zipfile.ZIP_DEFLATED, compresslevel=9) as zf:
    for root, _, files in os.walk(stage):
        for fn in sorted(files):
            full = os.path.join(root, fn)
            rel = os.path.relpath(full, stage).replace(os.sep, "/")
            zf.write(full, rel)
PY
(
    cd "$DIST"
    shasum -a 256 MacLink-Windows-x64.zip > SHA256SUMS-Windows.txt
)

echo "Built Windows archive: $DIST/MacLink-Windows-x64.zip"
