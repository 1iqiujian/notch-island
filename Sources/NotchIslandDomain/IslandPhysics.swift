import Foundation

/// Velocity-preserving 2nd-order damped harmonic oscillator tuned with Apple's
/// `response` (natural period in seconds) and `dampingRatio` (zeta < 1 gives organic overshoot).
public struct Spring1D: Equatable, Sendable {
    public var value: Double
    public var velocity: Double
    public var target: Double

    public init(value: Double, target: Double? = nil, velocity: Double = 0) {
        self.value = value
        self.target = target ?? value
        self.velocity = velocity
    }

    public mutating func snap(to newValue: Double) {
        value = newValue
        target = newValue
        velocity = 0
    }

    /// Advances the spring by `dt` seconds using 4 sub-steps for rock-solid stability at 60-240Hz.
    /// Returns `true` while still moving, `false` once settled at `target`.
    @discardableResult
    public mutating func step(
        dt: Double,
        response: Double,
        dampingRatio: Double,
        positionEpsilon: Double = 0.04,
        velocityEpsilon: Double = 0.25
    ) -> Bool {
        let clampedDt = min(max(dt, 1.0 / 480.0), 1.0 / 45.0)
        let omega = 2.0 * Double.pi / max(0.05, response)
        let stiffness = omega * omega
        let damping = 2.0 * max(0.1, dampingRatio) * omega
        let subSteps = 4
        let subDt = clampedDt / Double(subSteps)

        for _ in 0..<subSteps {
            let displacement = value - target
            let accel = -stiffness * displacement - damping * velocity
            velocity += accel * subDt
            value += velocity * subDt
        }

        if abs(value - target) <= positionEpsilon && abs(velocity) <= velocityEpsilon {
            value = target
            velocity = 0
            return false
        }
        return true
    }
}

public enum MotionCurves {
    /// Progressive rubber-band damping (Apple fluid interfaces formula).
    public static func rubberband(_ offset: Double, limit: Double, constant: Double = 0.55) -> Double {
        guard limit > 0 else { return 0 }
        let absVal = abs(offset)
        let sign: Double = offset < 0 ? -1 : 1
        return sign * (absVal * limit * constant) / (limit + constant * absVal)
    }

    public static func smoothstep(edge0: Double, edge1: Double, x: Double) -> Double {
        guard edge1 > edge0 else { return x >= edge1 ? 1 : 0 }
        let t = min(max((x - edge0) / (edge1 - edge0), 0), 1)
        return t * t * (3 - 2 * t)
    }

    /// Computes the metaball liquid-bridge pinch half-height between the notch right wall and a budding bubble.
    /// Returns `nil` once the bubble has cleanly pinched off past `detachGap`.
    public static func metaballNeckHalfHeight(
        gap: Double,
        bubbleHeight: Double,
        detachGap: Double = 7.8
    ) -> Double? {
        guard gap > -8.0 && gap < detachGap else { return nil }
        let t = min(max((gap + 2.0) / (detachGap + 2.0), 0), 1)
        let curve = (1.0 - t) * (1.0 - t)
        return max(0.6, curve * bubbleHeight * 0.44)
    }
}
