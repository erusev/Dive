import Carbon.HIToolbox
import Testing
@testable import Dive

struct ActionParsingTests {
    @Test func keyNames() {
        #expect(KeyMap.modifier("cmd")?.flag == .maskCommand)
        #expect(KeyMap.modifier("ctrl")?.flag == .maskControl)
        #expect(KeyMap.modifier("alt")?.flag == .maskAlternate)
        #expect(KeyMap.keyCode("n") == CGKeyCode(kVK_ANSI_N))
        #expect(KeyMap.keyCode("N") == CGKeyCode(kVK_ANSI_N))
        #expect(KeyMap.keyCode("enter") == CGKeyCode(kVK_Return))
        #expect(KeyMap.keyCode("f5") == CGKeyCode(kVK_F5))
        #expect(KeyMap.keyCode("nonsense") == nil)
    }

    /// Models send coordinates as ints, floats or strings.
    @Test func lenientNumbers() {
        #expect(ActionExecutor.number(233) == 233)
        #expect(ActionExecutor.number(233.5) == 233.5)
        #expect(ActionExecutor.number(" 233 ") == 233)
        #expect(ActionExecutor.number(nil) == nil)
    }

    @Test func findsApps() {
        #expect(ActionExecutor.applicationURL(named: "notes")?.lastPathComponent == "Notes.app")
        #expect(ActionExecutor.applicationURL(named: "System Preferences")?.lastPathComponent == "System Settings.app")
        #expect(ActionExecutor.applicationURL(named: "Finder.app")?.lastPathComponent == "Finder.app")
        #expect(ActionExecutor.applicationURL(named: "No Such App") == nil)
    }

    @Test func narratesAccessibilityCalls() {
        let press = ToolCall(name: "ax_press", arguments: #"{"ref":"e1"}"#)
        #expect(press.narration == "Clicking control")
        #expect(press.narration(axLabel: "1:1 with Alex") == "Clicking \u{201C}1:1 with Alex\u{201D}")
        // Calendar events: the title without the time
        #expect(press.narration(axLabel: "Lunch vs. work. Starts on 22 December 2026 at 11:00") == "Clicking \u{201C}Lunch vs. work\u{201D}")

        let set = ToolCall(name: "ax_set_value", arguments: #"{"ref":"e2","value":"13:00"}"#)
        #expect(set.narration == "Setting \u{201C}13:00\u{201D}")
        #expect(set.narration(axLabel: "Starts") == "Setting \u{201C}Starts\u{201D} to \u{201C}13:00\u{201D}")
    }
}
