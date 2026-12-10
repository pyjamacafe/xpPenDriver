import SwiftUI
import AppKit
import DecoMiniCore

/// Interactive draggable and resizable normalized rectangle editor (`[0, 1] x [0, 1]`).
struct AreaEditorCanvas: View {
    @Binding var rect: NormalizedRect
    /// Optional dashed inner rectangle (e.g. effective aspect-ratio-locked sub-area).
    var effectiveRect: NormalizedRect? = nil
    /// Aspect ratio (`width / height`) of the editable surface.
    var surfaceAspect: Double
    /// Optional live normalized cursor position `[0, 1] x [0, 1]`.
    var liveCursor: (x: Double, y: Double, tipDown: Bool)? = nil
    /// Optional background labels for sub-regions (used by multi-monitor preview).
    var monitorFrames: [(label: String, rect: NormalizedRect, isPrimary: Bool)] = []
    /// Edge where the physical express keys sit (for tablet canvas).
    var expressKeyEdge: ExpressKeyEdge? = nil
    var activeExpressMask: UInt32 = 0
    var accentColor: Color = .accentColor
    var footerCaption: String = ""

    enum ExpressKeyEdge {
        case left, top, right, bottom
    }

    private enum DragMode: Equatable {
        case move
        case topLeft, topRight, bottomLeft, bottomRight
        case left, right, top, bottom
    }

    @State private var dragMode: DragMode?
    @State private var hoverMode: DragMode?
    @State private var dragStartRect: NormalizedRect?

    var body: some View {
        VStack(spacing: 6) {
            GeometryReader { outer in
                let pad: CGFloat = 12
                let bezelThickness: CGFloat = expressKeyEdge != nil ? 18 : 0
                let availW = max(outer.size.width - pad * 2, 40)
                let availH = max(outer.size.height - pad * 2, 40)

                let totalAspect: CGFloat = {
                    let base = max(CGFloat(surfaceAspect), 0.25)
                    switch expressKeyEdge {
                    case .left, .right:
                        return base * 1.12
                    case .top, .bottom:
                        return base / 1.12
                    case nil:
                        return base
                    }
                }()

                let fittedTotal: CGSize = {
                    if availW / availH > totalAspect {
                        return CGSize(width: availH * totalAspect, height: availH)
                    } else {
                        return CGSize(width: availW, height: availW / totalAspect)
                    }
                }()

                let surfaceSize: CGSize = {
                    switch expressKeyEdge {
                    case .left, .right:
                        return CGSize(width: max(fittedTotal.width - bezelThickness, 30), height: fittedTotal.height)
                    case .top, .bottom:
                        return CGSize(width: fittedTotal.width, height: max(fittedTotal.height - bezelThickness, 30))
                    case nil:
                        return fittedTotal
                    }
                }()

                ZStack {
                    RoundedRectangle(cornerRadius: 10, style: .continuous)
                        .fill(Color(nsColor: .textBackgroundColor).opacity(0.65))
                        .overlay(
                            RoundedRectangle(cornerRadius: 10, style: .continuous)
                                .strokeBorder(Color.primary.opacity(0.10), lineWidth: 1)
                        )

                    tabletOrDisplayContainer(surfaceSize: surfaceSize, bezelThickness: bezelThickness)
                }
            }
            .frame(height: 196)

            if !footerCaption.isEmpty {
                Text(footerCaption)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .monospacedDigit()
            }
        }
    }

    @ViewBuilder
    private func tabletOrDisplayContainer(surfaceSize: CGSize, bezelThickness: CGFloat) -> some View {
        let surface = editableSurface(size: surfaceSize)
        switch expressKeyEdge {
        case .left:
            HStack(spacing: 4) {
                keyStrip(vertical: true, length: surfaceSize.height, thickness: bezelThickness - 4, reversed: false)
                surface
            }
            .padding(6)
            .background(RoundedRectangle(cornerRadius: 8).fill(Color.primary.opacity(0.06)))
        case .right:
            HStack(spacing: 4) {
                surface
                keyStrip(vertical: true, length: surfaceSize.height, thickness: bezelThickness - 4, reversed: true)
            }
            .padding(6)
            .background(RoundedRectangle(cornerRadius: 8).fill(Color.primary.opacity(0.06)))
        case .top:
            VStack(spacing: 4) {
                keyStrip(vertical: false, length: surfaceSize.width, thickness: bezelThickness - 4, reversed: true)
                surface
            }
            .padding(6)
            .background(RoundedRectangle(cornerRadius: 8).fill(Color.primary.opacity(0.06)))
        case .bottom:
            VStack(spacing: 4) {
                surface
                keyStrip(vertical: false, length: surfaceSize.width, thickness: bezelThickness - 4, reversed: false)
            }
            .padding(6)
            .background(RoundedRectangle(cornerRadius: 8).fill(Color.primary.opacity(0.06)))
        case nil:
            surface
        }
    }

