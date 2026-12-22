import Foundation

/// The tools we advertise to the model, in OpenAI function-calling format.
///
/// Names and argument shapes mirror what Holo4 emits in H Company's published trajectories
/// (`Hcompany/trajectories` on Hugging Face): `click_desktop`, `write_at_desktop`, `hotkey_desktop`, ...
/// Pointer coordinates are integers on a 0-1000 grid over the screenshot, origin top-left.
/// `open_app` is our own addition (macOS-specific, faster than clicking through the Dock or Spotlight), and so are
/// `ax_press` and `ax_set_value`, which act on controls by name (see `AXTools`).
enum HoloTools {
    /// JSON-schema helpers to keep the definitions below readable.
    private static func string(_ description: String) -> [String: Any] {
        ["type": "string", "description": description]
    }
    private static func integer(_ description: String) -> [String: Any] {
        ["type": "integer", "description": description]
    }
    private static func boolean(_ description: String) -> [String: Any] {
        ["type": "boolean", "description": description]
    }
    private static func function(_ name: String, _ description: String,
                                 _ properties: [String: Any], required: [String]) -> [String: Any] {
        [
            "type": "function",
            "function": [
                "name": name,
                "description": description,
                "parameters": ["type": "object", "properties": properties, "required": required],
            ] as [String: Any],
        ]
    }

    // Computed (not stored) because [String: Any] is not Sendable under strict concurrency.
    private static var element: [String: Any] { string("Unique description of the target UI element: its visible text, position and anchors") }
    private static var x: [String: Any] { integer("X coordinate as integer in [0, 1000]") }
    private static var y: [String: Any] { integer("Y coordinate as integer in [0, 1000]") }
    private static var ref: [String: Any] { string("Ref from the listing, e.g. \"e12\"") }

    /// Every tool, in the order the model sees them. With `accessibility`, observations carry a listing of the
    /// app's controls: the tools that act on it are added, and the click tools point to them.
    static func all(accessibility: Bool) -> [[String: Any]] {
        let clickDescription = accessibility
            ? "Click at (x, y) coordinates. Only use for targets without a ref in the accessibility listing (empty space, unlisted custom widgets, images)"
            : "Click at (x, y) coordinates"
        let doubleClickDescription = accessibility
            ? "Double-click at (x, y) coordinates. Only use for targets without a ref in the accessibility listing (e.g. an empty calendar slot); listed events open with ax_press"
            : "Double-click at (x, y) coordinates"
        return [
        function("click_desktop", clickDescription,
                 ["element": element, "x": x, "y": y,
                  "button": ["type": "string", "enum": ["left", "right", "middle"],
                             "description": "Mouse button, default left"] as [String: Any]],
                 required: ["element", "x", "y"]),
        function("double_click_desktop", doubleClickDescription,
                 ["element": element, "x": x, "y": y],
                 required: ["element", "x", "y"]),
        function("move_to_desktop", "Move the pointer to (x, y) without clicking, e.g. to reveal a hidden Dock or a submenu",
                 ["element": element, "x": x, "y": y],
                 required: ["element", "x", "y"]),
        function("write_at_desktop", "Click a text field at (x, y), then type text into it",
                 ["element": element, "x": x, "y": y,
                  "content": string("Text to type"),
                  "overwrite": boolean("Select all existing text first so the new text replaces it"),
                  "press_enter": boolean("Press Return after typing")],
                 required: ["element", "x", "y", "content"]),
        function("write_desktop", "Type text into the focused element",
                 ["content": string("Text to type"),
                  "overwrite": boolean("Select all existing text first so the new text replaces it"),
                  "press_enter": boolean("Press Return after typing")],
                 required: ["content"]),
        function("hotkey_desktop", "Press a key or key combination",
                 ["keys": ["type": "array", "items": ["type": "string"],
                           "description": "Keys pressed together, modifiers first, e.g. [\"cmd\", \"n\"] or [\"return\"]"] as [String: Any]],
                 required: ["keys"]),
        function("scroll_desktop", "Scroll at (x, y)",
                 ["element": element, "x": x, "y": y,
                  "direction": ["type": "string", "enum": ["up", "down", "left", "right"]] as [String: Any],
                  "scroll_size": integer("How far to scroll, in wheel notches")],
                 required: ["element", "x", "y", "direction", "scroll_size"]),
        function("wait_desktop", "Wait for the screen to settle, then take a new screenshot",
                 ["seconds": integer("Seconds to wait")],
                 required: ["seconds"]),
        function("open_app", "Launch or activate a macOS application by name",
                 ["name": string("Application name as shown in Finder, e.g. \"Notes\" or \"System Settings\"")],
                 required: ["name"]),
        function("answer", "Provide a final answer and end the task. Use it to report success or why the task cannot be done",
                 ["content": string("The answer content")],
                 required: ["content"]),
        ] + (accessibility ? accessibilityDefinitions : [])
    }

