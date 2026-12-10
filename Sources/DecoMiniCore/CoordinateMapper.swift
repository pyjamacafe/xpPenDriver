import Foundation
import CoreGraphics

/// Snapshot of an attached display in Quartz global coordinates (origin at primary display top-left, +Y downward).
public struct DisplayDescriptor: Sendable, Equatable, Hashable, Identifiable {
    public let id: UInt32
    public let name: String
    public let bounds: CGRect
    public let isPrimary: Bool

    public init(id: UInt32, name: String, bounds: CGRect, isPrimary: Bool) {
        self.id = id
        self.name = name
        self.bounds = bounds
        self.isPrimary = isPrimary
    }

    public var aspectRatio: Double {
        bounds.height > 0 ? Double(bounds.width / bounds.height) : 16.0 / 9.0
    }

    public var resolutionLabel: String {
        "\(Int(bounds.width.rounded())) × \(Int(bounds.height.rounded()))"
    }
}

/// Converts raw tablet digitizer coordinates into global Quartz display coordinates.
public struct CoordinateMapper: Sendable {
    private var lastRawNormalized: (x: Double, y: Double)?
    private var lastPrecisionAnchorTablet: (x: Double, y: Double)?
    private var lastPrecisionAnchorScreen: CGPoint?

    public init() {}

    public mutating func resetTracking() {
        lastRawNormalized = nil
        lastPrecisionAnchorTablet = nil
        lastPrecisionAnchorScreen = nil
    }

    public mutating func endPrecisionMode() {
        lastPrecisionAnchorTablet = nil
        lastPrecisionAnchorScreen = nil
    }

    /// Resolves the target global Quartz rect for the configured `DisplayTarget` and `screenArea`.
    public static func resolveTargetScreenRect(
        target: DisplayTarget,
        screenArea: NormalizedRect,
        displays: [DisplayDescriptor]
    ) -> CGRect {
        let baseRect: CGRect
        switch target {
        case .primary:
            baseRect = displays.first(where: \.isPrimary)?.bounds
                ?? displays.first?.bounds
                ?? CGRect(x: 0, y: 0, width: 1920, height: 1080)
        case .allDisplays:
            baseRect = combinedBounds(of: displays)
        case .display(let id, _):
            baseRect = displays.first(where: { $0.id == id })?.bounds
                ?? displays.first(where: \.isPrimary)?.bounds
                ?? displays.first?.bounds
                ?? CGRect(x: 0, y: 0, width: 1920, height: 1080)
        }

        let area = screenArea.clamped()
        return CGRect(
            x: baseRect.origin.x + baseRect.width * area.x,
            y: baseRect.origin.y + baseRect.height * area.y,
            width: baseRect.width * area.width,
            height: baseRect.height * area.height
        )
    }

    /// Computes the union bounding rect across all displays.
    public static func combinedBounds(of displays: [DisplayDescriptor]) -> CGRect {
        guard let first = displays.first else {
            return CGRect(x: 0, y: 0, width: 1920, height: 1080)
        }
        return displays.dropFirst().reduce(first.bounds) { acc, display in
            acc.union(display.bounds)
        }
    }

    /// Rotates a raw normalized `[0, 1] x [0, 1]` tablet point according to `TabletRotation`.
    public static func rotateNormalized(x: Double, y: Double, rotation: TabletRotation) -> (x: Double, y: Double) {
        let cx = min(max(x, 0.0), 1.0)
        let cy = min(max(y, 0.0), 1.0)
        switch rotation {
        case .deg0:
            return (cx, cy)
        case .deg90:
            return (1.0 - cy, cx)
        case .deg180:
            return (1.0 - cx, 1.0 - cy)
        case .deg270:
            return (cy, 1.0 - cx)
        }
    }

    /// Effective physical dimensions (in mm) after applying rotation.
    public static func rotatedPhysicalSize(spec: DeviceSpec, rotation: TabletRotation) -> (widthMM: Double, heightMM: Double) {
        rotation.isPortrait ? (spec.heightMM, spec.widthMM) : (spec.widthMM, spec.heightMM)
    }