    private func keyStrip(vertical: Bool, length: CGFloat, thickness: CGFloat, reversed: Bool) -> some View {
        let indices = reversed ? Array((0..<8).reversed()) : Array(0..<8)
        return Group {
            if vertical {
                VStack(spacing: 2) {
                    ForEach(indices, id: \.self) { idx in
                        keyDot(index: idx)
                        if idx == (reversed ? 4 : 3) {
                            Spacer().frame(height: 4)
                        }
                    }
                }
                .frame(width: thickness, height: length)
            } else {
                HStack(spacing: 2) {
                    ForEach(indices, id: \.self) { idx in
                        keyDot(index: idx)
                        if idx == (reversed ? 4 : 3) {
                            Spacer().frame(width: 4)
                        }
                    }
                }
                .frame(width: length, height: thickness)
            }
        }
    }

    private func keyDot(index: Int) -> some View {
        let pressed = (activeExpressMask & (UInt32(1) << index)) != 0
        return RoundedRectangle(cornerRadius: 2)
            .fill(pressed ? accentColor : Color.secondary.opacity(0.32))
    }

    private func editableSurface(size: CGSize) -> some View {
        // Reserve 5pt margin inside the interactive canvas so corner handles never clip at 0%/100%.
        let inset: CGFloat = 5
        let plotW = max(size.width - inset * 2, 20)
        let plotH = max(size.height - inset * 2, 20)
        let plotOrigin = CGPoint(x: inset, y: inset)
        let plotRect = CGRect(origin: plotOrigin, size: CGSize(width: plotW, height: plotH))

        let sel = rect.clamped()
        let selFrame = CGRect(
            x: plotRect.minX + CGFloat(sel.x) * plotRect.width,
            y: plotRect.minY + CGFloat(sel.y) * plotRect.height,
            width: CGFloat(sel.width) * plotRect.width,
            height: CGFloat(sel.height) * plotRect.height
        )
        let activeMode = dragMode ?? hoverMode

        return ZStack(alignment: .topLeading) {
            Canvas { ctx, _ in
                let bg = Path(roundedRect: plotRect, cornerRadius: 4)
                ctx.fill(bg, with: .color(Color.primary.opacity(0.04)))

                // Draw monitor frames + labels if displaying multi-monitor combined space.
                for mon in monitorFrames {
                    let mr = CGRect(
                        x: plotRect.minX + CGFloat(mon.rect.x) * plotRect.width + 1,
                        y: plotRect.minY + CGFloat(mon.rect.y) * plotRect.height + 1,
                        width: max(CGFloat(mon.rect.width) * plotRect.width - 2, 2),
                        height: max(CGFloat(mon.rect.height) * plotRect.height - 2, 2)
                    )
                    ctx.fill(Path(roundedRect: mr, cornerRadius: 2), with: .color(Color.primary.opacity(0.05)))
                    ctx.stroke(Path(roundedRect: mr, cornerRadius: 2), with: .color(Color.secondary.opacity(0.45)), lineWidth: 1)

                    if mr.width >= 44 && mr.height >= 24 {
                        let resolved = ctx.resolve(
                            Text(mon.label)
                                .font(.system(size: 9, weight: mon.isPrimary ? .semibold : .regular))
                                .foregroundStyle(.secondary)
                        )
                        ctx.draw(resolved, in: mr.insetBy(dx: 4, dy: 3))
                    }
                }

                // Subtle 4x4 grid lines.
                var grid = Path()
                for i in 1..<4 {
                    let gx = plotRect.minX + plotRect.width * CGFloat(i) / 4.0
                    let gy = plotRect.minY + plotRect.height * CGFloat(i) / 4.0
                    grid.move(to: CGPoint(x: gx, y: plotRect.minY))
                    grid.addLine(to: CGPoint(x: gx, y: plotRect.maxY))
                    grid.move(to: CGPoint(x: plotRect.minX, y: gy))
                    grid.addLine(to: CGPoint(x: plotRect.maxX, y: gy))
                }
                ctx.stroke(grid, with: .color(Color.secondary.opacity(0.14)), lineWidth: 0.5)

                // Outer surface border.
                ctx.stroke(bg, with: .color(Color.secondary.opacity(0.45)), lineWidth: 1)

                // User-configured selection rect.
                let selPath = Path(selFrame)
                ctx.fill(selPath, with: .color(accentColor.opacity(dragMode != nil ? 0.26 : 0.18)))
                ctx.stroke(selPath, with: .color(accentColor), lineWidth: dragMode != nil ? 2.0 : 1.75)

                // Optional effective aspect-locked inner rect.
                if let eff = effectiveRect, eff != sel {
                    let effFrame = CGRect(
                        x: plotRect.minX + CGFloat(eff.x) * plotRect.width,
                        y: plotRect.minY + CGFloat(eff.y) * plotRect.height,
                        width: CGFloat(eff.width) * plotRect.width,
                        height: CGFloat(eff.height) * plotRect.height
                    )
                    let effPath = Path(effFrame)
                    ctx.fill(effPath, with: .color(accentColor.opacity(0.10)))
                    ctx.stroke(
                        effPath,
                        with: .color(Color.orange),
                        style: StrokeStyle(lineWidth: 1.5, dash: [5, 3])
                    )
                }

                // Subtle centered percentage badge inside selection when space allows.
                if selFrame.width >= 58 && selFrame.height >= 26 {
                    let pctText: String
                    if sel.width > 0.995 && sel.height > 0.995 {
                        pctText = "100%"
                    } else {
                        pctText = "\(Int((sel.width * 100).rounded()))% × \(Int((sel.height * 100).rounded()))%"
                    }
                    let label = ctx.resolve(
                        Text(pctText)
                            .font(.system(size: 10, weight: .semibold, design: .rounded).monospacedDigit())
                            .foregroundStyle(accentColor)
                    )
                    ctx.draw(label, at: CGPoint(x: selFrame.midX, y: selFrame.midY), anchor: .center)
                }

                // Corner resize handles (always inside canvas bounds thanks to inset).
                let corners: [(CGPoint, DragMode)] = [
                    (CGPoint(x: selFrame.minX, y: selFrame.minY), .topLeft),
                    (CGPoint(x: selFrame.maxX, y: selFrame.minY), .topRight),
                    (CGPoint(x: selFrame.minX, y: selFrame.maxY), .bottomLeft),
                    (CGPoint(x: selFrame.maxX, y: selFrame.maxY), .bottomRight)
                ]
                for (pt, cornerMode) in corners {
                    let isHighlighted = activeMode == cornerMode
                    let handleSize: CGFloat = isHighlighted ? 9 : 7.5
                    let hr = CGRect(x: pt.x - handleSize / 2, y: pt.y - handleSize / 2, width: handleSize, height: handleSize)
                    ctx.fill(Path(ellipseIn: hr), with: .color(isHighlighted ? accentColor : .white))
                    ctx.stroke(Path(ellipseIn: hr), with: .color(isHighlighted ? .white : accentColor), lineWidth: 1.5)
                }

                // Live pen cursor indicator.
                if let cursor = liveCursor {
                    let cx = plotRect.minX + CGFloat(min(max(cursor.x, 0), 1)) * plotRect.width
                    let cy = plotRect.minY + CGFloat(min(max(cursor.y, 0), 1)) * plotRect.height
                    let r: CGFloat = cursor.tipDown ? 5 : 4
                    let dot = CGRect(x: cx - r, y: cy - r, width: r * 2, height: r * 2)
                    ctx.fill(Path(ellipseIn: dot), with: .color(cursor.tipDown ? .green : .yellow))
                    ctx.stroke(Path(ellipseIn: dot), with: .color(.black.opacity(0.6)), lineWidth: 1)
                }
            }
            .frame(width: size.width, height: size.height)
            .contentShape(Rectangle())
            .onContinuousHover { phase in
                switch phase {
                case .active(let location):
                    let mode = hitTest(point: location, selFrame: selFrame)
                    if hoverMode != mode {
                        hoverMode = mode
                    }
                    if dragMode == nil {
                        cursor(for: mode, isDragging: false).set()
                    }
                case .ended:
                    hoverMode = nil
                    if dragMode == nil {
                        NSCursor.arrow.set()
                    }
                }
            }
            .gesture(
                DragGesture(minimumDistance: 0)
                    .onChanged { value in
                        if dragMode == nil {
                            if let mode = hitTest(point: value.startLocation, selFrame: selFrame) {
                                dragStartRect = rect.clamped()
                                dragMode = mode
                                cursor(for: mode, isDragging: true).set()
                            }
                        }
                        guard let mode = dragMode, let start = dragStartRect else { return }
                        let dx = Double(value.translation.width / max(plotRect.width, 1))
                        let dy = Double(value.translation.height / max(plotRect.height, 1))
                        rect = applyDrag(mode: mode, start: start, dx: dx, dy: dy)
                    }
                    .onEnded { _ in
                        dragMode = nil
                        dragStartRect = nil
                        cursor(for: hoverMode, isDragging: false).set()
                    }
            )
        }
        .frame(width: size.width, height: size.height)
    }

