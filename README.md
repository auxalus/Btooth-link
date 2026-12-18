# Btooth-link (MacLink)

Native macOS menu bar dropdown utility for controlling **realme Buds T310** (and compatible OPPO/OnePlus/realme TWS earbuds) directly over Bluetooth Classic RFCOMM.

## Features

- **Menu Bar Popover**: Lives cleanly in the macOS top menu bar (`LSUIElement`) with live earbud battery percentage and left/right-click menus.
- **Battery & Status**: Real-time left bud, right bud, and charging case battery levels via RFCOMM (`0x0106` / pushes) plus Fast Pair Message Stream battery fallback.
- **Noise Control**: Switch between `ANC` (`Light`, `Medium`, `Deep`), `Off`, and `Transparency`, toggle Wind Noise Reduction, and customize the Touch & Hold ANC cycle.
- **Sound Effects & EQ**:
  - Toggle `Dynamic audio` and adjust 3-band Dynamic Sound sliders (`Low`, `Mid`, `High`).
  - Select built-in presets (`Original sound`, `Deep Bass`, `Serenade`, `Clear Bass`) or create/edit/delete 6-band Custom EQ presets.
  - Toggle `Spatial Audio` (with an `AVAudioEngine` stereo preview chime) and `Volume enhancer`.
- **Device & Modes**:
  - Manage `Dual-device connection` and inspect/connect/disconnect/forget paired devices.
  - Toggle low-latency `Game mode` with read-back verification.
  - Run `Earbud fit test`, customize Left/Right tap & hold `Gestures`, play `MindFlow` ambient soundscapes, and trigger `Find my earbuds`.
- **Preview Mode**: Test the full dropdown UI even when earbuds are disconnected.

## Build & Run

Requires macOS 14+ and Xcode (`DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer`).

```bash
# Run protocol unit tests
DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer swift test

# Build Universal MacLink.app + shareable MacLink.dmg & MacLink.zip in ./dist/
./scripts/build-app.sh

# Launch the menu bar app
open ./dist/MacLink.app
```

> **Note for sharing**: `build-app.sh` produces a universal (`arm64` + `x86_64`) ad-hoc signed `MacLink.dmg` and `MacLink.zip` in `dist/`. On a recipient's Mac, allow it once in **System Settings → Privacy & Security → Open Anyway** if Gatekeeper prompts.

### Windows (System Tray Flyout)

Requires Rust with `x86_64-pc-windows-gnu` (or native Windows MSVC toolchain):

```bash
# Run Windows protocol tests and package dist/MacLink-Windows-x64.zip
./scripts/build-windows.sh
```

- `windows/` — Rust Windows system tray app (`tray-icon` + WebView2 `wry` + Win32 `AF_BTH` RFCOMM + Windows 11 Acrylic backdrop) anchored to the bottom-right taskbar corner.

## Architecture

- `Sources/MacLinkKit/` — Protocol framing (`0xAA` LEB128 + slice reassembly), OPPO/realme command builders & decoders, `IOBluetooth` RFCOMM transport, and `BudsController` state management.
- `Sources/MacLinkApp/` — AppKit `NSStatusItem` + `NSPopover` shell, SwiftUI glassmorphic views, and `AVAudioEngine` ambient synthesizer.
- `Tests/MacLinkKitTests/` — Unit tests covering framing, slicing, T310 push flags, ANC masks, dynamic sound bands, and dual-device parsing.
