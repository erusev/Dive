import ApplicationServices
import Foundation

/// Date and time pickers, such as the start and end times in Calendar's event editor: reading what they
/// show, reading the dates and times the model writes, and setting one from the other.
///
/// A time picker isn't a text field: it takes digits per segment with Tab between them, and Cmd+A
/// wipes the hour. Accessibility exposes it as an `AXDateTimeArea` whose value is a date, so Dive
/// names it in the focus hint and sets its value directly instead of typing.
public enum TimeFields {
    /// The focused element when it is a time-only picker, else nil.
    public static func focused() -> AXUIElement? {
        guard let element = AX.focusedElement(),
              AX.string(element, kAXRoleAttribute) == "AXDateTimeArea",
              !AX.dateTimeParts(element).date
        else { return nil }
        return element
    }

    /// The time the field shows, as `HH:mm` in the user's time zone.
    public static func displayedTime(_ element: AXUIElement) -> String? {
        guard let date = AX.date(element) else { return nil }
        let parts = Calendar.current.dateComponents([.hour, .minute], from: date)
        guard let hour = parts.hour, let minute = parts.minute else { return nil }
        return String(format: "%02d:%02d", hour, minute)
    }

    /// The value an `AXDateTimeArea` shows in local time, formatted according to which parts it displays.
    @MainActor
    static func formatted(_ element: AXUIElement) -> String? {
        guard let date = AX.date(element) else { return nil }
        let parts = AX.dateTimeParts(element)
        return parts.date && parts.time ? dateFormatter.string(from: date)
            : parts.time ? timeFormatter.string(from: date) : dayFormatter.string(from: date)
    }

    @MainActor private static func formatter(_ format: String) -> DateFormatter {
        let formatter = DateFormatter()
        formatter.dateFormat = format
        formatter.locale = Locale(identifier: "en_US_POSIX")
        return formatter
    }
    @MainActor private static let dateFormatter = formatter("EEEE yyyy-MM-dd HH:mm")
    @MainActor private static let dayFormatter = formatter("EEEE yyyy-MM-dd")
    @MainActor private static let timeFormatter = formatter("HH:mm")

    /// Merges date and/or time components into an `AXDateTimeArea`'s current value.
    /// Returns an error message on failure, or nil on success.
    static func set(_ element: AXUIElement, merging change: DateComponents) -> String? {
        guard let current = AX.date(element) else { return "could not read the field's value" }
        var merged = Calendar.current.dateComponents([.year, .month, .day, .hour, .minute], from: current)
        if let year = change.year { merged.year = year; merged.month = change.month; merged.day = change.day }
        if let hour = change.hour { merged.hour = hour; merged.minute = change.minute }
        guard let date = Calendar.current.date(from: merged) else { return "invalid date" }
        let error = AXUIElementSetAttributeValue(element, kAXValueAttribute as CFString, date as CFDate)
        return error == .success ? nil : "setting the value failed (\(error.rawValue))"
    }

    /// Sets the field to `hour:minute` on the day it already shows. Returns false when the app doesn't
    /// let Accessibility change it, so the caller can type instead.
    public static func set(_ element: AXUIElement, hour: Int, minute: Int) -> Bool {
        AX.isSettable(element) && set(element, merging: DateComponents(hour: hour, minute: minute)) == nil
    }

    /// Sets a picker to the date and/or time in `text` (see `parseDateTime`); a part left out keeps its value.
    ///
    /// Each picker saves only its own part, so a date and a time go to the date picker and the time picker
    /// next to it, whichever of the two the model named. `neighbors` are the controls to look for the other one in.
    /// Returns an error message on failure, or nil on success.
    static func set(_ element: AXUIElement, neighbors: [AXUIElement], to text: String) -> String? {
        guard let parsed = parseDateTime(text) else {
            return "could not read \"\(text)\" as a date and/or time; use \"2026-12-21\", \"13:00\" or \"2026-12-21 13:00\""
        }
        let parts = AX.dateTimeParts(element)
        func picker(showing time: Bool) -> AXUIElement? {
            if (time ? parts.time : parts.date) { return element }
            return neighbors.first {
                AX.string($0, kAXRoleAttribute) == "AXDateTimeArea"
                    && (time ? AX.dateTimeParts($0).time : AX.dateTimeParts($0).date)
            }
        }
        // Find every target before setting any, so a missing picker doesn't leave the value half changed.
        var targets: [(AXUIElement, DateComponents)] = []
        if let day = parsed.day {
            guard let target = picker(showing: false) else { return "this field has no date" }
            targets.append((target, day))
        }
        if let time = parsed.time {
            guard let target = picker(showing: true) else { return "this field has no time" }
            targets.append((target, time))
        }
        for (target, change) in targets {
            if let error = set(target, merging: change) { return error }
        }
        return nil
    }

    /// The date (year, month, day) and/or time (hour, minute) in `text`; nil when neither parses.
    static func parseDateTime(_ text: String) -> (day: DateComponents?, time: DateComponents?)? {
        let trimmed = text.trimmingCharacters(in: .whitespaces)
        var day: DateComponents?
        if let match = trimmed.firstMatch(of: /(\d{4})-(\d{1,2})-(\d{1,2})/) {
            day = DateComponents(year: Int(match.1), month: Int(match.2), day: Int(match.3))
        } else if let match = trimmed.firstMatch(of: /(\d{1,2})\.(\d{1,2})\.(\d{4})/) {
            day = DateComponents(year: Int(match.3), month: Int(match.2), day: Int(match.1))
        }
        // A time: "13:00" or "1:30 PM" (see `parse`), outside any date.
        var time: DateComponents?
        let rest = trimmed.replacing(/\d{4}-\d{1,2}-\d{1,2}|\d{1,2}\.\d{1,2}\.\d{4}/, with: "").trimmingCharacters(in: .whitespaces)
        if !rest.isEmpty {
            guard let parsed = parse(rest) else { return nil }
            time = DateComponents(hour: parsed.hour, minute: parsed.minute)
        }
        return day == nil && time == nil ? nil : (day, time)
    }

    /// Reads a time the model wrote: `13:00`, `13.00`, `13`, `1:00 PM`, `1 pm`, `1pm`. Nil for anything else.
    public static func parse(_ text: String) -> (hour: Int, minute: Int)? {
        var rest = text.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        var meridiem: String?
        for suffix in ["am", "pm", "a.m.", "p.m."] where rest.hasSuffix(suffix) {
            meridiem = String(suffix.first!)
            rest = String(rest.dropLast(suffix.count)).trimmingCharacters(in: .whitespaces)
            break
        }
        let pieces = rest.split(whereSeparator: { $0 == ":" || $0 == "." }).map(String.init)
        guard (1...2).contains(pieces.count), pieces.allSatisfy({ !$0.isEmpty && $0.allSatisfy(\.isNumber) }),
              var hour = Int(pieces[0])
        else { return nil }
        let minute = pieces.count == 2 ? Int(pieces[1]) ?? -1 : 0
        if let meridiem {
            guard (1...12).contains(hour) else { return nil }
            if meridiem == "p", hour != 12 { hour += 12 }
            if meridiem == "a", hour == 12 { hour = 0 }
        } else if pieces.count == 1, hour == 0 {
            // Bare "0" / "00" without ":" or am/pm is almost always typed into a highlighted minutes
            // segment (e.g. changing 13:30 to 13:00), not midnight. Let it fall through to typing.
            return nil
        }
        guard (0...23).contains(hour), (0...59).contains(minute) else { return nil }
        return (hour, minute)
    }
}
