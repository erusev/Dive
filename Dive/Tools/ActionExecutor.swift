import AppKit
import ApplicationServices
import Carbon.HIToolbox
import CoreGraphics

/// The outcome of one tool call. `message` goes back to the model as the tool result.
struct ActionResult: Sendable {
    var ok: Bool
    var message: String
    /// Where a pointer action landed, in global screen points (for logs and click ripples).
    var point: CGPoint?
    /// True when the action clicked at `point` (triggers a click ripple in the overlay).
    var didClick: Bool

    static func success(_ message: String = "ok", at point: CGPoint? = nil, clicked: Bool = false) -> ActionResult {
        ActionResult(ok: true, message: message, point: point, didClick: clicked)
    }
    static func failure(_ message: String) -> ActionResult {
        ActionResult(ok: false, message: "error: \(message)", point: nil, didClick: false)
    }
}

/// Performs the model's tool calls with synthetic mouse and keyboard events (CGEvent) and NSWorkspace.
///
/// Pointer coordinates are on the model's 0-1000 grid and are mapped through the `ScreenGeometry`
/// of the screenshot the model was looking at. Small delays between events make apps register
/// them reliably and make the pointer movement readable on video.
@MainActor
final class ActionExecutor {
    /// Called right after each mouse button event is posted (`down` true for a press), on the
    /// executor's task: lets the app react to the click itself (the on-screen pointer's press) rather
    /// than to the step's result, which comes later.
    var onButton: (@Sendable (_ down: Bool) -> Void)?

    /// Executes one call. `answer` is not handled here: the agent loop ends on it.
    func execute(_ call: ToolCall, geometry: ScreenGeometry) async -> ActionResult {
        let args = call.argumentsObject

        // Pointer tools: resolve the target first, so a missing coordinate fails before anything moves.
        var target: CGPoint?
        if HoloTools.pointerTools.contains(call.name) {
            guard let x = Self.number(args["x"]), let y = Self.number(args["y"]) else {
                return .failure("\(call.name) needs integer x and y on the 0-1000 grid")
            }
            target = geometry.screenPoint(gridX: x, gridY: y)
        }

        switch call.name {
        case "click_desktop":
            let button = (args["button"] as? String)?.lowercased() ?? "left"
            let (point, note) = checkedTarget(target!, element: args["element"] as? String)
            await click(at: point, button: button, count: 1)
            return .success(note, at: point, clicked: true)

        case "double_click_desktop":
            let (point, note) = checkedTarget(target!, element: args["element"] as? String)
            await click(at: point, button: "left", count: 2)
            return .success(note, at: point, clicked: true)

        case "move_to_desktop":
            await move(to: target!)
            return .success(at: target)

        case "write_at_desktop":
            guard let content = args["content"] as? String else { return .failure("write_at_desktop needs content") }
            await click(at: target!, button: "left", count: 1)
            try? await Task.sleep(for: .milliseconds(150))
            if let refusal = await write(content, overwrite: args["overwrite"] as? Bool ?? false,
                                         pressEnter: args["press_enter"] as? Bool ?? false) {
                return .failure(refusal)
            }
            return .success(at: target, clicked: true)

        case "write_desktop":
            guard let content = args["content"] as? String else { return .failure("write_desktop needs content") }
            if let refusal = await write(content, overwrite: args["overwrite"] as? Bool ?? false,
                                         pressEnter: args["press_enter"] as? Bool ?? false) {
                return .failure(refusal)
            }
            return .success()

        case "hotkey_desktop":
            // Usually a list (["cmd", "n"]); accept "cmd+n" too.
            let keys: [String] = (args["keys"] as? [String])
                ?? (args["keys"] as? String)?.split(separator: "+").map { String($0).trimmingCharacters(in: .whitespaces) }
                ?? []
            if let error = await hotkey(keys) { return .failure(error) }
            return .success()

        case "scroll_desktop":
            let direction = (args["direction"] as? String)?.lowercased() ?? "down"
            let notches = Int(Self.number(args["scroll_size"]) ?? 3)
            await scroll(at: target!, direction: direction, notches: max(1, min(notches, 50)))
            return .success(at: target)

        case "wait_desktop":
            let seconds = min(max(Self.number(args["seconds"]) ?? 1, 0), 10)
            try? await Task.sleep(for: .seconds(seconds))  // returns early when the run is cancelled
            return .success()

        case "open_app":
            guard let name = args["name"] as? String else { return .failure("open_app needs name") }
            return await openApp(name)

        default:
            return .failure("unknown tool \(call.name)")
        }
    }

