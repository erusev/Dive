import ApplicationServices
import Foundation

/// Time pickers, such as the start and end times in Calendar's event editor.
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

    /// Sets the field to `hour:minute` on the day it already shows. Returns false when the app doesn't
    /// let Accessibility change it, so the caller can type instead.
    public static func set(_ element: AXUIElement, hour: Int, minute: Int) -> Bool {
        guard AX.isSettable(element),
              let current = AX.date(element),
              let date = Calendar.current.date(bySettingHour: hour, minute: minute, second: 0, of: current)
        else { return false }
        return AXUIElementSetAttributeValue(element, kAXValueAttribute as CFString, date as CFDate) == .success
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
