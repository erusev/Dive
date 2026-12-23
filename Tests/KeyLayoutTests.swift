import Carbon.HIToolbox
import Foundation
import Testing
@testable import Dive

/// Shortcuts on layouts other than US. The layouts' data is loaded from macOS, which has all of them
/// whether or not they are enabled, so nothing here changes the Mac's own layout.
@MainActor
struct KeyLayoutTests {
    struct Expected: Sendable {
        let layout: String
        /// The key each shortcut should press, by its US name: on French, Cmd-A is the US "Q" key.
        let keys: [String: Int]
    }

    nonisolated private static let sameAsUS = ["a": kVK_ANSI_A, "z": kVK_ANSI_Z, "q": kVK_ANSI_Q, "1": kVK_ANSI_1, ",": kVK_ANSI_Comma]
    nonisolated private static let azerty = ["a": kVK_ANSI_Q, "z": kVK_ANSI_W, "q": kVK_ANSI_A, "1": kVK_ANSI_1, ",": kVK_ANSI_M]
    nonisolated private static let qwertz = ["a": kVK_ANSI_A, "z": kVK_ANSI_Y, "q": kVK_ANSI_Q, "1": kVK_ANSI_1, ",": kVK_ANSI_Comma]

    nonisolated static let expected = [
        Expected(layout: "US", keys: sameAsUS),
        Expected(layout: "French", keys: azerty),
        Expected(layout: "French-PC", keys: azerty),
        Expected(layout: "ABC-AZERTY", keys: azerty),
        Expected(layout: "German", keys: qwertz),
        // Types digits with Shift, like French, but has German's letters.
        Expected(layout: "Czech", keys: qwertz),
        Expected(layout: "Dvorak", keys: ["a": kVK_ANSI_A, "z": kVK_ANSI_Slash, "q": kVK_ANSI_X, "1": kVK_ANSI_1, ",": kVK_ANSI_W]),
        // QWERTY while Command is held.
        Expected(layout: "DVORAK-QWERTYCMD", keys: sameAsUS),
        // Latin letters while Command is held.
        Expected(layout: "Bulgarian", keys: sameAsUS),
        Expected(layout: "Bulgarian-Phonetic", keys: sameAsUS),
        Expected(layout: "Russian", keys: sameAsUS),
        Expected(layout: "Greek", keys: sameAsUS),
    ]

    @Test(arguments: expected) func commandShortcuts(_ expected: Expected) throws {
        let layout = try load(expected.layout)
        for (name, code) in expected.keys {
            // No Shift for any of them, the digit on French and Czech included.
            #expect(KeyMap.key(name, modifiers: .maskCommand, layout: layout) == KeyMap.Key(keyCode: CGKeyCode(code)),
                    "Cmd+\(name) on \(expected.layout)")
        }
    }

    /// The bug: Cmd-A used to press the US "A" key, which is Cmd-Q in French, and German's Cmd-Z was Cmd-Y.
    @Test func usPositionsAreOtherLettersElsewhere() throws {
        let a = try #require(KeyMap.keyCode("a")), z = try #require(KeyMap.keyCode("z"))
        #expect(KeyMap.character(for: a, in: try load("French"), modifiers: cmdKey) == "q")
        #expect(KeyMap.character(for: z, in: try load("German"), modifiers: cmdKey) == "y")
    }

    @Test func shiftOnlyWhereNeeded() throws {
        let french = try load("French"), german = try load("German")
        // Alone, French "1" needs Shift, or it types "&".
        #expect(KeyMap.key("1", modifiers: [], layout: french) == .init(keyCode: CGKeyCode(kVK_ANSI_1), needsShift: true))
        #expect(KeyMap.key("a", modifiers: [], layout: french) == .init(keyCode: CGKeyCode(kVK_ANSI_Q)))
        // German "/" is Shift+7; without Shift it would be Cmd+7.
        #expect(KeyMap.key("/", modifiers: .maskCommand, layout: german) == .init(keyCode: CGKeyCode(kVK_ANSI_7), needsShift: true))
    }

    /// Without Command: "Dvorak - QWERTY ⌘" stays Dvorak, and Ctrl+C still works in Cyrillic.
    @Test func controlShortcuts() throws {
        #expect(KeyMap.key("c", modifiers: .maskControl, layout: try load("DVORAK-QWERTYCMD"))?.keyCode == CGKeyCode(kVK_ANSI_I))
        #expect(KeyMap.key("c", modifiers: .maskControl, layout: try load("Bulgarian"))?.keyCode == CGKeyCode(kVK_ANSI_C))
    }

    @Test func fallsBackToUSPositions() throws {
        let french = try load("French")
        #expect(KeyMap.key("a", modifiers: .maskCommand, layout: nil)?.keyCode == CGKeyCode(kVK_ANSI_A))
        #expect(KeyMap.key("[", modifiers: .maskCommand, layout: french)?.keyCode == CGKeyCode(kVK_ANSI_LeftBracket))
        #expect(KeyMap.key("return", modifiers: [], layout: french) == .init(keyCode: CGKeyCode(kVK_Return)))
        #expect(KeyMap.key("nonsense", modifiers: [], layout: french) == nil)
    }

    /// Whatever layout this Mac is using, it can be read, and Cmd-A finds a key that types "a".
    @Test func readsCurrentLayout() throws {
        let layout = try #require(KeyMap.currentLayout())
        let key = try #require(KeyMap.key("a", modifiers: .maskCommand, layout: layout))
        #expect(KeyMap.character(for: key.keyCode, in: layout, modifiers: cmdKey) == "a")
    }

    /// Reports the test as skipped, rather than passed, if this version of macOS doesn't have the layout.
    private func load(_ name: String) throws -> Data {
        let filter = [kTISPropertyInputSourceID: "com.apple.keylayout.\(name)"] as CFDictionary
        let sources = TISCreateInputSourceList(filter, true)?.takeRetainedValue() as? [TISInputSource]
        guard let source = sources?.first, let data = KeyMap.layoutData(of: source) else {
            try Test.cancel("macOS has no \(name) layout")
        }
        return data
    }
}
