import CoreGraphics

/// Maps between the model's coordinates and the screen.
///
/// Three coordinate spaces are involved, and mixing them up is the classic computer-use bug:
///
/// 1. Model grid: integers in [0, 1000] over the screenshot, origin top-left (Holo's convention).
/// 2. Screenshot pixels: the image we actually sent, e.g. 1280x827 (already downscaled from the
///    Retina framebuffer, so one pixel is neither a point nor a device pixel).
/// 3. Screen points: global Quartz display coordinates, which CGEvent uses. Origin at the top-left
///    of the main display, y grows down; other displays can have negative or offset origins.
///
/// The Retina scale factor never appears explicitly: it is folded into the ratio between the
/// display's size in points and the screenshot's size in pixels.
public struct ScreenGeometry: Sendable, Equatable {
    public static let gridMax = 1000.0

    /// The captured display's frame in global screen points (`CGDisplayBounds`).
    public var displayFrame: CGRect
    /// Pixel size of the exact image sent to the model.
    public var imageSize: CGSize

    public init(displayFrame: CGRect, imageSize: CGSize) {
        self.displayFrame = displayFrame
        self.imageSize = imageSize
    }

    /// Model grid -> screenshot pixels. Out-of-range values are clamped to the image.
    public func imagePixel(gridX: Double, gridY: Double) -> CGPoint {
        let x = min(max(gridX, 0), Self.gridMax)
        let y = min(max(gridY, 0), Self.gridMax)
        return CGPoint(x: x / Self.gridMax * imageSize.width, y: y / Self.gridMax * imageSize.height)
    }

    /// Screenshot pixels -> global screen points, kept inside the display
    /// (the far edge, x = width, would belong to the next display).
    public func screenPoint(imagePixel pixel: CGPoint) -> CGPoint {
        let x = displayFrame.minX + pixel.x * displayFrame.width / imageSize.width
        let y = displayFrame.minY + pixel.y * displayFrame.height / imageSize.height
        return CGPoint(x: min(max(x, displayFrame.minX), displayFrame.maxX - 1),
                       y: min(max(y, displayFrame.minY), displayFrame.maxY - 1))
    }

    /// Model grid -> global screen points: what the action executor uses for every pointer action.
    public func screenPoint(gridX: Double, gridY: Double) -> CGPoint {
        screenPoint(imagePixel: imagePixel(gridX: gridX, gridY: gridY))
    }

    /// Global screen points -> model grid (rounded). The inverse, for tests.
    public func gridPoint(screenPoint point: CGPoint) -> (x: Int, y: Int) {
        let x = (point.x - displayFrame.minX) / displayFrame.width * Self.gridMax
        let y = (point.y - displayFrame.minY) / displayFrame.height * Self.gridMax
        return (Int(x.rounded()), Int(y.rounded()))
    }
}