    private static var accessibilityDefinitions: [[String: Any]] { [
        function("ax_press", "Click a control by its ref from the accessibility listing in the latest observation (links, buttons, events, pop-up buttons, checkboxes, tabs). Prefer this over click_desktop whenever the target has a ref. Events open their editor",
                 ["ref": ref],
                 required: ["ref"]),
        function("ax_set_value", "Click a field by its ref, then set its value from the accessibility listing in the latest observation. Text fields take text. Date/time fields take a date (\"2026-12-21\"), a time (\"13:00\"), or both (\"2026-12-21 13:00\"); a part you leave out keeps its current value",
                 ["ref": ref, "value": string("The new value")],
                 required: ["ref", "value"]),
    ] }

    /// Tool names whose `x`/`y` arguments are pointer coordinates.
    static let pointerTools: Set<String> = [
        "click_desktop", "double_click_desktop", "move_to_desktop", "write_at_desktop", "scroll_desktop",
    ]

    /// Tool names that act on a ref from the accessibility listing; `AXTools` runs these.
    static let accessibilityTools: Set<String> = ["ax_press", "ax_set_value"]
}

extension ToolCall {
    /// A short present-tense description for the console and the overlay, e.g. "Clicking “Total”".
    var narration: String { narration(axLabel: nil) }

    func narration(axLabel: String?) -> String {
        let args = argumentsObject
        let element = (args["element"] as? String).map { "\u{201C}\(Self.shorten($0))\u{201D}" } ?? ""
        switch name {
        case "click_desktop":
            return (args["button"] as? String == "right" ? "Right-clicking " : "Clicking ") + element
        case "double_click_desktop": return "Double-clicking \(element)"
        case "move_to_desktop": return "Pointing at \(element)"
        case "write_at_desktop", "write_desktop":
            return "Typing \u{201C}\(Self.shorten(args["content"] as? String ?? ""))\u{201D}"
        case "hotkey_desktop":
            let keys = (args["keys"] as? [String])?.joined(separator: "+") ?? (args["keys"] as? String ?? "")
            return "Pressing \(keys)"
        case "scroll_desktop": return "Scrolling \(args["direction"] as? String ?? "down")"
        case "wait_desktop": return "Waiting"
        case "open_app": return "Opening \(args["name"] as? String ?? "an app")"
        case "ax_press":
            if let axLabel { return "Clicking \u{201C}\(Self.shorten(Self.eventTitle(axLabel)))\u{201D}" }
            return "Clicking control"
        case "ax_set_value":
            let value = Self.shorten(args["value"] as? String ?? "")
            if let axLabel { return "Setting \u{201C}\(Self.shorten(axLabel, limit: 28))\u{201D} to \u{201C}\(value)\u{201D}" }
            return "Setting \u{201C}\(value)\u{201D}"
        case "answer": return "Done"
        default: return name
        }
    }

    /// Calendar labels an event with its title and then its time ("1:1 with Alex. Starts on 22 December 2026
    /// at 11:00..."), too long for the overlay, which cut it off mid-date. Keeps the title; other labels are unchanged.
    private static func eventTitle(_ label: String) -> String {
        guard let time = label.range(of: ". Starts on ") else { return label }
        return String(label[..<time.lowerBound])
    }

    private static func shorten(_ text: String, limit: Int = 48) -> String {
        let oneLine = text.replacingOccurrences(of: "\n", with: " ")
        return oneLine.count > limit ? oneLine.prefix(limit - 1) + "…" : oneLine
    }
}
