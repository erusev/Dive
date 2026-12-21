import AppKit
import ApplicationServices
import CoreGraphics

/// Two short facts added to each observation, for things the model misses in a screenshot:
/// whether its last action changed anything, and which element has keyboard focus.
///
/// Seen in runs: after creating a note, the model clicked the already-focused empty note body
/// again and again. Each click left the screen identical, and the text cursor is too thin to see,
/// so nothing told it the note was ready for typing.
public enum ScreenHints {
    // MARK: - Did the screen change?

    /// A small grayscale copy of a screenshot, for comparing two of them cheaply.
    public struct Thumbnail: Sendable {
        let pixels: [UInt8]
        let width: Int
        let height: Int
    }

    /// 640 px wide: a toggled checkbox (16 pt) changes about 25 pixels, a blinking text cursor about 6.
    static let thumbnailWidth = 640
    /// The menu bar is left out of the comparison: its clock changes on its own.
    static let skippedTopFraction = 0.04
    /// A pixel counts as changed when its gray level moves more than this (out of 255).
    static let pixelThreshold = 24
    /// The screen counts as unchanged when at most this many pixels changed: enough to ignore a
    /// blinking text cursor, too few for any real control change.
    static let maxChangedPixels = 12

    public static func thumbnail(_ image: CGImage) -> Thumbnail? {
        let width = thumbnailWidth
        let height = max(1, Int(Double(image.height) * Double(width) / Double(image.width)))
        var pixels = [UInt8](repeating: 0, count: width * height)
        let drawn = pixels.withUnsafeMutableBytes { buffer -> Bool in
            guard let context = CGContext(data: buffer.baseAddress, width: width, height: height, bitsPerComponent: 8,
                                          bytesPerRow: width, space: CGColorSpaceCreateDeviceGray(),
                                          bitmapInfo: CGImageAlphaInfo.none.rawValue)
            else { return false }
            context.interpolationQuality = .medium
            context.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
            return true
        }
        return drawn ? Thumbnail(pixels: pixels, width: width, height: height) : nil
    }

    /// Whether two screenshots show the same screen (menu bar aside).
    public static func isUnchanged(_ a: Thumbnail, _ b: Thumbnail) -> Bool {
        guard a.width == b.width, a.height == b.height else { return false }
        // Rows are stored top first, so the menu bar is the first rows.
        let start = Int(Double(a.height) * skippedTopFraction) * a.width
        var changed = 0
        for index in start..<a.pixels.count where abs(Int(a.pixels[index]) - Int(b.pixels[index])) > pixelThreshold {
            changed += 1
            if changed > maxChangedPixels { return false }
        }
        return true
    }

    // MARK: - What has keyboard focus?

    /// Roles that take typed text. Focus is only reported for these: that is when it helps (typing
    /// will work), and other roles produced lines like `unknown "Edit field"` in Calculator that made
    /// the model try to "focus" the window first.
    static let textRoles: Set<String> = [kAXTextFieldRole, kAXTextAreaRole, kAXComboBoxRole]

    /// One line naming the focused text input and its app, e.g. `text area in Notes` or
    /// `text field "Search" in Safari`; nil when focus is not on a text input. Never includes the field's contents.
    public static func focusDescription() -> String? {
        // A time picker takes typed digits too, but not like a text field: say what it is and how to change it.
        if let field = TimeFields.focused() {
            let shown = TimeFields.displayedTime(field).map { " showing \($0)" } ?? ""
            return "time field\(shown) -- to change it, write the new time, e.g. \"13:00\""
        }
        guard let element = AX.focusedElement(),
              let role = AX.trimmedString(element, kAXRoleAttribute),
              textRoles.contains(role) else { return nil }

        var kind = AX.trimmedString(element, kAXRoleDescriptionAttribute) ?? "text input"
        if AX.trimmedString(element, kAXSubroleAttribute) == kAXSecureTextFieldSubrole { kind = "password field" }
        var line = kind
        // A short name helps tell fields apart; long ones are usually content, not names.
        let name = AX.trimmedString(element, kAXTitleAttribute)
            ?? AX.trimmedString(element, kAXDescriptionAttribute)
            ?? AX.trimmedString(element, kAXPlaceholderValueAttribute)
        if let name, name.count <= 40 {
            line += " \"\(name)\""
        }
        var pid: pid_t = 0
        if AXUIElementGetPid(element, &pid) == .success,
           let app = NSRunningApplication(processIdentifier: pid)?.localizedName {
            line += " in \(app)"
        }
        return line
    }
}
