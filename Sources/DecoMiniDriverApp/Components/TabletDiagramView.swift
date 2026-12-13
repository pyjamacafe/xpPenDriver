import SwiftUI
import DecoMiniCore

/// Interactive visual diagram of the XP-Pen Deco mini7 showing its 8 physical express keys
/// (two groups of four: K1–K4 and K5–K8) with live press highlighting and click-to-select.
struct TabletDiagramView: View {
    var deviceName: String = "Deco mini7"
    let rotation: TabletRotation
    let expressKeys: [ButtonAction]
    let activeMask: UInt32
    let penCursor: (x: Double, y: Double, inRange: Bool, tipDown: Bool)
    @Binding var selectedKeyIndex: Int

    @State private var hoveredKeyIndex: Int?

    var body: some View {
        VStack(spacing: 8) {
            ZStack {
                RoundedRectangle(cornerRadius: 16, style: .continuous)
                    .fill(
                        LinearGradient(
                            colors: [Color(white: 0.17), Color(white: 0.11)],
                            startPoint: .topLeading,
                            endPoint: .bottomTrailing
                        )
                    )
                    .overlay(
                        RoundedRectangle(cornerRadius: 16, style: .continuous)
                            .strokeBorder(Color.white.opacity(0.14), lineWidth: 1)
                    )
                    .shadow(color: .black.opacity(0.22), radius: 8, y: 3)

                Group {
                    switch rotation {
                    case .deg0:
                        HStack(spacing: 12) {
                            verticalKeys(indices: Array(0..<8))
                            drawingPad
                        }
                    case .deg180:
                        HStack(spacing: 12) {
                            drawingPad
                            verticalKeys(indices: Array((0..<8).reversed()))
                        }
                    case .deg90:
                        VStack(spacing: 10) {
                            horizontalKeys(indices: Array((0..<8).reversed()))
                            drawingPad
                        }
                    case .deg270:
                        VStack(spacing: 10) {
                            drawingPad
                            horizontalKeys(indices: Array(0..<8))
                        }
                    }
                }
                .padding(14)
            }
            .frame(maxWidth: rotation.isPortrait ? 330 : 460)
            .frame(height: rotation.isPortrait ? 305 : 246)

            Text("Click any key on the tablet to edit it, or press a physical key on your \(deviceName) to select it live.")
                .font(.caption)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
        }
    }

    private func verticalKeys(indices: [Int]) -> some View {
        VStack(spacing: 5) {
            ForEach(Array(indices.enumerated()), id: \.element) { offset, idx in
                keyCap(index: idx, horizontal: false)
                if offset == 3 {
                    Capsule()
                        .fill(Color.white.opacity(0.18))
                        .frame(width: 24, height: 2)
                        .padding(.vertical, 2)
                }
            }
        }
        .frame(width: 82)
    }

    private func horizontalKeys(indices: [Int]) -> some View {
        HStack(spacing: 4) {
            ForEach(Array(indices.enumerated()), id: \.element) { offset, idx in
                keyCap(index: idx, horizontal: true)
                if offset == 3 {
                    Capsule()
                        .fill(Color.white.opacity(0.18))
                        .frame(width: 2, height: 18)
                        .padding(.horizontal, 1)
                }
            }
        }
        .frame(height: 44)
    }

