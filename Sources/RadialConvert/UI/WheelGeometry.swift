import CoreGraphics

/// Layout and hit-testing for the radial wheel, in wheel-local coordinates (top-left origin).
/// Slices sit clockwise from the top; each slice's hit sector is centered on its icon.
struct WheelGeometry {
    var diameter: CGFloat = 310
    /// Slice icons sit on this radius.
    var slotRadius: CGFloat = 96
    /// Closer than this to the center is the Close/Cancel button, not a slice.
    var innerRadius: CGFloat = 48

    var center: CGPoint { CGPoint(x: diameter / 2, y: diameter / 2) }

    func slotCenter(_ index: Int, count: Int) -> CGPoint {
        let angle = (Double(index) / Double(max(count, 1))) * 2 * .pi - .pi / 2
        return CGPoint(x: center.x + cos(angle) * slotRadius, y: center.y + sin(angle) * slotRadius)
    }

    /// The slice under a point, or nil in the center or outside the wheel.
    func sector(at point: CGPoint, count: Int) -> Int? {
        guard count > 0 else { return nil }
        let dx = point.x - center.x, dy = point.y - center.y
        let radius = hypot(dx, dy)
        guard radius >= innerRadius, radius <= diameter / 2 else { return nil }
        let theta = atan2(dy, dx) + .pi / 2 + .pi / Double(count)
        let normalized = (theta + 2 * .pi).truncatingRemainder(dividingBy: 2 * .pi)
        return min(count - 1, Int(normalized / (2 * .pi / Double(count))))
    }

    /// A global CG point (top-left origin on the primary display) in the coordinates of a wheel window
    /// whose AppKit frame (bottom-left origin) is `panelFrame`.
    static func localPoint(_ globalPoint: CGPoint, panelFrame: CGRect, primaryScreenHeight: CGFloat) -> CGPoint {
        CGPoint(x: globalPoint.x - panelFrame.minX, y: globalPoint.y - (primaryScreenHeight - panelFrame.maxY))
    }
}
