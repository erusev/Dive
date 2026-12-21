import Foundation
import Testing
@testable import DiveCore

@MainActor
struct AXListingTests {
    // MARK: - Leaving out what's scrolled out of view

    private let window = CGRect(x: 0, y: 0, width: 1000, height: 800)

    @Test func scrolledAwayRowsAreLeftOut() {
        let list = AXListing.visibleArea(inside: "AXScrollArea", frame: CGRect(x: 0, y: 100, width: 300, height: 500), parent: window)
        #expect(list == CGRect(x: 0, y: 100, width: 300, height: 500))
        let below = CGRect(x: 0, y: 640, width: 300, height: 40)  // in the window, but below the list
        #expect(AXListing.isScrolledAway(role: "AXRow", frame: below, visibleArea: list))
        #expect(!AXListing.isScrolledAway(role: "AXRow", frame: below, visibleArea: window))
        // Partly visible still counts, and so does an element without a frame.
        #expect(!AXListing.isScrolledAway(role: "AXRow", frame: CGRect(x: 0, y: 590, width: 300, height: 40), visibleArea: list))
        #expect(!AXListing.isScrolledAway(role: "AXRow", frame: nil, visibleArea: list))
    }

    /// Mail's message pane reports a frame below its window: neither it nor its content may disappear.
    @Test func wrongContainerFrameHidesNothing() {
        let wrong = CGRect(x: 0, y: 900, width: 600, height: 400)
        #expect(!AXListing.isScrolledAway(role: "AXScrollArea", frame: wrong, visibleArea: window))
        #expect(AXListing.visibleArea(inside: "AXScrollArea", frame: wrong, parent: window) == window)
    }

    /// Popovers can stick out of their window.
    @Test func popoversAreNotCutOffAtTheWindow() {
        let area = AXListing.visibleArea(inside: "AXPopover", frame: CGRect(x: 900, y: 100, width: 400, height: 300), parent: window)
        #expect(!AXListing.isScrolledAway(role: "AXButton", frame: CGRect(x: 1200, y: 200, width: 60, height: 20), visibleArea: area))
    }

    /// Chrome clips scrolled-off web elements to 0 pt on the bottom/right and 1 pt on the top/left:
    /// they are omitted from the listing, while unavailable (`nil`) frames stay and collapsed
    /// wrappers still let visible children through.
    @Test func collapsedElementsAreDetectedWithoutPruningSubtrees() {
        let bottomClipped = CGRect(x: 100, y: 800, width: 60, height: 0)
        let rightClipped = CGRect(x: 1000, y: 200, width: 0, height: 20)
        let topSliver = CGRect(x: 100, y: 127, width: 60, height: 1)
        let leftSliver = CGRect(x: 15, y: 200, width: 1, height: 22)
        let visible = CGRect(x: 100, y: 200, width: 60, height: 20)

        #expect(AXListing.isCollapsed(bottomClipped))
        #expect(AXListing.isCollapsed(rightClipped))
        #expect(AXListing.isCollapsed(topSliver))
        #expect(AXListing.isCollapsed(leftSliver))
        #expect(!AXListing.isCollapsed(visible))
        #expect(!AXListing.isCollapsed(nil))

        // Collapsed elements must not be pruned by `isScrolledAway`, so a collapsed wrapper
        // (e.g. a link around a visible block) still has its children visited.
        #expect(!AXListing.isScrolledAway(role: "AXLink", frame: bottomClipped, visibleArea: window))
        #expect(!AXListing.isScrolledAway(role: "AXLink", frame: topSliver, visibleArea: window))
        // And a collapsed container must not collapse `visibleArea` for its children.
        #expect(AXListing.visibleArea(inside: "AXWindow", frame: bottomClipped, parent: window) == window)
        #expect(AXListing.visibleArea(inside: "AXScrollArea", frame: topSliver, parent: window) == window)
    }

    // MARK: - Leaving out repeated child text

    @Test func repeatedTextAndHeadingUnderLinkOrHeadingAreDropped() {
        #expect(AXListing.isRedundantChild(role: "AXStaticText", label: "Donate", inEnclosingLabel: "Donate"))
        #expect(AXListing.isRedundantChild(role: "AXHeading", label: "Breaking news", inEnclosingLabel: "Breaking news"))
        // Inline spans inside a link or heading only repeat fragments of its label.
        #expect(AXListing.isRedundantChild(role: "AXStaticText", label: "Alan Turing", inEnclosingLabel: "Alan Turing (sculpture)"))
        #expect(AXListing.isRedundantChild(role: "AXStaticText", label: "(sculpture)", inEnclosingLabel: "Alan Turing (sculpture)"))
        // Whitespace differences (such as non-breaking spaces) still match.
        #expect(AXListing.isRedundantChild(role: "AXStaticText", label: "5k+", inEnclosingLabel: "Issues \u{00A0}(5k+)"))
        #expect(AXListing.isRedundantChild(role: "AXStaticText", label: "Issues (5k+)", inEnclosingLabel: "Issues \u{00A0}(5k+)"))
    }

    @Test func newTextAndControlsUnderLinkAreKept() {
        // Text not already in the link's label stays listed (e.g. aria-label differs from visible text).
        #expect(!AXListing.isRedundantChild(
            role: "AXStaticText",
            label: "To learn more, please view our Cookie Policy.",
            inEnclosingLabel: "More information about your privacy, opens in a new tab"
        ))
        // Case-sensitive: visible badge text like "LIVE" isn't silently dropped by "live stream".
        #expect(!AXListing.isRedundantChild(
            role: "AXStaticText",
            label: "LIVE",
            inEnclosingLabel: "link to live stream video player"
        ))
        // Interactive controls inside a link or heading are never treated as redundant text.
        #expect(!AXListing.isRedundantChild(role: "AXButton", label: "Close", inEnclosingLabel: "Close"))
        #expect(!AXListing.isRedundantChild(role: "AXLink", label: "Wikipedia", inEnclosingLabel: "Welcome to Wikipedia"))
        // Text outside any enclosing label stays listed.
        #expect(!AXListing.isRedundantChild(role: "AXStaticText", label: "Donate", inEnclosingLabel: nil))
        #expect(!AXListing.isRedundantChild(role: "AXStaticText", label: nil, inEnclosingLabel: "Donate"))
    }
}
