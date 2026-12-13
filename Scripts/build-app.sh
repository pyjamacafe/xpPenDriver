#!/usr/bin/env zsh
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "$0")/.." && pwd)"
APP_NAME="DecoMiniDriver"
BUNDLE_ID="com.decominidriver.app"
VERSION="${VERSION:-1.3.2}"
BUILD_NUMBER="${BUILD_NUMBER:-7}"
DIST_DIR="$ROOT_DIR/dist"
APP_DIR="$DIST_DIR/${APP_NAME}.app"
CONTENTS_DIR="$APP_DIR/Contents"
MACOS_DIR="$CONTENTS_DIR/MacOS"
RESOURCES_DIR="$CONTENTS_DIR/Resources"
HELPERS_DIR="$CONTENTS_DIR/Helpers"

echo "==> Building release binaries..."
cd "$ROOT_DIR"
swift build -c release

BIN_DIR="$(swift build -c release --show-bin-path)"
DRIVER_BIN="$BIN_DIR/DecoMiniDriver"
PROBE_BIN="$BIN_DIR/deco-probe"

if [[ ! -x "$DRIVER_BIN" ]]; then
  echo "Error: Built binary not found at $DRIVER_BIN" >&2
  exit 1
fi

echo "==> Assembling ${APP_NAME}.app..."
rm -rf "$APP_DIR"
mkdir -p "$MACOS_DIR" "$RESOURCES_DIR" "$HELPERS_DIR"

cp "$DRIVER_BIN" "$MACOS_DIR/$APP_NAME"
chmod +x "$MACOS_DIR/$APP_NAME"

if [[ -x "$PROBE_BIN" ]]; then
  cp "$PROBE_BIN" "$HELPERS_DIR/deco-probe"
  chmod +x "$HELPERS_DIR/deco-probe"
fi

echo "==> Generating app icon (.icns)..."
ICONSET_DIR="$(mktemp -d)/AppIcon.iconset"
mkdir -p "$ICONSET_DIR"

swift - "$ICONSET_DIR" <<'EOF'
import AppKit

let outDir = CommandLine.arguments[1]
let sizes: [(name: String, px: Int)] = [
    ("icon_16x16.png", 16),
    ("icon_16x16@2x.png", 32),
    ("icon_32x32.png", 32),
    ("icon_32x32@2x.png", 64),
    ("icon_128x128.png", 128),
    ("icon_128x128@2x.png", 256),
    ("icon_256x256.png", 256),
    ("icon_256x256@2x.png", 512),
    ("icon_512x512.png", 512),
    ("icon_512x512@2x.png", 1024),
]

