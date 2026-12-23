import Carbon.HIToolbox
import CoreGraphics
import Foundation

/// Turns key names from the model (`["cmd", "shift", "n"]`) into macOS virtual key codes and modifier flags.
///
/// A key code is a position on the keyboard, not a letter: the key that types "a" on a US layout types
/// "q" on a French one, where pressing it with Command would quit the app instead of selecting all. So
/// characters are looked up in the user's current keyboard layout, and the US positions are only the
/// fallback. Named keys (Return, arrows, ...) are in the same place on every layout. Text is typed
/// separately as Unicode (see `ActionExecutor`) and doesn't go through here.
enum KeyMap {
    struct Modifier: Sendable {
        let keyCode: CGKeyCode
        let flag: CGEventFlags
    }

    /// Accepts the names Holo uses on Linux and the macOS ones.
    static func modifier(_ name: String) -> Modifier? {
        switch name.lowercased() {
        case "cmd", "command", "meta", "super", "win", "⌘": Modifier(keyCode: CGKeyCode(kVK_Command), flag: .maskCommand)
        case "option", "opt", "alt", "⌥": Modifier(keyCode: CGKeyCode(kVK_Option), flag: .maskAlternate)
        case "ctrl", "control", "⌃": Modifier(keyCode: CGKeyCode(kVK_Control), flag: .maskControl)
        case "shift", "⇧": Modifier(keyCode: CGKeyCode(kVK_Shift), flag: .maskShift)
        case "fn", "function": Modifier(keyCode: CGKeyCode(kVK_Function), flag: .maskSecondaryFn)
        default: nil
        }
    }

    struct Key: Equatable, Sendable {
        let keyCode: CGKeyCode
        /// The layout has this character on the key's Shift level, so Shift must be pressed too.
        var needsShift = false
    }

    /// The key to press for `name` together with `modifiers`, on `layout` (see `currentLayout`).
    static func key(_ name: String, modifiers: CGEventFlags, layout: Data?) -> Key? {
        guard let fallback = keyCode(name) else { return nil }
        let character = name.lowercased()
        guard let layout, character.count == 1 else { return Key(keyCode: fallback) }

        // Holding Command can change what a layout types: "Dvorak - QWERTY ⌘" goes back to QWERTY, and
        // Cyrillic and Greek layouts give Latin letters. Apps match shortcuts against those characters,
        // so that is the level to search. Without Command, search what the keys normally type, with the
        // Command level last: it is where a non-Latin layout has the "c" of Ctrl+C.
        //
        // The second Command level is Shift alone, not Command and Shift: German has "/" on Shift+7, but on
        // the "?" key when both are held, and pressing that one could open the Help menu (Cmd+?).
        let levels = modifiers.contains(.maskCommand)
            ? [cmdKey, shiftKey]
            : [0, shiftKey, cmdKey]
        for level in levels {
            guard let code = keyCode(typing: character, in: layout, modifiers: level) else { continue }
            var needsShift = level & shiftKey != 0
            // French, Czech and some other layouts type digits with Shift, but their users press Cmd+1
            // without it, and with it the shortcut would be a different one (Cmd+Shift+3 is a screenshot).
            // Pressed alone, a digit does need Shift: otherwise "1" types "&".
            if character.first!.isNumber, !modifiers.isDisjoint(with: [.maskCommand, .maskAlternate, .maskControl]) {
                needsShift = false
            }
            return Key(keyCode: code, needsShift: needsShift)
        }
        // Not on this layout (e.g. "[" on a French one, which needs Option).
        return Key(keyCode: fallback)
    }

    /// The layout data of the keyboard layout in use, or nil if it has none. With an input method (e.g.
    /// Japanese), it is the layout underneath it. Read it for every key press rather than keeping it:
    /// people switch layouts, and macOS can switch them per document.
    ///
    /// On the main actor because Text Input Sources functions must be called on the main thread.
    @MainActor static func currentLayout() -> Data? {
        guard let source = TISCopyCurrentKeyboardLayoutInputSource()?.takeRetainedValue() else { return nil }
        return layoutData(of: source)
    }

    /// Separate from `currentLayout` so that tests can load layouts that aren't in use.
    @MainActor static func layoutData(of source: TISInputSource) -> Data? {
        guard let data = TISGetInputSourceProperty(source, kTISPropertyUnicodeKeyLayoutData) else { return nil }
        return Unmanaged<CFData>.fromOpaque(data).takeUnretainedValue() as Data
    }

    /// The key that types `character` in `layout` while `modifiers` (Carbon ones, e.g. `cmdKey`) are held.
    private static func keyCode(typing character: String, in layout: Data, modifiers: Int) -> CGKeyCode? {
        // Only the main block of keys. The number pad has digits too, and on a layout that types digits
        // with Shift it would be found first, but apps can treat its keys differently.
        (0...CGKeyCode(kVK_ANSI_Grave)).first { self.character(for: $0, in: layout, modifiers: modifiers) == character }
    }

    /// What pressing a key types in `layout` while `modifiers` (Carbon ones) are held.
    static func character(for keyCode: CGKeyCode, in layout: Data, modifiers: Int) -> String? {
        layout.withUnsafeBytes { bytes in
            guard let keyboardLayout = bytes.bindMemory(to: UCKeyboardLayout.self).baseAddress else { return nil }
            var deadKeyState: UInt32 = 0
            var length = 0
            var units = [UniChar](repeating: 0, count: 4)
            // `modifiers >> 8` is the format UCKeyTranslate documents. The keyboard type matters because
            // European (ISO) keyboards have two keys swapped. Without the dead keys option, a key that
            // waits for the next letter (an accent) would type nothing here.
            let status = UCKeyTranslate(keyboardLayout, keyCode, UInt16(kUCKeyActionDown), UInt32(modifiers >> 8),
                                        UInt32(LMGetKbdType()), OptionBits(kUCKeyTranslateNoDeadKeysMask),
                                        &deadKeyState, units.count, &length, &units)
            return status == noErr ? String(utf16CodeUnits: units, count: length) : nil
        }
    }

    /// The key code for `name` on a US layout.
    static func keyCode(_ name: String) -> CGKeyCode? {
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