    // MARK: - Mouse

    private let source = CGEventSource(stateID: .hidSystemState)

    /// Stamped on every event we post, so the Esc-to-abort monitor can tell the agent's own
    /// key presses (e.g. a `hotkey_desktop` with `esc`) from the user's.
    nonisolated static let eventMarker: Int64 = 0x4449_5645  // "DIVE"

    /// The point to click: the model's, or the centre of the control its description names when the
    /// point is on a different labelled control (see `TargetCheck`). The note tells the model.
    private func checkedTarget(_ point: CGPoint, element: String?) -> (CGPoint, String) {
        guard let element, let correction = TargetCheck.correction(at: point, element: element) else {
            return (point, "ok")
        }
        let missed = correction.hitLabel.map { "was on \"\($0)\"" } ?? "was not on a labelled control"
        return (correction.point, "ok: your point \(missed), so I clicked the nearby \"\(correction.label)\" you described")
    }

    private func post(_ event: CGEvent?) {
        event?.setIntegerValueField(.eventSourceUserData, value: Self.eventMarker)
        event?.post(tap: .cghidEventTap)
    }

    /// Glides the pointer to `point` over ~120 ms (an instant jump is hard to follow on video).
    func move(to point: CGPoint) async {
        let start = CGEvent(source: nil)?.location ?? point
        var previous = start
        let steps = 10
        for step in 1...steps {
            let t = Double(step) / Double(steps)
            let eased = 1 - (1 - t) * (1 - t)  // ease-out
            let p = CGPoint(x: start.x + (point.x - start.x) * eased, y: start.y + (point.y - start.y) * eased)
            postMove(to: p, delta: CGPoint(x: p.x - previous.x, y: p.y - previous.y))
            previous = p
            try? await Task.sleep(for: .milliseconds(12))
        }
        // At a screen edge, keep pushing outward for a moment, like a real mouse: an auto-hidden Dock
        // (or menu bar) only reveals when the pointer presses against the edge, which it reads from the deltas.
        let display = CGDisplayBounds(CGMainDisplayID())
        let push = CGPoint(x: point.x <= display.minX ? -4 : (point.x >= display.maxX - 1 ? 4 : 0),
                           y: point.y <= display.minY ? -4 : (point.y >= display.maxY - 1 ? 4 : 0))
        if push != .zero {
            for _ in 0..<20 {
                postMove(to: point, delta: push)
                try? await Task.sleep(for: .milliseconds(15))
            }
        }
    }

    /// A mouse-moved event with its delta fields set (synthetic events otherwise report zero movement).
    private func postMove(to point: CGPoint, delta: CGPoint) {
        let event = CGEvent(mouseEventSource: source, mouseType: .mouseMoved, mouseCursorPosition: point, mouseButton: .left)
        event?.setIntegerValueField(.mouseEventDeltaX, value: Int64(delta.x.rounded()))
        event?.setIntegerValueField(.mouseEventDeltaY, value: Int64(delta.y.rounded()))
        post(event)
    }