for item in sizes {
    let s = CGFloat(item.px)
    guard let rep = NSBitmapImageRep(
        bitmapDataPlanes: nil,
        pixelsWide: item.px,
        pixelsHigh: item.px,
        bitsPerSample: 8,
        samplesPerPixel: 4,
        hasAlpha: true,
        isPlanar: false,
        colorSpaceName: .deviceRGB,
        bytesPerRow: 0,
        bitsPerPixel: 0
    ) else { continue }

    NSGraphicsContext.saveGraphicsState()
    NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)

    // macOS squircle-like rounded background
    let inset = s * 0.08
    let bgRect = NSRect(x: inset, y: inset, width: s - inset * 2, height: s - inset * 2)
    let bgPath = NSBezierPath(roundedRect: bgRect, xRadius: s * 0.20, yRadius: s * 0.20)
    let grad = NSGradient(
        starting: NSColor(calibratedRed: 0.14, green: 0.16, blue: 0.22, alpha: 1),
        ending: NSColor(calibratedRed: 0.07, green: 0.08, blue: 0.12, alpha: 1)
    )
    grad?.draw(in: bgPath, angle: -60)

    NSColor.white.withAlphaComponent(0.14).setStroke()
    bgPath.lineWidth = max(1, s * 0.012)
    bgPath.stroke()

    // Express key pills along left side of icon
    let keyW = s * 0.08
    let keyX = s * 0.18
    for i in 0..<4 {
        let ky = s * (0.27 + CGFloat(i) * 0.125)
        let kr = NSRect(x: keyX, y: ky, width: keyW, height: s * 0.085)
        let kp = NSBezierPath(roundedRect: kr, xRadius: s * 0.02, yRadius: s * 0.02)
        NSColor.white.withAlphaComponent(i == 2 ? 0.55 : 0.22).setFill()
        kp.fill()
    }

    // Active tablet drawing surface
    let padRect = NSRect(x: s * 0.31, y: s * 0.23, width: s * 0.51, height: s * 0.54)
    let padPath = NSBezierPath(roundedRect: padRect, xRadius: s * 0.05, yRadius: s * 0.05)
    NSColor.white.withAlphaComponent(0.08).setFill()
    padPath.fill()
    NSColor.white.withAlphaComponent(0.20).setStroke()
    padPath.lineWidth = max(1, s * 0.01)
    padPath.stroke()

    // Smooth expressive ink wave stroke
    let wave = NSBezierPath()
    wave.move(to: NSPoint(x: s * 0.38, y: s * 0.35))
    wave.curve(
        to: NSPoint(x: s * 0.66, y: s * 0.57),
        controlPoint1: NSPoint(x: s * 0.45, y: s * 0.60),
        controlPoint2: NSPoint(x: s * 0.56, y: s * 0.34)
    )
    wave.lineCapStyle = .round
    wave.lineWidth = max(2, s * 0.055)
    NSColor(calibratedRed: 0.24, green: 0.68, blue: 1.0, alpha: 1).setStroke()
    wave.stroke()

    // Diagonal stylus silhouette
    let stylus = NSBezierPath()
    stylus.move(to: NSPoint(x: s * 0.64, y: s * 0.55))
    stylus.line(to: NSPoint(x: s * 0.85, y: s * 0.81))
    stylus.lineCapStyle = .round
    stylus.lineWidth = max(2, s * 0.068)
    NSColor.white.setStroke()
    stylus.stroke()

    let nib = NSBezierPath(ovalIn: NSRect(x: s * 0.61, y: s * 0.52, width: s * 0.06, height: s * 0.06))
    NSColor(calibratedRed: 0.25, green: 0.90, blue: 0.62, alpha: 1).setFill()
    nib.fill()

    NSGraphicsContext.restoreGraphicsState()

    if let data = rep.representation(using: .png, properties: [:]) {
        let url = URL(fileURLWithPath: outDir).appendingPathComponent(item.name)
        try? data.write(to: url)
    }
}
EOF

if command -v iconutil >/dev/null 2>&1; then
  iconutil -c icns "$ICONSET_DIR" -o "$RESOURCES_DIR/AppIcon.icns" || true
fi
rm -rf "$(dirname "$ICONSET_DIR")"

cat > "$CONTENTS_DIR/Info.plist" <<EOF
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
    <key>CFBundleDevelopmentRegion</key>
    <string>en</string>
    <key>CFBundleDisplayName</key>
    <string>${APP_NAME}</string>
    <key>CFBundleExecutable</key>
    <string>${APP_NAME}</string>
    <key>CFBundleIconFile</key>
    <string>AppIcon</string>
    <key>CFBundleIdentifier</key>
    <string>${BUNDLE_ID}</string>
    <key>CFBundleInfoDictionaryVersion</key>
    <string>6.0</string>
    <key>CFBundleName</key>
    <string>${APP_NAME}</string>
    <key>CFBundlePackageType</key>
    <string>APPL</string>
    <key>CFBundleShortVersionString</key>
    <string>${VERSION}</string>
    <key>CFBundleVersion</key>
    <string>${BUILD_NUMBER}</string>
    <key>LSMinimumSystemVersion</key>
    <string>14.0</string>
    <key>LSUIElement</key>
    <true/>
    <key>NSHighResolutionCapable</key>
    <true/>
    <key>NSBluetoothAlwaysUsageDescription</key>
    <string>DecoMiniDriver reads the battery level of connected Bluetooth XP-Pen Deco tablets via the standard BLE Battery Service.</string>
    <key>NSInputMonitoringUsageDescription</key>
    <string>DecoMiniDriver reads raw USB and Bluetooth HID pen and express key reports from your XP-Pen Deco tablet.</string>
</dict>
</plist>
EOF

SIGN_IDENTITY="${SIGN_IDENTITY:--}"
echo "==> Code signing ${APP_NAME}.app (identity: ${SIGN_IDENTITY})..."
if [[ -x "$HELPERS_DIR/deco-probe" ]]; then
  codesign --force --sign "$SIGN_IDENTITY" --identifier "${BUNDLE_ID}.probe" "$HELPERS_DIR/deco-probe"
fi
codesign --force --sign "$SIGN_IDENTITY" --identifier "$BUNDLE_ID" "$APP_DIR"

echo "==> Done: $APP_DIR"
echo "    Launch with: open \"$APP_DIR\""
echo "    Or open directly to Settings: open \"$APP_DIR\" --args --open-settings"
