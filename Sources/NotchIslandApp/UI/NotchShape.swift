import SwiftUI

/// Continuous top-attached Dynamic Island silhouette with outward-flaring concave top ears
/// and smooth bottom corners so the island melts seamlessly out of the physical MacBook bezel.
struct NotchShape: Shape {
    var topCornerRadius: CGFloat
    var bottomCornerRadius: CGFloat

    var animatableData: AnimatablePair<CGFloat, CGFloat> {
        get { AnimatablePair(topCornerRadius, bottomCornerRadius) }
        set {
            topCornerRadius = newValue.first
            bottomCornerRadius = newValue.second
        }
    }

    func path(in rect: CGRect) -> Path {
        let topR = min(max(0, topCornerRadius), rect.height * 0.45, rect.width * 0.18)
        let botR = min(max(0, bottomCornerRadius), max(0, rect.height - topR), max(0, rect.width / 2 - topR))

        var path = Path()
        // Start at top-left outer ear flare
        path.move(to: CGPoint(x: rect.minX, y: rect.minY))

        // Left concave top ear: curves inward from (minX, minY) down to (minX + topR, minY + topR)
        path.addQuadCurve(
            to: CGPoint(x: rect.minX + topR, y: rect.minY + topR),
            control: CGPoint(x: rect.minX + topR, y: rect.minY)
        )

        // Left vertical wall
        path.addLine(to: CGPoint(x: rect.minX + topR, y: rect.maxY - botR))

        // Bottom-left convex corner
        path.addQuadCurve(
            to: CGPoint(x: rect.minX + topR + botR, y: rect.maxY),
            control: CGPoint(x: rect.minX + topR, y: rect.maxY)
        )

        // Bottom horizontal edge
        path.addLine(to: CGPoint(x: rect.maxX - topR - botR, y: rect.maxY))

        // Bottom-right convex corner
        path.addQuadCurve(
            to: CGPoint(x: rect.maxX - topR, y: rect.maxY - botR),
            control: CGPoint(x: rect.maxX - topR, y: rect.maxY)
        )

        // Right vertical wall
        path.addLine(to: CGPoint(x: rect.maxX - topR, y: rect.minY + topR))

        // Right concave top ear: flares outward back to (maxX, minY)
        path.addQuadCurve(
            to: CGPoint(x: rect.maxX, y: rect.minY),
            control: CGPoint(x: rect.maxX - topR, y: rect.minY)
        )

        path.closeSubpath()
        return path
    }
}
