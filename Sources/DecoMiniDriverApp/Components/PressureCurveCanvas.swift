import SwiftUI
import AppKit
import DecoMiniCore

/// Interactive cubic Bézier pressure curve editor with draggable control handles and live stylus readout.
struct PressureCurveCanvas: View {
    @Binding var curve: PressureCurveConfig
    var liveInputPressure: Double
    var liveOutputPressure: Double
    var isPenActive: Bool

    private enum ActiveHandle: Equatable {
        case p1, p2
    }

    @State private var dragging: ActiveHandle?
    @State private var hovering: ActiveHandle?

    var body: some View {
        GeometryReader { geo in
            let inset: CGFloat = 22
            let plotRect = CGRect(
                x: inset,
                y: inset,
                width: max(geo.size.width - inset * 2, 40),
                height: max(geo.size.height - inset * 2, 40)
            )

            let low = min(max(curve.tipThreshold, 0), 0.95)
            let high = max(min(curve.maxClamp, 1), low + 0.01)

            let toCanvas: (Double, Double) -> CGPoint = { nx, ny in
                CGPoint(
                    x: plotRect.minX + nx * plotRect.width,
                    y: plotRect.maxY - ny * plotRect.height
                )
            }

            let handleToCanvas: (CurvePoint) -> CGPoint = { cp in
                let mappedX = low + cp.x * (high - low)
                return toCanvas(mappedX, cp.y)
            }

            let p0Pt = toCanvas(low, 0)
            let p3Pt = toCanvas(high, 1)
            let p1Pt = handleToCanvas(curve.controlPoint1)
            let p2Pt = handleToCanvas(curve.controlPoint2)

            Canvas { ctx, sz in
                // Background card.
                let outer = Path(roundedRect: CGRect(origin: .zero, size: sz), cornerRadius: 10)
                ctx.fill(outer, with: .color(Color(nsColor: .textBackgroundColor).opacity(0.75)))
                ctx.stroke(outer, with: .color(Color.primary.opacity(0.10)), lineWidth: 1)

                // Shaded deadzone and saturation bands.
                if low > 0.005 {
                    let dz = CGRect(x: plotRect.minX, y: plotRect.minY, width: plotRect.width * low, height: plotRect.height)
                    ctx.fill(Path(dz), with: .color(Color.orange.opacity(0.10)))
                    var line = Path()
                    line.move(to: CGPoint(x: dz.maxX, y: plotRect.minY))
                    line.addLine(to: CGPoint(x: dz.maxX, y: plotRect.maxY))
                    ctx.stroke(line, with: .color(Color.orange.opacity(0.45)), style: StrokeStyle(lineWidth: 1, dash: [3, 3]))
                }
                if high < 0.995 {
                    let satX = plotRect.minX + plotRect.width * high
                    let sat = CGRect(x: satX, y: plotRect.minY, width: plotRect.maxX - satX, height: plotRect.height)
                    ctx.fill(Path(sat), with: .color(Color.purple.opacity(0.10)))
                    var line = Path()
                    line.move(to: CGPoint(x: satX, y: plotRect.minY))
                    line.addLine(to: CGPoint(x: satX, y: plotRect.maxY))
                    ctx.stroke(line, with: .color(Color.purple.opacity(0.45)), style: StrokeStyle(lineWidth: 1, dash: [3, 3]))
                }

                // 4x4 grid.
                var grid = Path()
                for i in 0...4 {
                    let f = CGFloat(i) / 4.0
                    let gx = plotRect.minX + plotRect.width * f
                    let gy = plotRect.minY + plotRect.height * f
                    grid.move(to: CGPoint(x: gx, y: plotRect.minY))
                    grid.addLine(to: CGPoint(x: gx, y: plotRect.maxY))
                    grid.move(to: CGPoint(x: plotRect.minX, y: gy))
                    grid.addLine(to: CGPoint(x: plotRect.maxX, y: gy))
                }
                ctx.stroke(grid, with: .color(Color.secondary.opacity(0.18)), lineWidth: 0.75)

                // Reference linear diagonal.
                var diag = Path()
                diag.move(to: toCanvas(0, 0))
                diag.addLine(to: toCanvas(1, 1))
                ctx.stroke(diag, with: .color(Color.secondary.opacity(0.32)), style: StrokeStyle(lineWidth: 1, dash: [4, 4]))

                // Effective sampled curve + soft gradient fill underneath.
                let samples = curve.samplePoints(count: 80)
                var curvePath = Path()
                if let first = samples.first {
                    curvePath.move(to: toCanvas(first.x, first.y))
                    for pt in samples.dropFirst() {
                        curvePath.addLine(to: toCanvas(pt.x, pt.y))
                    }
                }
                var fillPath = curvePath
                fillPath.addLine(to: toCanvas(1, 0))
                fillPath.addLine(to: toCanvas(0, 0))
                fillPath.closeSubpath()
                ctx.fill(
                    fillPath,
                    with: .linearGradient(
                        Gradient(colors: [Color.accentColor.opacity(0.24), Color.accentColor.opacity(0.02)]),
                        startPoint: CGPoint(x: plotRect.midX, y: plotRect.minY),
                        endPoint: CGPoint(x: plotRect.midX, y: plotRect.maxY)
                    )
                )
                ctx.stroke(curvePath, with: .color(.accentColor), style: StrokeStyle(lineWidth: 2.5, lineCap: .round, lineJoin: .round))

                // Bézier tangent stems.
                var stems = Path()
                stems.move(to: p0Pt)
                stems.addLine(to: p1Pt)
                stems.move(to: p3Pt)
                stems.addLine(to: p2Pt)
                ctx.stroke(stems, with: .color(Color.secondary.opacity(0.55)), lineWidth: 1.2)

                // Draggable control points.
                let handles: [(CGPoint, ActiveHandle)] = [(p1Pt, .p1), (p2Pt, .p2)]
                for (pt, id) in handles {
                    let isDragging = dragging == id
                    let isHovering = hovering == id
                    let r: CGFloat = isDragging ? 8.5 : (isHovering ? 7.5 : 6.5)
                    if isDragging || isHovering {
                        let glow = CGRect(x: pt.x - (r + 4), y: pt.y - (r + 4), width: (r + 4) * 2, height: (r + 4) * 2)
                        ctx.fill(Path(ellipseIn: glow), with: .color(Color.accentColor.opacity(0.18)))
                    }
                    let circle = CGRect(x: pt.x - r, y: pt.y - r, width: r * 2, height: r * 2)
                    ctx.fill(Path(ellipseIn: circle), with: .color(isDragging ? .accentColor : .white))
                    ctx.stroke(Path(ellipseIn: circle), with: .color(.accentColor), lineWidth: 2)
                }

                // Live stylus pressure crosshairs & glowing dot.
                if isPenActive && liveInputPressure > 0.0005 {
                    let lp = toCanvas(min(max(liveInputPressure, 0), 1), min(max(liveOutputPressure, 0), 1))
                    var cross = Path()
                    cross.move(to: CGPoint(x: lp.x, y: plotRect.maxY))
                    cross.addLine(to: lp)
                    cross.addLine(to: CGPoint(x: plotRect.minX, y: lp.y))
                    ctx.stroke(cross, with: .color(Color.green.opacity(0.7)), style: StrokeStyle(lineWidth: 1, dash: [3, 2]))

                    let halo = CGRect(x: lp.x - 9, y: lp.y - 9, width: 18, height: 18)
                    ctx.fill(Path(ellipseIn: halo), with: .color(Color.green.opacity(0.25)))
                    let dot = CGRect(x: lp.x - 4.5, y: lp.y - 4.5, width: 9, height: 9)
                    ctx.fill(Path(ellipseIn: dot), with: .color(.green))
                    ctx.stroke(Path(ellipseIn: dot), with: .color(.white), lineWidth: 1.5)
                }
            }
            .contentShape(Rectangle())
            .onContinuousHover { phase in
                switch phase {
                case .active(let location):
                    let d1 = hypot(location.x - p1Pt.x, location.y - p1Pt.y)
                    let d2 = hypot(location.x - p2Pt.x, location.y - p2Pt.y)
                    let next: ActiveHandle?
                    if d1 <= d2 && d1 < 22 {
                        next = .p1
                    } else if d2 < 22 {
                        next = .p2
                    } else {
                        next = nil
                    }
                    if hovering != next { hovering = next }
                    if dragging == nil {
                        (next != nil ? NSCursor.openHand : NSCursor.arrow).set()
                    }
                case .ended:
                    hovering = nil
                    if dragging == nil { NSCursor.arrow.set() }
                }
            }
            .gesture(
                DragGesture(minimumDistance: 0)
                    .onChanged { value in
                        if dragging == nil {
                            let d1 = hypot(value.startLocation.x - p1Pt.x, value.startLocation.y - p1Pt.y)
                            let d2 = hypot(value.startLocation.x - p2Pt.x, value.startLocation.y - p2Pt.y)
                            if d1 <= d2 && d1 < 44 {
                                dragging = .p1
                                NSCursor.closedHand.set()
                            } else if d2 < 44 {
                                dragging = .p2
                                NSCursor.closedHand.set()
                            }
                        }
                        guard let handle = dragging else { return }
                        let rawNX = Double((value.location.x - plotRect.minX) / plotRect.width)
                        let rawNY = Double((plotRect.maxY - value.location.y) / plotRect.height)
                        let localX = min(max((rawNX - low) / max(high - low, 0.01), 0.0), 1.0)
                        let localY = min(max(rawNY, 0.0), 1.0)
                        let pt = CurvePoint(x: localX, y: localY)
                        if handle == .p1 {
                            curve.controlPoint1 = pt
                        } else {
                            curve.controlPoint2 = pt
                        }
                    }
                    .onEnded { _ in
                        dragging = nil
                        (hovering != nil ? NSCursor.openHand : NSCursor.arrow).set()
                    }
            )
            .overlay(alignment: .topTrailing) {
                if let active = dragging {
                    let cp = active == .p1 ? curve.controlPoint1 : curve.controlPoint2
                    Text(String(format: "%@ (%.0f%%, %.0f%%)", active == .p1 ? "Handle 1" : "Handle 2", cp.x * 100, cp.y * 100))
                        .font(.caption2.monospacedDigit().weight(.medium))
                        .padding(.horizontal, 6)
                        .padding(.vertical, 2)
                        .background(Capsule().fill(.regularMaterial))
                        .overlay(Capsule().strokeBorder(Color.accentColor.opacity(0.4), lineWidth: 0.75))
                        .padding(.top, 6)
                        .padding(.trailing, 8)
                }
            }
            .overlay(alignment: .bottomLeading) {
                HStack(spacing: 8) {
                    if low > 0.005 {
                        Label("Deadzone", systemImage: "circle.fill")
                            .font(.system(size: 9.5))
                            .foregroundStyle(.orange)
                    }
                    if high < 0.995 {
                        Label("Clamp", systemImage: "circle.fill")
                            .font(.system(size: 9.5))
                            .foregroundStyle(.purple)
                    }
                }
                .padding(.leading, 22)
                .padding(.bottom, 4)
            }
            .overlay(alignment: .bottomTrailing) {
                Text("Input →")
                    .font(.caption2)
                    .foregroundStyle(.secondary)
                    .padding(.trailing, 22)
                    .padding(.bottom, 4)
            }
            .overlay(alignment: .topLeading) {
                Text("↑ Output")
                    .font(.caption2)
                    .foregroundStyle(.secondary)
                    .padding(.leading, 22)
                    .padding(.top, 4)
            }
        }
        .frame(height: 228)
    }
}
