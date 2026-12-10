import Foundation

/// Adaptive 1-Euro low-pass filter for smooth slow strokes with minimal fast-motion latency.
/// Reference: Casiez, Roussel, Vogel (CHI 2012).
public struct OneEuroFilter: Sendable {
    public var minCutoff: Double
    public var beta: Double
    public var dCutoff: Double

    private var lastValue: Double?
    private var lastDerivative: Double = 0.0
    private var lastTimestamp: TimeInterval?

    public init(minCutoff: Double = 1.5, beta: Double = 0.02, dCutoff: Double = 1.0) {
        self.minCutoff = max(minCutoff, 0.01)
        self.beta = max(beta, 0.0)
        self.dCutoff = max(dCutoff, 0.01)
    }

    public mutating func reset() {
        lastValue = nil
        lastDerivative = 0.0
        lastTimestamp = nil
    }

    public mutating func filter(value: Double, timestamp: TimeInterval) -> Double {
        guard let prevValue = lastValue, let prevTime = lastTimestamp else {
            lastValue = value
            lastDerivative = 0.0
            lastTimestamp = timestamp
            return value
        }

        let dt = timestamp - prevTime
        guard dt > 1e-6 else {
            return prevValue
        }

        // If pen re-entered after a gap (> 100ms), snap without trailing lag.
        if dt > 0.1 {
            lastValue = value
            lastDerivative = 0.0
            lastTimestamp = timestamp
            return value
        }

        let rawDerivative = (value - prevValue) / dt
        let alphaD = Self.alpha(cutoff: dCutoff, dt: dt)
        let smoothedDerivative = alphaD * rawDerivative + (1.0 - alphaD) * lastDerivative

        let cutoff = minCutoff + beta * abs(smoothedDerivative)
        let alphaX = Self.alpha(cutoff: cutoff, dt: dt)
        let smoothedValue = alphaX * value + (1.0 - alphaX) * prevValue

        lastValue = smoothedValue
        lastDerivative = smoothedDerivative
        lastTimestamp = timestamp
        return smoothedValue
    }

    @inline(__always)
    private static func alpha(cutoff: Double, dt: Double) -> Double {
        let tau = 1.0 / (2.0 * Double.pi * max(cutoff, 0.001))
        return 1.0 / (1.0 + tau / dt)
    }
}

/// 2D smoothing filter controlled by a user-friendly `strength` in `[0.0, 1.0]`.
public struct PointSmoother: Sendable {
    private var filterX = OneEuroFilter()
    private var filterY = OneEuroFilter()

    public init() {}

    public mutating func reset() {
        filterX.reset()
        filterY.reset()
    }

    /// Filters a 2D coordinate in display points. `strength == 0` bypasses filtering entirely.
    public mutating func filter(x: Double, y: Double, timestamp: TimeInterval, strength: Double) -> (x: Double, y: Double) {
        let s = min(max(strength, 0.0), 1.0)
        guard s > 0.001 else {
            reset()
            return (x, y)
        }

        // Map strength [0.0..1.0] to responsive One-Euro parameters:
        // Low strength -> high minCutoff (~25 Hz, nearly raw)
        // High strength -> low minCutoff (~0.8 Hz, very steady slow linework)
        let minCutoff = 25.0 * pow(0.032, s)
        let beta = 0.06 * (1.0 - 0.85 * s)

        filterX.minCutoff = minCutoff
        filterX.beta = beta
        filterY.minCutoff = minCutoff
        filterY.beta = beta

        return (
            filterX.filter(value: x, timestamp: timestamp),
            filterY.filter(value: y, timestamp: timestamp)
        )
    }
}
