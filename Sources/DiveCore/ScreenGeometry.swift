import CoreGraphics

/// Maps between the model's coordinates and the screen.
///
/// Two coordinate spaces are involved:
///
/// 1. Model grid: numbers in [0, 1000] over the screenshot, origin top-left (Holo's convention).
/// 2. Screen points: global Quartz display coordinates, which CGEvent uses. Origin at the top-left
///    of the main display, y grows down; other displays can have negative or offset origins.
///
/// Because the screenshot covers the entire display, neither its pixel dimensions nor the Retina
/// backing scale factor enter the mapping.
public struct ScreenGeometry: Sendable, Equatable {
    public static let gridMax = 1000.0

    /// The captured display's frame in global screen points (`CGDisplayBounds`).
    public var displayFrame: CGRect

    public init(displayFrame: CGRect) {
        self.displayFrame = displayFrame
    }

    /// Model grid -> global screen points, clamped inside the display
    /// (the far edge, x = maxX, would belong to the next display).
    public func screenPoint(gridX: Double, gridY: Double) -> CGPoint {
        let nx = min(max(gridX, 0), Self.gridMax) / Self.gridMax
        let ny = min(max(gridY, 0), Self.gridMax) / Self.gridMax
        let x = displayFrame.minX + nx * displayFrame.width
        let y = displayFrame.minY + ny * displayFrame.height
        return CGPoint(x: min(max(x, displayFrame.minX), displayFrame.maxX - 1),
                       y: min(max(y, displayFrame.minY), displayFrame.maxY - 1))
    }

    /// Global screen points -> model grid (rounded). The inverse, for tests.
    public func gridPoint(screenPoint point: CGPoint) -> (x: Int, y: Int) {
        let x = (point.x - displayFrame.minX) / displayFrame.width * Self.gridMax
        let y = (point.y - displayFrame.minY) / displayFrame.height * Self.gridMax
        return (Int(x.rounded()), Int(y.rounded()))
    }
}
