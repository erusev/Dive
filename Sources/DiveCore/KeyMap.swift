import Carbon.HIToolbox
import CoreGraphics

/// Turns key names from the model (`["cmd", "shift", "n"]`) into macOS virtual key codes and modifier flags.
///
/// Character keys use ANSI (US) key positions, so a shortcut like Cmd+Z presses the key in the
/// US "Z" position; on other layouts that can be a different letter. Text is typed separately as
/// Unicode (see `ActionExecutor`) and is not affected.
public enum KeyMap {
    public struct Modifier: Sendable {
        public let keyCode: CGKeyCode
        public let flag: CGEventFlags
    }

    /// Accepts the names Holo uses on Linux and the macOS ones.
    public static func modifier(_ name: String) -> Modifier? {
        switch name.lowercased() {
        case "cmd", "command", "meta", "super", "win", "⌘": Modifier(keyCode: CGKeyCode(kVK_Command), flag: .maskCommand)
        case "option", "opt", "alt", "⌥": Modifier(keyCode: CGKeyCode(kVK_Option), flag: .maskAlternate)
        case "ctrl", "control", "⌃": Modifier(keyCode: CGKeyCode(kVK_Control), flag: .maskControl)
        case "shift", "⇧": Modifier(keyCode: CGKeyCode(kVK_Shift), flag: .maskShift)
        case "fn", "function": Modifier(keyCode: CGKeyCode(kVK_Function), flag: .maskSecondaryFn)
        default: nil
        }
    }

    public static func keyCode(_ name: String) -> CGKeyCode? {
        let key = name.lowercased()
        if let code = named[key] { return CGKeyCode(code) }
        if key.count == 1, let code = characters[key.first!] { return CGKeyCode(code) }
        if key.hasPrefix("f"), let number = Int(key.dropFirst()), (1...12).contains(number) {
            return CGKeyCode(functionKeys[number - 1])
        }
        return nil
    }

    private static let named: [String: Int] = [
        "return": kVK_Return, "enter": kVK_Return, "tab": kVK_Tab, "space": kVK_Space,
        "delete": kVK_Delete, "backspace": kVK_Delete, "forwarddelete": kVK_ForwardDelete, "del": kVK_ForwardDelete,
        "esc": kVK_Escape, "escape": kVK_Escape,
        "up": kVK_UpArrow, "down": kVK_DownArrow, "left": kVK_LeftArrow, "right": kVK_RightArrow,
        "arrowup": kVK_UpArrow, "arrowdown": kVK_DownArrow, "arrowleft": kVK_LeftArrow, "arrowright": kVK_RightArrow,
        "home": kVK_Home, "end": kVK_End, "pageup": kVK_PageUp, "pagedown": kVK_PageDown,
        "page_up": kVK_PageUp, "page_down": kVK_PageDown,
    ]

    private static let functionKeys = [kVK_F1, kVK_F2, kVK_F3, kVK_F4, kVK_F5, kVK_F6,
                                       kVK_F7, kVK_F8, kVK_F9, kVK_F10, kVK_F11, kVK_F12]

    private static let characters: [Character: Int] = [
        "a": kVK_ANSI_A, "b": kVK_ANSI_B, "c": kVK_ANSI_C, "d": kVK_ANSI_D, "e": kVK_ANSI_E, "f": kVK_ANSI_F,
        "g": kVK_ANSI_G, "h": kVK_ANSI_H, "i": kVK_ANSI_I, "j": kVK_ANSI_J, "k": kVK_ANSI_K, "l": kVK_ANSI_L,
        "m": kVK_ANSI_M, "n": kVK_ANSI_N, "o": kVK_ANSI_O, "p": kVK_ANSI_P, "q": kVK_ANSI_Q, "r": kVK_ANSI_R,
        "s": kVK_ANSI_S, "t": kVK_ANSI_T, "u": kVK_ANSI_U, "v": kVK_ANSI_V, "w": kVK_ANSI_W, "x": kVK_ANSI_X,
        "y": kVK_ANSI_Y, "z": kVK_ANSI_Z,
        "0": kVK_ANSI_0, "1": kVK_ANSI_1, "2": kVK_ANSI_2, "3": kVK_ANSI_3, "4": kVK_ANSI_4,
        "5": kVK_ANSI_5, "6": kVK_ANSI_6, "7": kVK_ANSI_7, "8": kVK_ANSI_8, "9": kVK_ANSI_9,
        "-": kVK_ANSI_Minus, "=": kVK_ANSI_Equal, "[": kVK_ANSI_LeftBracket, "]": kVK_ANSI_RightBracket,
        ";": kVK_ANSI_Semicolon, "'": kVK_ANSI_Quote, ",": kVK_ANSI_Comma, ".": kVK_ANSI_Period,
        "/": kVK_ANSI_Slash, "\\": kVK_ANSI_Backslash, "`": kVK_ANSI_Grave, " ": kVK_Space,
    ]
}