    private func hitTest(point: CGPoint, selFrame: CGRect) -> DragMode? {
        let tol: CGFloat = 12
        let nearLeft = abs(point.x - selFrame.minX) <= tol
        let nearRight = abs(point.x - selFrame.maxX) <= tol
        let nearTop = abs(point.y - selFrame.minY) <= tol
        let nearBottom = abs(point.y - selFrame.maxY) <= tol

        if nearLeft && nearTop { return .topLeft }
        if nearRight && nearTop { return .topRight }
        if nearLeft && nearBottom { return .bottomLeft }
        if nearRight && nearBottom { return .bottomRight }
        if nearLeft && point.y >= selFrame.minY - tol && point.y <= selFrame.maxY + tol { return .left }
        if nearRight && point.y >= selFrame.minY - tol && point.y <= selFrame.maxY + tol { return .right }
        if nearTop && point.x >= selFrame.minX - tol && point.x <= selFrame.maxX + tol { return .top }
        if nearBottom && point.x >= selFrame.minX - tol && point.x <= selFrame.maxX + tol { return .bottom }
        if selFrame.contains(point) { return .move }
        return nil
    }

    private func cursor(for mode: DragMode?, isDragging: Bool) -> NSCursor {
        switch mode {
        case .move:
            return isDragging ? .closedHand : .openHand
        case .left, .right:
            return .resizeLeftRight
        case .top, .bottom:
            return .resizeUpDown
        case .topLeft, .topRight, .bottomLeft, .bottomRight:
            return .crosshair
        case nil:
            return .arrow
        }
    }