    private func keyCap(index: Int, horizontal: Bool) -> some View {
        let isPressed = (activeMask & (UInt32(1) << index)) != 0
        let isSelected = selectedKeyIndex == index
        let isHovered = hoveredKeyIndex == index
        let label = index < expressKeys.count ? expressKeys[index].summary : ""

        return Button {
            selectedKeyIndex = index
        } label: {
            Group {
                if horizontal {
                    VStack(spacing: 1) {
                        Text("K\(index + 1)")
                            .font(.system(size: 9, weight: .bold, design: .rounded))
                            .foregroundStyle(isPressed || isSelected ? .white : .white.opacity(0.75))
                        Text(shortLabel(label))
                            .font(.system(size: 8, weight: .medium, design: .rounded))
                            .lineLimit(1)
                            .foregroundStyle(isPressed || isSelected ? .white : .white.opacity(0.92))
                    }
                    .padding(.horizontal, 2)
                } else {
                    HStack(spacing: 4) {
                        Text("K\(index + 1)")
                            .font(.system(size: 10, weight: .bold, design: .rounded))
                            .foregroundStyle(isPressed || isSelected ? .white : .white.opacity(0.72))
                        Spacer(minLength: 0)
                        Text(shortLabel(label))
                            .font(.system(size: 9.5, weight: .medium, design: .rounded))
                            .lineLimit(1)
                            .foregroundStyle(isPressed || isSelected ? .white : .white.opacity(0.92))
                    }
                    .padding(.horizontal, 6)
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(
                RoundedRectangle(cornerRadius: 5, style: .continuous)
                    .fill(
                        isPressed
                            ? Color.green
                            : (isSelected
                                ? Color.accentColor
                                : (isHovered ? Color.white.opacity(0.18) : Color.white.opacity(0.10)))
                    )
            )
            .overlay(
                RoundedRectangle(cornerRadius: 5, style: .continuous)
                    .strokeBorder(
                        isSelected ? Color.white.opacity(0.85) : Color.white.opacity(isHovered ? 0.35 : 0.18),
                        lineWidth: isSelected ? 1.5 : 0.75
                    )
            )
        }
        .buttonStyle(.plain)
        .onHover { hovering in
            hoveredKeyIndex = hovering ? index : (hoveredKeyIndex == index ? nil : hoveredKeyIndex)
        }
        .help("K\(index + 1): \(label)")
    }

    private var drawingPad: some View {
        GeometryReader { geo in
            ZStack {
                RoundedRectangle(cornerRadius: 8, style: .continuous)
                    .fill(Color(white: 0.14))
                    .overlay(
                        RoundedRectangle(cornerRadius: 8, style: .continuous)
                            .strokeBorder(Color.white.opacity(0.12), lineWidth: 1)
                    )

                // Corner registration marks matching real XP-Pen Deco mini7 silkscreen.
                Canvas { ctx, sz in
                    let inset: CGFloat = 14
                    let mark: CGFloat = 8
                    var path = Path()
                    // Top-left
                    path.move(to: CGPoint(x: inset, y: inset + mark))
                    path.addLine(to: CGPoint(x: inset, y: inset))
                    path.addLine(to: CGPoint(x: inset + mark, y: inset))
                    // Top-right
                    path.move(to: CGPoint(x: sz.width - inset - mark, y: inset))
                    path.addLine(to: CGPoint(x: sz.width - inset, y: inset))
                    path.addLine(to: CGPoint(x: sz.width - inset, y: inset + mark))
                    // Bottom-left
                    path.move(to: CGPoint(x: inset, y: sz.height - inset - mark))
                    path.addLine(to: CGPoint(x: inset, y: sz.height - inset))
                    path.addLine(to: CGPoint(x: inset + mark, y: sz.height - inset))
                    // Bottom-right
                    path.move(to: CGPoint(x: sz.width - inset - mark, y: sz.height - inset))
                    path.addLine(to: CGPoint(x: sz.width - inset, y: sz.height - inset))
                    path.addLine(to: CGPoint(x: sz.width - inset, y: sz.height - inset - mark))
                    ctx.stroke(path, with: .color(.white.opacity(0.28)), lineWidth: 1.2)
                }

                VStack(spacing: 2) {
                    Text("XP-PEN")
                        .font(.system(size: 11, weight: .semibold, design: .rounded))
                        .tracking(2.5)
                        .foregroundStyle(.white.opacity(0.20))
                    Text(deviceName)
                        .font(.system(size: 9, weight: .regular, design: .rounded))
                        .foregroundStyle(.white.opacity(0.16))
                }

                if penCursor.inRange {
                    Circle()
                        .fill(penCursor.tipDown ? Color.green : Color.yellow)
                        .frame(width: penCursor.tipDown ? 10 : 8, height: penCursor.tipDown ? 10 : 8)
                        .shadow(color: (penCursor.tipDown ? Color.green : Color.yellow).opacity(0.7), radius: 5)
                        .position(
                            x: min(max(penCursor.x, 0), 1) * geo.size.width,
                            y: min(max(penCursor.y, 0), 1) * geo.size.height
                        )
                }
            }
        }
    }

    private func shortLabel(_ s: String) -> String {
        switch s {
        case "Disabled": return "Off"
        case "Toggle Eraser": return "Erase"
        case "Hold Eraser": return "Erase"
        case "Pan / Scroll": return "Pan"
        case "Switch Display": return "Disp"
        case "Abs / Rel Mode": return "Mode"
        case "Precision (Hold)": return "Prec"
        case "Right Click": return "R-Clk"
        case "Left Click": return "L-Clk"
        case "Middle Click": return "M-Clk"
        case "Double Click": return "2×Clk"
        default: return s
        }
    }
}
