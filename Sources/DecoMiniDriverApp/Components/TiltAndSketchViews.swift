import SwiftUI
import AppKit
import DecoMiniCore

/// Polar vector visualizer for live pen tilt (`-60°..+60°` X/Y).
struct TiltReticleView: View {
    let rawTiltX: Int8
    let rawTiltY: Int8
    let effectiveTiltX: Double
    let effectiveTiltY: Double
    let inRange: Bool

    var body: some View {
        VStack(spacing: 4) {
            Canvas { ctx, sz in
                let center = CGPoint(x: sz.width / 2, y: sz.height / 2)
                let radius = min(sz.width, sz.height) / 2 - 6

                for frac in [1.0, 0.5] {
                    let r = radius * frac
                    let circle = CGRect(x: center.x - r, y: center.y - r, width: r * 2, height: r * 2)
                    ctx.stroke(Path(ellipseIn: circle), with: .color(Color.secondary.opacity(0.28)), lineWidth: 1)
                }

                var axes = Path()
                axes.move(to: CGPoint(x: center.x - radius, y: center.y))
                axes.addLine(to: CGPoint(x: center.x + radius, y: center.y))
                axes.move(to: CGPoint(x: center.x, y: center.y - radius))
                axes.addLine(to: CGPoint(x: center.x, y: center.y + radius))
                ctx.stroke(axes, with: .color(Color.secondary.opacity(0.2)), lineWidth: 0.75)

                if inRange {
                    // Cocoa effective tilt: +X right, +Y up on screen.
                    let vx = min(max(effectiveTiltX, -1), 1) * radius
                    let vy = -min(max(effectiveTiltY, -1), 1) * radius
                    let tip = CGPoint(x: center.x + vx, y: center.y + vy)

                    var ray = Path()
                    ray.move(to: center)
                    ray.addLine(to: tip)
                    ctx.stroke(ray, with: .color(.accentColor), style: StrokeStyle(lineWidth: 2, lineCap: .round))

                    let dot = CGRect(x: tip.x - 4.5, y: tip.y - 4.5, width: 9, height: 9)
                    ctx.fill(Path(ellipseIn: dot), with: .color(.accentColor))
                    ctx.stroke(Path(ellipseIn: dot), with: .color(.white), lineWidth: 1)
                } else {
                    let dot = CGRect(x: center.x - 3, y: center.y - 3, width: 6, height: 6)
                    ctx.fill(Path(ellipseIn: dot), with: .color(.secondary.opacity(0.5)))
                }
            }
            .frame(width: 92, height: 92)

            Text("Raw \(rawTiltX)°, \(rawTiltY)°")
                .font(.caption2)
                .foregroundStyle(.secondary)
                .monospacedDigit()
        }
    }
}

/// Interactive pressure- & tilt-sensitive sketch pad supporting BOTH:
/// 1. Direct HID driver telemetry (works even in Monitor-Only / Dry Run mode!), and
/// 2. Standard macOS `NSEvent` tablet streams (verifies `CGEvent` pressure/tilt injection end-to-end).
struct SketchTestCanvas: View {
    enum InputSource: String, CaseIterable, Identifiable {
        case directHID = "Direct HID Telemetry"
        case macOSEvents = "macOS NSEvent (Injected)"
        var id: String { rawValue }
    }

    struct StrokeSample {
        let point: CGPoint
        let pressure: Double
        let isEraser: Bool
    }