    private func applyDrag(mode: DragMode, start: NormalizedRect, dx: Double, dy: Double) -> NormalizedRect {
        let minSize = 0.08
        var x = start.x
        var y = start.y
        var w = start.width
        var h = start.height

        switch mode {
        case .move:
            x = min(max(start.x + dx, 0), 1 - start.width)
            y = min(max(start.y + dy, 0), 1 - start.height)
        case .left:
            let newX = min(max(start.x + dx, 0), start.maxX - minSize)
            w = start.maxX - newX
            x = newX
        case .right:
            w = min(max(start.width + dx, minSize), 1 - start.x)
        case .top:
            let newY = min(max(start.y + dy, 0), start.maxY - minSize)
            h = start.maxY - newY
            y = newY
        case .bottom:
            h = min(max(start.height + dy, minSize), 1 - start.y)
        case .topLeft:
            let newX = min(max(start.x + dx, 0), start.maxX - minSize)
            let newY = min(max(start.y + dy, 0), start.maxY - minSize)
            w = start.maxX - newX
            h = start.maxY - newY
            x = newX
            y = newY
        case .topRight:
            let newY = min(max(start.y + dy, 0), start.maxY - minSize)
            w = min(max(start.width + dx, minSize), 1 - start.x)
            h = start.maxY - newY
            y = newY
        case .bottomLeft:
            let newX = min(max(start.x + dx, 0), start.maxX - minSize)
            w = start.maxX - newX
            h = min(max(start.height + dy, minSize), 1 - start.y)
            x = newX
        case .bottomRight:
            w = min(max(start.width + dx, minSize), 1 - start.x)
            h = min(max(start.height + dy, minSize), 1 - start.y)
        }

        return NormalizedRect(x: x, y: y, width: w, height: h).clamped(minSize: minSize)
    }
}
