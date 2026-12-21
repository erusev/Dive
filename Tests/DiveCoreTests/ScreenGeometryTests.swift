import CoreGraphics
import Testing
@testable import DiveCore

/// The model -> screenshot pixels -> screen points chain. A mistake here makes every click miss.
struct ScreenGeometryTests {
    /// This Mac's built-in display in "More Space" mode: 2056x1329 points, 4112x2658 device pixels,
    /// captured at 1280 px wide.
    let retina = ScreenGeometry(displayFrame: CGRect(x: 0, y: 0, width: 2056, height: 1329),
                                imageSize: CGSize(width: 1280, height: 827))

    @Test func originMapsToDisplayOrigin() {
        #expect(retina.screenPoint(gridX: 0, gridY: 0) == CGPoint(x: 0, y: 0))
    }

    @Test func centerMapsToDisplayCenter() {
        let p = retina.screenPoint(gridX: 500, gridY: 500)
        #expect(abs(p.x - 1028) < 0.001)
        #expect(abs(p.y - 664.5) < 0.001)
    }

    /// The scale factor comes from points vs. screenshot pixels, not from the 2x backing scale:
    /// grid 500 is pixel 640 in the screenshot and point 1028 on screen, not 640 or 1280.
    @Test func goesThroughScreenshotPixels() {
        let pixel = retina.imagePixel(gridX: 500, gridY: 500)
        #expect(pixel == CGPoint(x: 640, y: 413.5))
        let point = retina.screenPoint(imagePixel: pixel)
        #expect(abs(point.x - 1028) < 0.001)
    }

    /// The Finder icon measured from the Dock's Accessibility frame on this Mac (points 436-524 x 1220-1324),
    /// and where Holo4 clicked it in the Milestone 0 check (grid 227-237 x 953-959).
    @Test func modelClickLandsOnFinderIcon() {
        let finder = CGRect(x: 436, y: 1220, width: 88, height: 104)
        for (x, y) in [(227.0, 957.0), (233.0, 955.0), (237.0, 959.0)] {
            #expect(finder.contains(retina.screenPoint(gridX: x, gridY: y)))
        }
    }

    @Test func farEdgeStaysOnTheDisplay() {
        let p = retina.screenPoint(gridX: 1000, gridY: 1000)
        #expect(p.x == 2055)
        #expect(p.y == 1328)
    }

    @Test func outOfRangeIsClamped() {
        #expect(retina.screenPoint(gridX: -50, gridY: 2000) == CGPoint(x: 0, y: 1328))
    }

    /// A display left of the main one has a negative origin in global coordinates.
    @Test func offsetDisplay() {
        let left = ScreenGeometry(displayFrame: CGRect(x: -1920, y: -200, width: 1920, height: 1080),
                                  imageSize: CGSize(width: 1280, height: 720))
        #expect(left.screenPoint(gridX: 0, gridY: 0) == CGPoint(x: -1920, y: -200))
        #expect(left.screenPoint(gridX: 500, gridY: 500) == CGPoint(x: -960, y: 340))
    }

    @Test func roundTrip() {
        for (x, y) in [(0, 0), (1, 999), (123, 456), (500, 500), (998, 3)] {
            let point = retina.screenPoint(gridX: Double(x), gridY: Double(y))
            let back = retina.gridPoint(screenPoint: point)
            #expect(back.x == x && back.y == y)
        }
    }
}
