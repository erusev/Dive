import Foundation
import Testing
@testable import DiveCore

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

    // MARK: - Dates, with or without a time

    @Test func dateOnly() {
        let parsed = TimeFields.parseDateTime("2026-12-21")
        #expect(parsed?.day == DateComponents(year: 2026, month: 12, day: 21))
        #expect(parsed?.time == nil)
    }

    @Test func timeOnly() {
        let parsed = TimeFields.parseDateTime("13:00")
        #expect(parsed?.day == nil)
        #expect(parsed?.time == DateComponents(hour: 13, minute: 0))
    }

    @Test func dateAndTime() {
        let parsed = TimeFields.parseDateTime("2026-12-21 13:00")
        #expect(parsed?.day == DateComponents(year: 2026, month: 12, day: 21))
        #expect(parsed?.time == DateComponents(hour: 13, minute: 0))
        #expect(TimeFields.parseDateTime("21.12.2026 1:30 PM")?.time == DateComponents(hour: 13, minute: 30))
    }

    @Test func nonsenseIsRejected() {
        #expect(TimeFields.parseDateTime("next Monday") == nil)
    }
}
