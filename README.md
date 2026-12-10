# DecoMiniDriver

A lightweight, zero-dependency native macOS userspace driver written from scratch in Swift for the wired **XP-Pen Deco mini7 V2** (`0x28BD:0x0948`, 16,384 pressure levels) and original **XP-Pen Deco mini7** (`0x28BD:0x0928`, 8,192 pressure levels).

## Features

- **Native IOKit HID transport** (`IOHIDManager` / `IOHIDDevice`) running on a dedicated high-priority `CFRunLoop` thread with automatic USB hotplug and sleep/wake re-initialization (`02 B0 04`).
- **Full CoreGraphics (`CGEvent`) tablet event injection**: absolute & relative cursor tracking, double-click detection, proximity enter/leave, pen pressure (`0.0–1.0`), ±60° tilt X/Y, hardware & virtual eraser switching, modifier preservation, and reference-counted shortcut release (prevents stuck keys on unplug/pause/quit).
- **Menu bar popover UI** (optionally hideable for headless background use) with quick enable/pause toggle, **Monitor-Only (Dry Run)** mode, profile selector, active display picker, conflict banner, update banner, and live pressure/key indicator.
- **Built-in GitHub Releases auto-updater** with streaming incremental SHA-256 verification against `SHA256SUMS.txt`, atomic `ditto`-based bundle replacement, Gatekeeper quarantine cleanup, and targeted post-update macOS TCC permission resets.
- **Settings window** with 6 tabs:
  - **Overview**: device telemetry, privacy permissions checklist (with targeted TCC reset & relaunch), software updates, conflicting driver detector, hideable menu bar icon, config import/export, Launch at Login.
  - **Area & Mapping**: interactive draggable/resizable screen & tablet area canvases, multi-monitor layout preview, 0°/90°/180°/270° rotation, aspect-ratio lock, exact mm inputs, relative mode, precision mode, and **1-Euro adaptive smoothing**.
  - **Pen & Pressure**: draggable cubic Bézier pressure curve with live stylus pressure readout dot, presets, deadzone & max-clamp sliders, tilt invert toggles, hover-click vs click-and-tap barrel buttons, and pan/drag-to-scroll.
  - **Express Keys**: interactive Deco mini7 diagram with live highlighting for K1–K8, native keystroke shortcut recorder, modifier-only holds (`⇧`, `⌥`, `⌘`, `⌃`), mouse buttons, scroll steps, eraser toggle/hold, precision hold, and display switching.
  - **Profiles**: multiple named profiles with automatic switching based on frontmost macOS app bundle ID.
  - **Diagnostics & Test Pad**: live decoded telemetry, polar tilt reticle, dual-mode pressure sketch test canvas (Direct HID + macOS `NSEvent`), and raw 12-byte HID hex packet logger.
- **Human-readable JSON configuration** at `~/Library/Application Support/DecoMiniDriver/config.json` with automatic live reload when edited externally.
- **CLI probe utility** (`deco-probe`) to list XP-Pen HID interfaces and dump live hex packets in the terminal.

## Install (macOS)

### Quick Install One-Liner (Recommended)

Downloads the latest macOS release from GitHub, extracts with `ditto`, removes Gatekeeper quarantine, fixes permissions, and clears stale ad-hoc TCC entries:

```zsh
(
  set -euo pipefail
  TMP="$(mktemp -d)"
  trap 'rm -rf "$TMP"' EXIT
  URL="$(curl -fsSL https://api.github.com/repos/pyjamacafe/xpPenDriver/releases/latest \
    | sed -n 's/.*"browser_download_url": "\([^"]*-macOS-arm64\.zip\)".*/\1/p' | head -n 1)"
  test -n "$URL"
  curl -fL "$URL" -o "$TMP/app.zip"
  ditto -xk "$TMP/app.zip" "$TMP"
  rm -rf "/Applications/DecoMiniDriver.app"
  mv "$TMP/DecoMiniDriver.app" "/Applications/DecoMiniDriver.app"
  xattr -dr com.apple.quarantine "/Applications/DecoMiniDriver.app"
  chmod -R a+rX "/Applications/DecoMiniDriver.app"
  for svc in Accessibility ListenEvent; do tccutil reset "$svc" "com.decominidriver.app" || true; done
  echo "Installed DecoMiniDriver to /Applications/DecoMiniDriver.app"
)
```