    func click(at point: CGPoint, button: String, count: Int) async {
        await move(to: point)
        try? await Task.sleep(for: .milliseconds(60))

        let (down, up, mouseButton): (CGEventType, CGEventType, CGMouseButton) = switch button {
        case "right": (.rightMouseDown, .rightMouseUp, .right)
        case "middle": (.otherMouseDown, .otherMouseUp, .center)
        default: (.leftMouseDown, .leftMouseUp, .left)
        }
        for clickNumber in 1...count {
            // The click state tells the app which click of a multi-click this is (2 = double click).
            for type in [down, up] {
                let event = CGEvent(mouseEventSource: source, mouseType: type, mouseCursorPosition: point, mouseButton: mouseButton)
                event?.setIntegerValueField(.mouseEventClickState, value: Int64(clickNumber))
                post(event)
                onButton?(type == down)
                try? await Task.sleep(for: .milliseconds(30))
            }
        }
    }

    private func scroll(at point: CGPoint, direction: String, notches: Int) async {
        await move(to: point)
        // One wheel notch on Linux (what Holo learned) moves about three lines.
        let lines: Int32 = 3
        let (dy, dx): (Int32, Int32) = switch direction {
        case "up": (lines, 0)
        case "left": (0, lines)
        case "right": (0, -lines)
        default: (-lines, 0)
        }
        for _ in 0..<notches {
            post(CGEvent(scrollWheelEvent2Source: source, units: .line, wheelCount: 2, wheel1: dy, wheel2: dx, wheel3: 0))
            try? await Task.sleep(for: .milliseconds(20))
        }
    }

    // MARK: - Keyboard

    /// Presses a combination: modifiers down, key down/up, modifiers up.
    /// Returns an error message for an unknown key name.
    func hotkey(_ keys: [String]) async -> String? {
        var modifiers = keys.compactMap(KeyMap.modifier)
        var flags = modifiers.reduce(CGEventFlags()) { $0.union($1.flag) }

        // After the modifiers, because which key has a character can depend on them (see KeyMap).
        let layout = KeyMap.currentLayout()
        var mainKeys: [CGKeyCode] = []
        for name in keys where KeyMap.modifier(name) == nil {
            guard let key = KeyMap.key(name, modifiers: flags, layout: layout) else {
                return "unknown key \"\(name)\""
            }
            mainKeys.append(key.keyCode)
            if key.needsShift, !flags.contains(.maskShift), let shift = KeyMap.modifier("shift") {
                modifiers.append(shift)
                flags.insert(shift.flag)
            }
        }

        // Modifier key events too, not just flags: some apps track the modifier keys themselves.
        for modifier in modifiers {
            let event = CGEvent(keyboardEventSource: source, virtualKey: modifier.keyCode, keyDown: true)
            event?.flags = flags
            post(event)
        }
        // A combination of modifiers alone (e.g. just "shift") is valid: press and release them.
        for code in mainKeys {
            for isDown in [true, false] {
                let event = CGEvent(keyboardEventSource: source, virtualKey: code, keyDown: isDown)
                event?.flags = flags
                post(event)
                try? await Task.sleep(for: .milliseconds(20))
            }
        }
        for modifier in modifiers.reversed() {
            let event = CGEvent(keyboardEventSource: source, virtualKey: modifier.keyCode, keyDown: false)
            event?.flags = []
            post(event)
        }
        try? await Task.sleep(for: .milliseconds(30))
        return nil
    }

    /// Types `text` into the focused element. Returns a refusal message instead of typing into a password field.
    func write(_ text: String, overwrite: Bool, pressEnter: Bool) async -> String? {
        if Self.focusedElementIsSecure() {
            return "the focused field is a password field; Dive never types into password fields"
        }
        // A time picker: set its value through Accessibility. Typed, "13:00" doesn't work there, and
        // the Cmd-A of `overwrite` wipes the hour (see TimeFields).
        if let field = TimeFields.focused() {
            if let time = TimeFields.parse(text), TimeFields.set(field, hour: time.hour, minute: time.minute) {
                if pressEnter { _ = await hotkey(["return"]) }
                return nil
            }
            // The app won't take the value: type it the way the picker expects, segment by segment.
            await type(text.replacingOccurrences(of: ":", with: "\t"))
            if pressEnter { _ = await hotkey(["return"]) }
            return nil
        }
        if overwrite { _ = await hotkey(["cmd", "a"]) }
        await type(text)
        if pressEnter { _ = await hotkey(["return"]) }
        return nil
    }