    /// Effective normalized tablet active area after optionally applying aspect-ratio lock.
    public static func effectiveTabletArea(
        config: AreaMappingConfig,
        spec: DeviceSpec,
        targetScreenRect: CGRect
    ) -> NormalizedRect {
        let base = config.tabletArea.clamped()
        guard config.lockAspectRatio, targetScreenRect.height > 0 else {
            return base
        }

        let phys = rotatedPhysicalSize(spec: spec, rotation: config.rotation)
        let selectedPhysW = phys.widthMM * base.width
        let selectedPhysH = phys.heightMM * base.height
        guard selectedPhysW > 0, selectedPhysH > 0 else { return base }

        let targetAspect = Double(targetScreenRect.width / targetScreenRect.height)
        let inner = NormalizedRect.aspectMatched(
            surfaceAspect: selectedPhysW / selectedPhysH,
            targetAspect: targetAspect
        )

        return NormalizedRect(
            x: base.x + base.width * inner.x,
            y: base.y + base.height * inner.y,
            width: base.width * inner.width,
            height: base.height * inner.height
        ).clamped(minSize: 0.01)
    }

    /// Maps raw tablet coordinates `(rawX, rawY)` into a global Quartz `CGPoint`.
    public mutating func map(
        rawX: UInt32,
        rawY: UInt32,
        spec: DeviceSpec,
        config: AreaMappingConfig,
        displays: [DisplayDescriptor],
        currentCursor: CGPoint,
        precisionActive: Bool
    ) -> CGPoint {
        let normX = spec.maxX > 0 ? Double(rawX) / Double(spec.maxX) : 0
        let normY = spec.maxY > 0 ? Double(rawY) / Double(spec.maxY) : 0
        let rotated = Self.rotateNormalized(x: normX, y: normY, rotation: config.rotation)

        let targetRect = Self.resolveTargetScreenRect(
            target: config.displayTarget,
            screenArea: config.screenArea,
            displays: displays
        )

        let scale = precisionActive ? min(max(config.precisionScale, 0.1), 0.8) : 1.0

        switch config.mode {
        case .absolute:
            let activeArea = Self.effectiveTabletArea(config: config, spec: spec, targetScreenRect: targetRect)

            if precisionActive {
                if lastPrecisionAnchorTablet == nil {
                    lastPrecisionAnchorTablet = rotated
                    lastPrecisionAnchorScreen = currentCursor
                }
                if let tAnchor = lastPrecisionAnchorTablet, let sAnchor = lastPrecisionAnchorScreen {
                    let dxNorm = (rotated.x - tAnchor.x) / max(activeArea.width, 0.001)
                    let dyNorm = (rotated.y - tAnchor.y) / max(activeArea.height, 0.001)
                    let px = sAnchor.x + dxNorm * targetRect.width * scale
                    let py = sAnchor.y + dyNorm * targetRect.height * scale
                    lastRawNormalized = rotated
                    return clampPoint(CGPoint(x: px, y: py), inside: targetRect)
                }
            } else {
                lastPrecisionAnchorTablet = nil
                lastPrecisionAnchorScreen = nil
            }

            let u = min(max((rotated.x - activeArea.x) / max(activeArea.width, 0.001), 0.0), 1.0)
            let v = min(max((rotated.y - activeArea.y) / max(activeArea.height, 0.001), 0.0), 1.0)

            lastRawNormalized = rotated
            return clampPoint(
                CGPoint(
                    x: targetRect.origin.x + u * targetRect.width,
                    y: targetRect.origin.y + v * targetRect.height
                ),
                inside: targetRect
            )

        case .relative:
            defer { lastRawNormalized = rotated }
            guard let prev = lastRawNormalized else {
                return currentCursor
            }
            let phys = Self.rotatedPhysicalSize(spec: spec, rotation: config.rotation)
            let dxMM = (rotated.x - prev.x) * phys.widthMM
            let dyMM = (rotated.y - prev.y) * phys.heightMM
            let next = CGPoint(
                x: currentCursor.x + dxMM * config.relativeSensitivity * scale,
                y: currentCursor.y + dyMM * config.relativeSensitivity * scale
            )
            let desktopBounds = Self.combinedBounds(of: displays)
            return clampPoint(next, inside: desktopBounds)
        }
    }

    private func clampPoint(_ point: CGPoint, inside rect: CGRect) -> CGPoint {
        let maxX = max(rect.minX, rect.maxX - 0.5)
        let maxY = max(rect.minY, rect.maxY - 0.5)
        return CGPoint(
            x: min(max(point.x, rect.minX), maxX),
            y: min(max(point.y, rect.minY), maxY)
        )
    }

    /// Rotates raw tilt angles (`-1..1` normalized) to match physical tablet rotation.
    public static func rotateTilt(x: Double, y: Double, rotation: TabletRotation) -> (x: Double, y: Double) {
        switch rotation {
        case .deg0:
            return (x, y)
        case .deg90:
            return (-y, x)
        case .deg180:
            return (-x, -y)
        case .deg270:
            return (y, -x)
        }
    }
}