### Manual `.dmg` / `.zip` Install

Download the latest `.dmg` or `.zip` from [GitHub Releases](https://github.com/pyjamacafe/xpPenDriver/releases), copy `DecoMiniDriver.app` into `/Applications`, and clear macOS Gatekeeper quarantine:

```zsh
xattr -dr com.apple.quarantine "/Applications/DecoMiniDriver.app"
```

Once installed, future updates can be checked and applied automatically from **Settings → Overview → Software Updates** (or **DecoMiniDriver → Check for Updates…**).

## Build from Source

```zsh
# Run unit tests
swift test

# Build release DecoMiniDriver.app bundle (ad-hoc signed by default; set SIGN_IDENTITY to use a dev cert)
./Scripts/build-app.sh

# Launch the menu bar app (add --args --open-settings to open Settings immediately)
open dist/DecoMiniDriver.app --args --open-settings
```

To keep macOS permissions stable across launches, copy `dist/DecoMiniDriver.app` to `/Applications/DecoMiniDriver.app` using `ditto` and open it from there.

## macOS Permissions

Grant both permissions to `DecoMiniDriver.app` in **System Settings → Privacy & Security** (buttons are built into the Overview tab):

1. **Input Monitoring** — allows reading raw USB HID reports from the tablet.
2. **Accessibility** — allows posting CoreGraphics pointer, pressure/tilt, and keyboard events.

## Switching from the Official XP-Pen Driver

If `XPPenDriver` is currently running, either turn on **Monitor-Only (Dry Run)** inside DecoMiniDriver to test safely side-by-side, or stop the official LaunchAgent so both drivers don't move the cursor at once:

```zsh
# Temporarily stop official XP-Pen driver
launchctl bootout gui/$(id -u) /Library/LaunchAgents/com.ugee.Pentablet2.0.plist
killall XPPenDriver XPPenTablet 2>/dev/null || true

# Re-enable official XP-Pen driver anytime
launchctl bootstrap gui/$(id -u) /Library/LaunchAgents/com.ugee.Pentablet2.0.plist
```

## CLI Packet Probe

```zsh
swift run deco-probe --list
swift run deco-probe --no-init --seconds 5
```

## Hardware Protocol Summary

Both Deco mini7 models expose a vendor-defined HID interface on Usage Page `0xFF0A`, Usage `0x01` (Report ID `0x02`):

| Model | VID:PID | Physical Area | Logical Max (5080 LPI) | Max Pressure | Input / Output |
| :--- | :--- | :--- | :--- | :--- | :--- |
| Deco mini7 V2 | `0x28BD:0x0948` | `177.975 × 111.095 mm` | `35595 × 22219` | `16383` (14-bit) | 12 B / 20 B |
| Deco mini7 | `0x28BD:0x0928` | `177.8 × 111.095 mm` | `35560 × 22219` | `8191` (13-bit) | 12 B / 10–32 B |

- **Vendor Init Output Report:** `02 B0 04` (zero-padded to `MaxOutputReportSize`).
- **12-byte Pen Input Report:** `[0x02, status, xLo, xHi, yLo, yHi, pLo, pHi, tiltX(i8), tiltY(i8), xOverflow, yOverflow]`
- **Status byte (`byte[1]`):** `0xC0`/`0x80` out of range · `0xB0–0xBF` init/command echo (Deco mini7 V2 responds with `02 B1 04 ...`) · `0xF2`/`0xF8` idle · `0xF0`/`0xF1` aux express keys (`byte[2]` bits 0–7 = K1–K8) · `0xA0–0xAF` pen flags (bit 0 tip, bit 1 B1, bit 2 B2, bit 3 eraser, bit 5 in range).
