import ApplicationServices
import Foundation

/// Typing a list the way a person does: many apps (Notes, Pages, Word, ...) turn a line that starts
/// with "- " or "1. " into a list item, and start the next item by themselves on Return. The model
/// writes the marker on every line, so typing its text as is would give "– - Wallet".
///
/// Whether the app did it is read back through Accessibility after Return, not guessed per app: a plain
/// text editor doesn't continue lists, and there every marker has to be typed.
enum ListTyping {
    /// The list marker `line` starts with, spaces included ("- ", "  * ", "12. "); nil if it has none.
    static func marker(of line: Substring) -> Substring? {
        line.prefixMatch(of: /[ \t]*(?:[-*•–]|\d{1,3}[.)])[ \t]+/)?.output
    }

    /// Whether the app has already started a list item at the insertion point, given that the line above
    /// it was typed with a marker. `caret` counts UTF-16 units, as Accessibility does.
    ///
    /// Apps show it in one of two ways:
    /// - the marker isn't part of the text (Notes): the line above no longer starts with one
    /// - it is (editors that insert "- " themselves): the new line already has one before the caret
    static func appStartedItem(text: String, caret: Int) -> Bool {
        let units = Array(text.utf16)
        guard caret > 0, caret <= units.count else { return false }
        let lines = String(decoding: units[..<caret], as: UTF16.self)
            .split(separator: "\n", omittingEmptySubsequences: false)
        // No line above, or an empty one: not the state right after a typed item, so don't guess.
        guard lines.count >= 2, let current = lines.last, !lines[lines.count - 2].isEmpty else { return false }
        if marker(of: current) != nil { return true }
        return current.isEmpty && marker(of: lines[lines.count - 2]) == nil
    }

    /// `appStartedItem` for the focused element; false when it doesn't tell its text or caret.
    static func appStartedItem() -> Bool {
        guard let element = AX.focusedElement(),
              let text = AX.string(element, kAXValueAttribute),
              let ref = AX.value(element, kAXSelectedTextRangeAttribute),
              CFGetTypeID(ref) == AXValueGetTypeID() else { return false }
        var range = CFRange()
        guard AXValueGetValue(ref as! AXValue, .cfRange, &range) else { return false }
        return appStartedItem(text: text, caret: range.location)
    }
}
