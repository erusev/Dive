import CoreGraphics
import Testing
@testable import DiveCore

struct ScreenHintsTests {
    /// A 1280x827 white screenshot with optional black rectangles (top-left origin).
    private func screen(_ rects: [CGRect] = []) -> CGImage {
        let width = 1280, height = 827
        let context = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
                                space: CGColorSpaceCreateDeviceGray(), bitmapInfo: CGImageAlphaInfo.none.rawValue)!
        context.setFillColor(gray: 1, alpha: 1)
        context.fill(CGRect(x: 0, y: 0, width: width, height: height))
        context.setFillColor(gray: 0, alpha: 1)
        for rect in rects {
            context.fill(CGRect(x: rect.minX, y: CGFloat(height) - rect.maxY, width: rect.width, height: rect.height))
        }
        return context.makeImage()!
    }

    private func unchanged(_ a: CGImage, _ b: CGImage) -> Bool {
        ScreenHints.isUnchanged(ScreenHints.thumbnail(a)!, ScreenHints.thumbnail(b)!)
    }

    @Test func identicalScreensAreUnchanged() {
        #expect(unchanged(screen(), screen()))
    }

    /// A checkbox is about 10 px in a 1280 px screenshot; toggling it must count as a change.
    @Test func smallControlChangeIsAChange() {
        #expect(!unchanged(screen(), screen([CGRect(x: 600, y: 400, width: 10, height: 10)])))
    }

    /// The menu bar clock ticks on its own.
    @Test func menuBarChangeIsIgnored() {
        #expect(unchanged(screen(), screen([CGRect(x: 1200, y: 4, width: 40, height: 10)])))
    }

    /// A blinking text cursor, drawn thick: 2 px wide and 11 px tall at this size.
    @Test func blinkingCursorIsIgnored() {
        #expect(unchanged(screen(), screen([CGRect(x: 346, y: 190, width: 2, height: 11)])))
    }
}

struct TimeFieldsTests {
    @Test func parsesTheWaysAModelWritesATime() {
        let cases: [(String, Int, Int)] = [
            ("13:00", 13, 0), ("13.30", 13, 30), ("00:00", 0, 0), ("13", 13, 0), ("1:00 PM", 13, 0),
            ("1pm", 13, 0), ("12 am", 0, 0), ("12:15 p.m.", 12, 15),
        ]
        for (text, hour, minute) in cases {
            let time = TimeFields.parse(text)
            #expect(time?.hour == hour && time?.minute == minute, "\(text)")
        }
    }

    @Test func rejectsWhatIsNotATime() {
        for text in ["Lunch with Sam", "25:00", "13 pm", "13:75", "", "00", "0"] {
            #expect(TimeFields.parse(text) == nil, "\(text)")
        }
    }
}
