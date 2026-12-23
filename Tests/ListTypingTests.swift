import Testing
@testable import Dive

struct ListTypingTests {
    @Test func findsTheMarker() {
        let cases: [(Substring, Substring?)] = [
            ("- Wallet", "- "), ("* Wallet", "* "), ("• Wallet", "• "), ("  - Wallet", "  - "), ("12. Wallet", "12. "),
            ("1) Wallet", "1) "), ("Wallet", nil), ("-5 degrees", nil), ("2026 plans", nil), ("3.5 km", nil), ("", nil),
        ]
        for (line, marker) in cases { #expect(ListTyping.marker(of: line) == marker, "\(line)") }
    }

    private func started(_ text: String) -> Bool { ListTyping.appStartedItem(text: text, caret: text.utf16.count) }

    @Test func seesTheAppContinuingTheList() {
        #expect(started("Packing list\nPassport\n"))        // Notes: the marker is formatting, not text
        #expect(started("Packing list\n- Passport\n- "))    // an editor that types the next marker
        // the caret isn't at the end, and what's before it isn't one UTF-16 unit per character
        #expect(ListTyping.appStartedItem(text: "🧳\nPassport\n\nMore", caret: 12))
    }

    @Test func leavesPlainTextAlone() {
        #expect(!started("Packing list\n- Passport\n"))
        #expect(!started(""))
        #expect(!started("\n\n"))
        #expect(!ListTyping.appStartedItem(text: "short", caret: 99))
    }
}
