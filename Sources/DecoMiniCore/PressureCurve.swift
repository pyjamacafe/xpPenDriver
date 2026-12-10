import Foundation

/// Control point in unit square `[0, 1] x [0, 1]`.
public struct CurvePoint: Codable, Sendable, Equatable, Hashable {
    public var x: Double
    public var y: Double

    public init(x: Double, y: Double) {
        self.x = x
        self.y = y
    }

    public var clamped: CurvePoint {
        CurvePoint(
            x: min(max(x, 0.0), 1.0),
            y: min(max(y, 0.0), 1.0)
        )
    }
}

/// Named pressure response presets.
public enum PressureCurvePreset: String, CaseIterable, Codable, Sendable, Identifiable {
    case linear
    case soft
    case firm
    case sCurve
    case hardClick

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .linear: return "Linear"
        case .soft: return "Soft (Light Touch)"
        case .firm: return "Firm (Heavy Touch)"
        case .sCurve: return "S-Curve"
        case .hardClick: return "Quick Ramp"
        }
    }

    public var controlPoints: (p1: CurvePoint, p2: CurvePoint) {
        switch self {
        case .linear:
            return (CurvePoint(x: 0.25, y: 0.25), CurvePoint(x: 0.75, y: 0.75))
        case .soft:
            return (CurvePoint(x: 0.12, y: 0.45), CurvePoint(x: 0.48, y: 0.88))
        case .firm:
            return (CurvePoint(x: 0.52, y: 0.12), CurvePoint(x: 0.88, y: 0.55))
        case .sCurve:
            return (CurvePoint(x: 0.42, y: 0.08), CurvePoint(x: 0.58, y: 0.92))
        case .hardClick:
            return (CurvePoint(x: 0.08, y: 0.68), CurvePoint(x: 0.28, y: 0.96))
        }
    }
}

/// Cubic Bézier pressure response curve from `(0, 0)` to `(1, 1)` with tip deadzone and saturation.
public struct PressureCurveConfig: Codable, Sendable, Equatable {
    /// First interior Bézier handle in `[0, 1] x [0, 1]`.
    public var controlPoint1: CurvePoint
    /// Second interior Bézier handle in `[0, 1] x [0, 1]`.
    public var controlPoint2: CurvePoint
    /// Normalized input below which pressure registers as 0 (tip deadzone / activation threshold).
    public var tipThreshold: Double
    /// Normalized input at or above which output saturates at 1.0.
    public var maxClamp: Double

    public init(
        controlPoint1: CurvePoint = CurvePoint(x: 0.25, y: 0.25),
        controlPoint2: CurvePoint = CurvePoint(x: 0.75, y: 0.75),
        tipThreshold: Double = 0.01,
        maxClamp: Double = 1.0
    ) {
        self.controlPoint1 = controlPoint1.clamped
        self.controlPoint2 = controlPoint2.clamped
        self.tipThreshold = min(max(tipThreshold, 0.0), 0.5)
        self.maxClamp = min(max(maxClamp, 0.2), 1.0)
    }

    public static func preset(_ preset: PressureCurvePreset, tipThreshold: Double = 0.01, maxClamp: Double = 1.0) -> PressureCurveConfig {
        let pts = preset.controlPoints
        return PressureCurveConfig(
            controlPoint1: pts.p1,
            controlPoint2: pts.p2,
            tipThreshold: tipThreshold,
            maxClamp: maxClamp
        )
    }

    /// Evaluates raw hardware pressure `[0, maxPressure]` to curved output pressure in `[0.0, 1.0]`.
    public func evaluate(rawPressure: UInt16, maxPressure: UInt16) -> Double {
        guard maxPressure > 0 else { return 0 }
        let normalized = Double(rawPressure) / Double(maxPressure)
        return evaluate(normalized: normalized)
    }

    /// Evaluates normalized input pressure `[0.0, 1.0]` to curved output pressure `[0.0, 1.0]`.
    public func evaluate(normalized input: Double) -> Double {
        let low = min(max(tipThreshold, 0.0), 0.95)
        let high = max(min(maxClamp, 1.0), low + 0.01)

        if input <= low { return 0.0 }
        if input >= high { return 1.0 }

        let xTarget = (input - low) / (high - low)
        return evaluateBezierY(forX: xTarget)
    }

    /// Evaluates the pure Bézier curve `y(x)` for `x` in `[0, 1]` using bisection + Newton refinement.
    public func evaluateBezierY(forX x: Double) -> Double {
        if x <= 0 { return 0 }
        if x >= 1 { return 1 }

        let p1 = controlPoint1.clamped
        let p2 = controlPoint2.clamped

        // Fast path for linear curve.
        if abs(p1.x - p1.y) < 1e-6 && abs(p2.x - p2.y) < 1e-6 {
            return x
        }

        // Since p1.x and p2.x are in [0, 1], cubic Bézier B_x(t) is monotonically non-decreasing on [0, 1].
        var lo = 0.0
        var hi = 1.0
        var t = x

        for _ in 0..<8 {
            let bx = bezier1D(t, p1: p1.x, p2: p2.x) - x
            if abs(bx) < 1e-6 {
                break
            }
            if bx < 0 {
                lo = t
            } else {
                hi = t
            }
            let dbx = bezierDerivative1D(t, p1: p1.x, p2: p2.x)
            if dbx > 1e-6 {
                let next = t - bx / dbx
                if next > lo && next < hi {
                    t = next
                    continue
                }
            }
            t = 0.5 * (lo + hi)
        }

        // Guarantee tight convergence if derivative vanished near endpoints.
        for _ in 0..<12 {
            let bx = bezier1D(t, p1: p1.x, p2: p2.x) - x
            if abs(bx) < 1e-6 { break }
            if bx < 0 { lo = t } else { hi = t }
            t = 0.5 * (lo + hi)
        }

        let y = bezier1D(t, p1: p1.y, p2: p2.y)
        return min(max(y, 0.0), 1.0)
    }

    /// Generates `sampleCount` points across `[0, 1]` for rendering the effective response curve.
    public func samplePoints(count sampleCount: Int = 64) -> [CurvePoint] {
        let n = max(sampleCount, 2)
        return (0..<n).map { i in
            let x = Double(i) / Double(n - 1)
            return CurvePoint(x: x, y: evaluate(normalized: x))
        }
    }

    @inline(__always)
    private func bezier1D(_ t: Double, p1: Double, p2: Double) -> Double {
        let u = 1.0 - t
        return 3.0 * u * u * t * p1 + 3.0 * u * t * t * p2 + t * t * t
    }

    @inline(__always)
    private func bezierDerivative1D(_ t: Double, p1: Double, p2: Double) -> Double {
        let u = 1.0 - t
        return 3.0 * u * u * p1 + 6.0 * u * t * (p2 - p1) + 3.0 * t * t * (1.0 - p2)
    }
}