    let telemetry: LiveTelemetrySnapshot
    @State private var source: InputSource = .directHID
    @State private var strokes: [[StrokeSample]] = []
    @State private var activeDirectStroke: [StrokeSample] = []
    @State private var wasDirectTipDown = false
    @State private var maxBrushWidth: Double = 18
    @State private var inkColor: Color = .accentColor
    @State private var lastNSEventPressure: Double = 0
    @State private var lastNSEventTilt: CGPoint = .zero
    @State private var lastNSEventIsTablet: Bool = false

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 10) {
                Picker("Source", selection: $source) {
                    ForEach(InputSource.allCases) { s in
                        Text(s.rawValue).tag(s)
                    }
                }
                .pickerStyle(.segmented)
                .labelsHidden()
                .frame(maxWidth: 340)

                Spacer()

                ColorPicker("Ink color", selection: $inkColor, supportsOpacity: false)
                    .labelsHidden()
                    .help("Ink color")

                HStack(spacing: 4) {
                    Text("Size")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    Slider(value: $maxBrushWidth, in: 4...36)
                        .frame(width: 78)
                    Text("\(Int(maxBrushWidth.rounded()))")
                        .font(.caption2.monospacedDigit())
                        .foregroundStyle(.secondary)
                        .frame(width: 20, alignment: .trailing)
                }

                Button("Undo") {
                    if !strokes.isEmpty {
                        strokes.removeLast()
                    }
                }
                .controlSize(.small)
                .disabled(strokes.isEmpty)

                Button("Clear") {
                    strokes.removeAll()
                    activeDirectStroke.removeAll()
                }
                .controlSize(.small)
                .disabled(strokes.isEmpty && activeDirectStroke.isEmpty)
            }

            GeometryReader { geo in
                ZStack {
                    RoundedRectangle(cornerRadius: 10, style: .continuous)
                        .fill(Color(nsColor: .textBackgroundColor))
                        .overlay(
                            RoundedRectangle(cornerRadius: 10, style: .continuous)
                                .strokeBorder(Color.secondary.opacity(0.25), lineWidth: 1)
                        )

                    Canvas { ctx, sz in
                        let all = activeDirectStroke.isEmpty ? strokes : (strokes + [activeDirectStroke])
                        for stroke in all {
                            guard stroke.count >= 2 else {
                                if let only = stroke.first {
                                    let r = max(1.0, only.pressure * maxBrushWidth * 0.5)
                                    let rect = CGRect(x: only.point.x - r, y: only.point.y - r, width: r * 2, height: r * 2)
                                    ctx.fill(Path(ellipseIn: rect), with: .color(only.isEraser ? Color(nsColor: .textBackgroundColor) : inkColor))
                                }
                                continue
                            }
                            for i in 1..<stroke.count {
                                let a = stroke[i - 1]
                                let b = stroke[i]
                                let p = 0.5 * (a.pressure + b.pressure)
                                let width = max(1.0, p * maxBrushWidth)
                                var seg = Path()
                                seg.move(to: a.point)
                                seg.addLine(to: b.point)
                                let color: Color = b.isEraser ? Color(nsColor: .textBackgroundColor) : inkColor
                                ctx.stroke(seg, with: .color(color), style: StrokeStyle(lineWidth: width, lineCap: .round, lineJoin: .round))
                            }
                        }

                        if source == .directHID && telemetry.inRange {
                            let pt = CGPoint(x: telemetry.normalizedX * sz.width, y: telemetry.normalizedY * sz.height)
                            let r = max(3.0, (telemetry.tipDown ? telemetry.curvedPressure : 0.2) * maxBrushWidth * 0.5)
                            let ring = CGRect(x: pt.x - r, y: pt.y - r, width: r * 2, height: r * 2)
                            ctx.stroke(Path(ellipseIn: ring), with: .color(telemetry.effectiveEraser ? .pink : .secondary), lineWidth: 1.2)
                        }
                    }
                    .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))

                    if source == .macOSEvents {
                        TabletNSEventOverlay { kind, point, pressure, tilt, isEraser, isTablet in
                            lastNSEventPressure = pressure
                            lastNSEventTilt = tilt
                            lastNSEventIsTablet = isTablet
                            switch kind {
                            case .down:
                                strokes.append([StrokeSample(point: point, pressure: pressure, isEraser: isEraser)])
                            case .dragged:
                                if strokes.isEmpty {
                                    strokes.append([StrokeSample(point: point, pressure: pressure, isEraser: isEraser)])
                                } else {
                                    strokes[strokes.count - 1].append(StrokeSample(point: point, pressure: pressure, isEraser: isEraser))
                                }
                            case .up:
                                break
                            }
                        }
                    }

                    if strokes.isEmpty && activeDirectStroke.isEmpty {
                        Text(source == .directHID
                             ? "Draw anywhere on your tablet — renders directly from live HID reports (even in Monitor-Only mode)"
                             : "Draw inside this box to verify injected macOS NSEvent pressure & tilt metadata")
                            .font(.caption)
                            .foregroundStyle(.tertiary)
                            .multilineTextAlignment(.center)
                            .padding(24)
                            .allowsHitTesting(false)
                    }
                }
                .onChange(of: telemetry.totalPackets) { _, _ in
                    guard source == .directHID else { return }
                    let pt = CGPoint(
                        x: min(max(telemetry.normalizedX, 0), 1) * geo.size.width,
                        y: min(max(telemetry.normalizedY, 0), 1) * geo.size.height
                    )
                    if telemetry.tipDown && telemetry.inRange {
                        let sample = StrokeSample(
                            point: pt,
                            pressure: max(telemetry.curvedPressure, 0.04),
                            isEraser: telemetry.effectiveEraser
                        )
                        if !wasDirectTipDown {
                            activeDirectStroke = [sample]
                        } else if let last = activeDirectStroke.last,
                                  hypot(last.point.x - pt.x, last.point.y - pt.y) >= 1.2 {
                            activeDirectStroke.append(sample)
                        }
                        wasDirectTipDown = true
                    } else if wasDirectTipDown {
                        if !activeDirectStroke.isEmpty {
                            strokes.append(activeDirectStroke)
                            if strokes.count > 200 {
                                strokes.removeFirst(strokes.count - 200)
                            }
                            activeDirectStroke.removeAll()
                        }
                        wasDirectTipDown = false
                    }
                }
            }
            .frame(height: 190)

            if source == .macOSEvents {
                HStack(spacing: 12) {
                    Label(
                        lastNSEventIsTablet ? "Tablet subtype detected" : "Standard mouse event",
                        systemImage: lastNSEventIsTablet ? "checkmark.seal.fill" : "cursorarrow"
                    )
                    .foregroundStyle(lastNSEventIsTablet ? .green : .secondary)
                    Text(String(format: "NSEvent Pressure: %.1f%%", lastNSEventPressure * 100))
                    Text(String(format: "Tilt: (%.2f, %.2f)", lastNSEventTilt.x, lastNSEventTilt.y))
                }
                .font(.caption)
                .foregroundStyle(.secondary)
                .monospacedDigit()
            }
        }
    }
}

