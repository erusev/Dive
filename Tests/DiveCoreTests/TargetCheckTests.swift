import Testing
@testable import DiveCore

struct TargetCheckTests {
    @Test func tokensKeepSymbolsAndDropPunctuation() {
        #expect(TargetCheck.tokens("Equals (=) button") == ["equals", "=", "button"])
        #expect(TargetCheck.tokens("Multiply (×) button on Calculator") == ["multiply", "×", "button", "on", "calculator"])
        #expect(TargetCheck.tokens("Blue 'Search' button, top right") == ["blue", "search", "button", "top", "right"])
        #expect(TargetCheck.tokens("6 button") == ["6", "button"])
    }

    @Test func labelsMatchWholeWords() {
        let words = TargetCheck.tokens("6 button on Calculator")
        #expect(TargetCheck.matches(label: "6", words: words))
        #expect(!TargetCheck.matches(label: "5", words: words))
        #expect(!TargetCheck.matches(label: "", words: words))
        // Every word of the label must be there: "All Clear" is not "AC".
        #expect(!TargetCheck.matches(label: "All Clear", words: TargetCheck.tokens("AC button on Calculator")))
        #expect(TargetCheck.matches(label: "Multiply", words: TargetCheck.tokens("Multiply (×) button")))
    }

    /// Anchors name other controls; a click must never be moved onto them.
    @Test func targetWordsStopAtAnchors() {
        #expect(TargetCheck.targetWords("Blue Search button next to the Cancel button") == ["blue", "search", "button"])
        #expect(TargetCheck.targetWords("Key left of 6") == ["key"])
        #expect(TargetCheck.targetWords("6 button on Calculator") == ["6", "button", "on", "calculator"])
        #expect(!TargetCheck.matches(label: "Cancel", words: TargetCheck.targetWords("Search button next to Cancel")))
    }
}
