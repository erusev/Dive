import CoreGraphics
import Testing
@testable import Dive

/// Placement of the pointer-attached feedback pill inside the display bounds.
struct PillPlacementTests {
    let display = CGSize(width: 1440, height: 900)
    let pill = CGSize(width: 180, height: 26)

    @Test func sitsBelowRightInOpenSpace() {
        let origin = PillPlacement.origin(pointer: CGPoint(x: 500, y: 400), pillSize: pill, bounds: display)
        #expect(origin == CGPoint(x: 500 + PillPlacement.offsetX, y: 400 + PillPlacement.belowOffsetY))
    }

    @Test func clampsHorizontallyNearRightEdgeWhileClearingPointerBelow() {
        let origin = PillPlacement.origin(pointer: CGPoint(x: 1380, y: 300), pillSize: pill, bounds: display)
        #expect(origin.x == display.width - PillPlacement.margin - pill.width)
        #expect(origin.y == 300 + PillPlacement.belowOffsetY + PillPlacement.clampedExtraY)
    }

    @Test func flipsAboveNearBottomEdge() {
        let pointer = CGPoint(x: 500, y: 860)
        let origin = PillPlacement.origin(pointer: pointer, pillSize: pill, bounds: display)
        #expect(origin.x == 500 + PillPlacement.offsetX)
        #expect(origin.y == pointer.y - PillPlacement.aboveGapY - pill.height)
        #expect(origin.y + pill.height < pointer.y)
    }

    @Test func bottomRightCornerFlipsAboveAndClampsRight() {
        let pointer = CGPoint(x: 1420, y: 885)
        let origin = PillPlacement.origin(pointer: pointer, pillSize: pill, bounds: display)
        #expect(origin.x == display.width - PillPlacement.margin - pill.width)
        #expect(origin.y == pointer.y - PillPlacement.aboveGapY - pill.height)
    }

    @Test func offDisplayPointerClampsInsideMainDisplay() {
        let left = PillPlacement.origin(pointer: CGPoint(x: -400, y: 300), pillSize: pill, bounds: display)
        #expect(left.x == PillPlacement.margin)

        let right = PillPlacement.origin(pointer: CGPoint(x: 2400, y: 300), pillSize: pill, bounds: display)
        #expect(right.x == display.width - PillPlacement.margin - pill.width)

        let above = PillPlacement.origin(pointer: CGPoint(x: 500, y: -200), pillSize: pill, bounds: display)
        #expect(above.y == PillPlacement.margin)

        let below = PillPlacement.origin(pointer: CGPoint(x: 500, y: 1200), pillSize: pill, bounds: display)
        #expect(below.y == display.height - PillPlacement.margin - pill.height)
    }

    @Test func tinyDisplayDoesNotCrashOrGoNegative() {
        let origin = PillPlacement.origin(pointer: CGPoint(x: 50, y: 50), pillSize: pill, bounds: CGSize(width: 100, height: 60))
        #expect(origin == CGPoint(x: PillPlacement.margin, y: PillPlacement.margin))
    }
}
