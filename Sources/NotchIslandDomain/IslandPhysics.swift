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

/// C¹/G¹-continuous liquid coalescence & capillary pinch-off geometry between the flat notch bottom
/// and the floating bottom droplet. Produces a seamless wet concave fillet while submerged (`gap <= 0`)
/// and a nonlinear Plateau-Rayleigh hourglass neck while separating/approaching (`0 < gap < detachGap`),
/// with exact geometric continuity across `gap = 0` so merge and spit-out are true time-reversals.
public struct LiquidBridgeProfile: Equatable, Sendable {
    /// Distance from center X to where the concave fillet meets the flat notch bottom horizontally.
    public let xTop: Double
    /// Distance from center X to the narrowest capillary waist.
    public let xWaist: Double
    /// Vertical offset below `notchBottomY` of the capillary waist.
    public let yWaistOffset: Double
    /// Distance from center X to where the bridge attaches tangentially onto the droplet contour.
    public let xAttach: Double
    /// Vertical offset below `notchBottomY` of the droplet attachment point.
    public let yAttachOffset: Double
    /// Unit clockwise tangent `(tx, ty)` along the right side of the droplet at the attachment point.
    public let attachTangentX: Double
    public let attachTangentY: Double
    /// Smoothly tapers `1 -> 0` over the final `1.4pt` before break so pinch-off never hard-pops.
    public let opacity: Double
    /// Normalized surface-tension pull `0...1` driving volume-conserving droplet stretch & notch bow.
    public let tension: Double
    /// `true` while the droplet top is at or above `notchBottomY` (wet concave fillet regime).
    public let isSubmerged: Bool

    /// Convenience alias for tests and callers inspecting the waist half-width.
    public var neckHalfWidth: Double { xWaist }

    public static func compute(
        gap: Double,
        bubbleWidth: Double,
        bubbleHeight: Double = 26.0,
        notchFlatHalf: Double = 82.0,
        detachGap: Double = 8.0
    ) -> Self? {
        let protrusion = bubbleHeight + gap
        guard protrusion > 0.4, gap < detachGap, bubbleWidth > 8.0, bubbleHeight > 6.0 else {
            return nil
        }

        let r = bubbleHeight * 0.5
        let flatHalf = max(0.0, bubbleWidth * 0.5 - r)

        // Exact boundary constants at `gap == 0` (64° on the upper-right semicircular shoulder)
        // shared identically by both regimes so `gap = 0-` and `gap = 0+` match to floating-point precision.
        let cosPhi0 = 0.4383711467890774 // cos(64°)
        let sinPhi0 = 0.8987940462991670 // sin(64°)
        let yAttach0 = r * (1.0 - cosPhi0)
        let xAttach0 = flatHalf + r * sinPhi0

        if gap <= 0 {
            let pFrac = min(max(protrusion / bubbleHeight, 0.0), 1.0)
            let yAttachOffset = min(protrusion * 0.55, yAttach0)
            let bubbleCenterOffset = gap + r
            let cosPhi = min(max((bubbleCenterOffset - yAttachOffset) / r, -0.985), 0.985)
            let sinPhi = sqrt(max(0.001, 1.0 - cosPhi * cosPhi))
            let xAttach = flatHalf + r * sinPhi
            let filletSpread = 7.0 + 12.0 * sqrt(pFrac)
            let maxAllowedTop = max(xAttach + 2.0, notchFlatHalf - 2.0)
            let xTop = min(maxAllowedTop, xAttach + filletSpread)
            let xWaist = max(1.0, xAttach - 1.5 * pFrac)
            let yWaistOffset = yAttachOffset * 0.44
            let tension = 0.25 + 0.75 * pFrac

            return Self(
                xTop: xTop,
                xWaist: xWaist,
                yWaistOffset: yWaistOffset,
                xAttach: xAttach,
                yAttachOffset: yAttachOffset,
                attachTangentX: cosPhi,
                attachTangentY: sinPhi,
                opacity: 1.0,
                tension: tension,
                isSubmerged: true
            )
        }

        let t = min(max(gap / detachGap, 0.0), 1.0)
        let mergeProgress = 1.0 - t
        let maxWaist = max(2.0, xAttach0 - 1.5)
        // Smooth-start Plateau-Rayleigh capillary thinning (`(1 - t^1.28)^1.75`):
        // avoids a sharp horizontal slit right after `gap = 0`, then accelerates into a delicate
        // hourglass filament before snapping cleanly.
        let waistCurve = pow(max(0.0, 1.0 - pow(t, 1.28)), 1.75)
        let xWaist = 0.25 + (maxWaist - 0.25) * waistCurve
        let rawAttach = xWaist + 5.5 + 14.0 * pow(mergeProgress, 1.15)
        let xAttach = min(xAttach0, max(xWaist + 4.0, rawAttach))

        let yAttachOffset: Double
        let attachTangentX: Double
        let attachTangentY: Double
        if xAttach <= flatHalf {
            yAttachOffset = gap
            attachTangentX = 1.0
            attachTangentY = 0.0
        } else {
            let u = min(xAttach - flatHalf, r * 0.94)
            let sinPhi = u / r
            let cosPhi = sqrt(max(0.01, 1.0 - sinPhi * sinPhi))
            yAttachOffset = gap + r * (1.0 - cosPhi)
            attachTangentX = cosPhi
            attachTangentY = sinPhi
        }

        let xTopRaw = xAttach + 12.0 + 7.0 * mergeProgress
        let maxAllowedTop = max(xAttach + 2.0, notchFlatHalf - 2.0)
        let xTop = min(maxAllowedTop, xTopRaw)
        let yWaistOffset = yAttachOffset * (0.44 + 0.09 * t)
        // Stay 100% solid obsidian black until the final razor-thin filament (`0.65pt` before break)
        // so the capillary neck never ghosts gray while visibly thick.
        let opacity = gap <= detachGap - 0.65
            ? 1.0
            : (1.0 - MotionCurves.smoothstep(edge0: detachGap - 0.65, edge1: detachGap, x: gap))
        let tension = pow(mergeProgress, 0.75)

        return Self(
            xTop: xTop,
            xWaist: xWaist,
            yWaistOffset: yWaistOffset,
            xAttach: xAttach,
            yAttachOffset: yAttachOffset,
            attachTangentX: attachTangentX,
            attachTangentY: attachTangentY,
            opacity: opacity,
            tension: tension,
            isSubmerged: false
        )
    }
}