private struct TabletNSEventOverlay: NSViewRepresentable {
    enum Kind { case down, dragged, up }
    let onEvent: (Kind, CGPoint, Double, CGPoint, Bool, Bool) -> Void

    func makeNSView(context: Context) -> TabletCaptureNSView {
        let view = TabletCaptureNSView()
        view.onEvent = onEvent
        return view
    }

    func updateNSView(_ nsView: TabletCaptureNSView, context: Context) {
        nsView.onEvent = onEvent
    }

    final class TabletCaptureNSView: NSView {
        var onEvent: ((Kind, CGPoint, Double, CGPoint, Bool, Bool) -> Void)?
        private var currentPointerIsEraser = false

        override var isFlipped: Bool { true }
        override var acceptsFirstResponder: Bool { true }

        override func tabletProximity(with event: NSEvent) {
            currentPointerIsEraser = event.pointingDeviceType == .eraser
        }

        override func mouseDown(with event: NSEvent) {
            forward(kind: .down, event: event)
        }

        override func mouseDragged(with event: NSEvent) {
            forward(kind: .dragged, event: event)
        }

        override func mouseUp(with event: NSEvent) {
            forward(kind: .up, event: event)
        }

        private func forward(kind: Kind, event: NSEvent) {
            let pt = convert(event.locationInWindow, from: nil)
            let isTablet = event.subtype == .tabletPoint
            let pressure = isTablet ? Double(event.pressure) : 0.6
            let tilt = isTablet ? event.tilt : .zero
            onEvent?(kind, pt, pressure, tilt, currentPointerIsEraser, isTablet)
        }
    }
}