    /// Types any Unicode text with `CGEventKeyboardSetUnicodeString`, independent of keyboard layout.
    /// Newlines and tabs are sent as the Return and Tab keys, which apps handle more reliably.
    func type(_ text: String) async {
        // Line by line, for lists: see ListTyping.
        let lines = text.split(omittingEmptySubsequences: false) { $0 == "\n" || $0 == "\r\n" }
        for (index, line) in lines.enumerated() {
            var line = line
            if index > 0 {
                _ = await hotkey(["return"])
                if let marker = ListTyping.marker(of: line), ListTyping.marker(of: lines[index - 1]) != nil {
                    // Give the app a moment to start the next item before looking for it.
                    try? await Task.sleep(for: .milliseconds(100))
                    if ListTyping.appStartedItem() { line = line.dropFirst(marker.count) }
                }
            }
            await typeCharacters(line)
        }
    }

    private func typeCharacters(_ text: Substring) async {
        for character in text {
            if character == "\t" {
                _ = await hotkey(["tab"])
                continue
            }
            let units = Array(String(character).utf16)
            for isDown in [true, false] {
                let event = CGEvent(keyboardEventSource: source, virtualKey: 0, keyDown: isDown)
                event?.flags = []  // don't inherit a modifier the user happens to be holding
                event?.keyboardSetUnicodeString(stringLength: units.count, unicodeString: units)
                post(event)
            }
            try? await Task.sleep(for: .milliseconds(8))
        }
    }

    /// Whether the focused UI element is a secure (password) text field, per its Accessibility subrole.
    nonisolated static func focusedElementIsSecure() -> Bool {
        guard let element = AX.focusedElement() else { return false }
        return AX.string(element, kAXSubroleAttribute) == kAXSecureTextFieldSubrole
    }

    // MARK: - Apps

    private func openApp(_ name: String) async -> ActionResult {
        guard let url = Self.applicationURL(named: name) else {
            return .failure("no application named \"\(name)\"")
        }
        let configuration = NSWorkspace.OpenConfiguration()
        configuration.activates = true
        do {
            try await NSWorkspace.shared.openApplication(at: url, configuration: configuration)
            // Give the app a moment to show its window before the next screenshot.
            try? await Task.sleep(for: .milliseconds(800))
            return .success("opened \(url.deletingPathExtension().lastPathComponent)")
        } catch {
            return .failure("could not open \(name): \(error.localizedDescription)")
        }
    }

    /// Finds an app bundle by its name (case-insensitive) in the usual application folders.
    nonisolated static func applicationURL(named rawName: String) -> URL? {
        var name = rawName.trimmingCharacters(in: .whitespaces).lowercased()
        if name.hasSuffix(".app") { name = String(name.dropLast(4)) }
        if name == "system preferences" { name = "system settings" }  // renamed in macOS 13

        let folders = ["/Applications", "/System/Applications", "/System/Applications/Utilities",
                       "/Applications/Utilities", NSHomeDirectory() + "/Applications", "/System/Library/CoreServices"]
        for folder in folders {
            let entries = (try? FileManager.default.contentsOfDirectory(atPath: folder)) ?? []
            if let match = entries.first(where: { $0.lowercased() == name + ".app" }) {
                return URL(fileURLWithPath: folder).appending(path: match)
            }
        }
        return nil
    }

    // MARK: - Arguments

    /// Models sometimes send numbers as strings or floats; accept all of them.
    nonisolated static func number(_ value: Any?) -> Double? {
        switch value {
        case let number as NSNumber: number.doubleValue
        case let string as String: Double(string.trimmingCharacters(in: .whitespaces))
        default: nil
        }
    }
}
