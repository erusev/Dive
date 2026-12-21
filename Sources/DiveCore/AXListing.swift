import AppKit
import ApplicationServices

/// A short text listing of an app's windows, taken for one observation, and the controls behind it.
///
/// Controls the model can act on get a ref (`e12`); labels and event text are listed for context. Refs point
/// into this listing only and are renumbered in the next one, so keep the listing the model saw to run its calls
/// (see `AXTools`).
@MainActor
public struct AXListing {
    /// A control with a ref.
    struct Entry {
        let element: AXUIElement
        /// Its label in the listing, for narration in the overlay.
        let label: String?
        private let identity: String

        init(_ element: AXUIElement, label: String?) {
            self.element = element
            self.label = label
            identity = Self.identity(element)
        }

        /// Whether the element is still the control that was listed. Lists and tables reuse their rows for
        /// other content, and a closed popover's controls are gone.
        var isCurrent: Bool { Self.identity(element) == identity }

        /// What makes a control the one the model chose: its role and name, and the text of anything that
        /// isn't an editable field (a field's value is what the model is about to change, so it's left out).
        /// Empty when the element is gone.
        private static func identity(_ element: AXUIElement) -> String {
            guard let role = AX.string(element, kAXRoleAttribute) else { return "" }
            let editable = AX.isSettable(element)
            return [role, AX.string(element, kAXTitleAttribute) ?? "", AX.string(element, kAXDescriptionAttribute) ?? "",
                    editable ? "" : AX.string(element, kAXValueAttribute) ?? ""].joined(separator: "|")
        }
    }

    /// Cap on listed lines, so a huge window can't flood the prompt. A dense page like Hacker News
    /// takes about 11 lines per story (~370 lines for all 30 stories in a tall window), so 400 keeps
    /// a full screen of links intact while adding no cost on shorter pages.
    static let maxLines = 400

    private let appName: String
    /// One line per listed element, without the heading that `text` adds.
    public private(set) var lines: [String] = []
    /// The controls behind the refs, in ref order (`e1` = index 0).
    private(set) var entries: [Entry] = []
    /// Whether there was more to list than `maxLines`.
    public private(set) var isCut = false

    public var refCount: Int { entries.count }

    /// Lists the windows of an app (default: the frontmost one). Nil when there is nothing to list
    /// (Dive itself, or an app that exposes nothing).
    public static func capture(of target: NSRunningApplication? = nil) -> AXListing? {
        guard let app = target ?? NSWorkspace.shared.frontmostApplication,
              app.bundleIdentifier != Bundle.main.bundleIdentifier else { return nil }
        let root = AXUIElementCreateApplication(app.processIdentifier)
        var listing = AXListing(appName: app.localizedName ?? "the frontmost app")
        AX.batchingReads {
            for window in AX.children(root, kAXWindowsAttribute) {
                listing.visit(window, depth: 0, visibleArea: nil, inWebPage: false)
            }
        }
        return listing.lines.isEmpty ? nil : listing
    }

    private init(appName: String) {
        self.appName = appName
    }

    /// The listing as the model reads it.
    public var text: String {
        (["Accessibility listing of \(appName) (refs for ax_press and ax_set_value):"] + lines
            + (isCut ? ["… (listing cut)"] : [])).joined(separator: "\n")
    }

    /// The position in `entries` of a ref as the model wrote it (`e12`, `[e12]`), or nil when there is no such ref.
    func index(ofRef ref: String) -> Int? {
        guard let number = Int(ref.trimmingCharacters(in: CharacterSet(charactersIn: "eE[] "))),
              number >= 1, number <= entries.count else { return nil }
        return number - 1
    }

    /// The label of a ref's control, for narration in the overlay.
    func label(forRef ref: String) -> String? {
        index(ofRef: ref).flatMap { entries[$0].label }
    }

    // MARK: - What to list

    /// Roles that are layout only: not listed, their children are listed in their place.
    private static let transparentRoles: Set<String> = [
        "AXSplitGroup", "AXScrollArea", "AXLayoutArea", "AXLayoutItem", "AXUnknown", "AXGrid",
    ]
    /// Roles never worth listing.
    /// A table's columns hold the same cells as its rows, so listing both would show everything twice.
    private static let skippedRoles: Set<String> = ["AXImage", "AXSplitter", "AXScrollBar", "AXValueIndicator", "AXColumn"]
    /// Roles that can be pressed even when the app doesn't say so: Chrome reports no press action for a page's
    /// buttons and links. Dive clicks with the real pointer, so it doesn't need one.
    private static let pressableRoles: Set<String> = [
        "AXButton", "AXLink", "AXCheckBox", "AXRadioButton", "AXPopUpButton", "AXMenuButton", "AXTab",
    ]
    /// Roles left out when scrolled out of view. Not containers: their own frame can be wrong (Mail's message
    /// pane reports one below its window), which would hide everything in them.
    private static let hiddenWhenScrolledAway: Set<String> = ["AXRow", "AXCell", "AXStaticText", "AXButton", "AXLink"]
    /// Roles drawn on top of their window, and not cut off at its edges.
    private static let floatingRoles: Set<String> = ["AXPopover", "AXSheet", "AXMenu"]
    /// Roles whose label is built from their text children in Chromium (`AXButton` and other
    /// controls don't expose text children), so non-interactive text or heading descendants whose
    /// label adds nothing to it are redundant.
    private static let labelRepeatingRoles: Set<String> = ["AXLink", "AXHeading"]

    /// Whether a non-interactive text or heading element only repeats text already shown in an
    /// enclosing link or heading's label. Callers still visit its children so nested controls or
    /// extra text are never lost.
    static func isRedundantChild(role: String, label: String?, inEnclosingLabel enclosingLabel: String?) -> Bool {
        guard role == "AXStaticText" || role == "AXHeading",
              let label, let enclosingLabel else { return false }
        let child = normalizeWhitespace(label)
        let parent = normalizeWhitespace(enclosingLabel)
        return !child.isEmpty && parent.contains(child)
    }

    private static func normalizeWhitespace(_ text: String) -> String {
        text.components(separatedBy: .whitespacesAndNewlines)
            .filter { !$0.isEmpty }
            .joined(separator: " ")
    }

    /// Whether an element is scrolled out of `visibleArea`, where the pointer can't reach it.
    /// Collapsed frames (<= 1 pt) are handled separately so a collapsed wrapper (like a link around
    /// a block) isn't pruned along with its visible children.
    static func isScrolledAway(role: String, frame: CGRect?, visibleArea: CGRect?) -> Bool {
        guard hiddenWhenScrolledAway.contains(role), let frame, !isCollapsed(frame), let visibleArea else { return false }
        return !frame.intersects(visibleArea)
    }

    /// Whether the element explicitly reports a collapsed frame (<= 1 pt wide or tall). Chrome clips
    /// scrolled-off web elements to 0 pt on the bottom/right edges and to a 1 pt sliver on the
    /// top/left edges (whose centre would click whatever visible control sits at that edge).
    /// An unavailable frame (`nil`) is not treated as collapsed.
    static func isCollapsed(_ frame: CGRect?) -> Bool {
        guard let frame else { return false }
        return frame.width < AX.minClickableSize || frame.height < AX.minClickableSize
    }

    /// The part of the screen an element's children can show in: its window, narrowed by each scroll area.
    static func visibleArea(inside role: String, frame: CGRect?, parent: CGRect?) -> CGRect? {
        if floatingRoles.contains(role) { return nil }
        guard let frame, !isCollapsed(frame) else { return parent }
        if role == "AXWindow" { return frame }
        // A scroll area that seems to be outside its parent has a wrong frame: ignore it.
        guard role == "AXScrollArea", let parent, frame.intersects(parent) else { return parent }
        return frame.intersection(parent)
    }

    // MARK: - Walking the tree

    private mutating func visit(_ element: AXUIElement, depth: Int, rowLabel: String? = nil,
                                visibleArea parentArea: CGRect?, inWebPage: Bool, enclosingLabel: String? = nil) {
        guard !isCut else { return }
        let role = AX.string(element, kAXRoleAttribute) ?? "?"
        if Self.skippedRoles.contains(role) { return }
        let frame = AX.reportedFrame(element)
        if Self.isScrolledAway(role: role, frame: frame, visibleArea: parentArea) { return }
        let area = Self.visibleArea(inside: role, frame: frame, parent: parentArea)
        // A collapsed element (<= 1 pt) can't be clicked safely (Chrome clips scrolled-off web elements
        // to 0 pt on the bottom/right and 1 pt on the top/left), so don't list it or give it a ref --
        // but still visit its children in case a collapsed wrapper holds visible content.
        if Self.isCollapsed(frame) {
            if role == "AXPopUpButton" && inWebPage { return }
            visitChildren(of: element, depth: depth, visibleArea: area,
                          inWebPage: inWebPage || role == "AXWebArea", enclosingLabel: enclosingLabel)
            return
        }
        let label = Self.label(element, role: role)
        let pressable = Self.pressableRoles.contains(role) || AX.actionNames(element).contains("AXPress")
        let settable = AX.isSettable(element) && ["AXTextField", "AXTextArea", "AXDateTimeArea", "AXComboBox"].contains(role)

        // Listed: what the model can act on, what shows text, and the containers that give context
        // (windows, popovers, sheets, a calendar day). Anything else is layout: its children are
        // listed in its place, at the same depth.
        let isHeader = ["AXWindow", "AXPopover", "AXSheet", "AXList"].contains(role)
        // Web apps make many unnamed groups pressable; with no name, the model can't tell what one does.
        let isUnnamedGroup = role == "AXGroup" && label == nil && rowLabel == nil
        let isRedundant = !pressable && !settable
            && Self.isRedundantChild(role: role, label: label, inEnclosingLabel: enclosingLabel)
        let listed = !isUnnamedGroup && !isRedundant
            && (pressable || settable || isHeader || (label != nil && !Self.transparentRoles.contains(role)))
        if !listed {
            visitChildren(of: element, depth: depth, visibleArea: area,
                          inWebPage: inWebPage || role == "AXWebArea", enclosingLabel: enclosingLabel)
            return
        }

        guard lines.count < Self.maxLines else {
            isCut = true
            return
        }

        var line = String(repeating: "  ", count: depth)
        if pressable || settable {
            entries.append(Entry(element, label: rowLabel ?? label))
            line += "[e\(entries.count)] "
        }
        if role == "AXDateTimeArea" {
            let parts = AX.dateTimeParts(element)
            line += parts.date && parts.time ? "date/time field" : parts.time ? "time field" : "date field"
        } else {
            line += Self.shortRole(role)
        }
        // A form control is named by the label on its row ("Starts"), its value follows.
        if let rowLabel {
            line += " \"\(rowLabel)\""
            if let label { line += " = \(label)" }
        } else if let label {
            line += " \"\(label)\""
        }
        if pressable && !["AXButton", "AXPopUpButton", "AXCheckBox", "AXMenuButton", "AXRadioButton"].contains(role) {
            line += " (pressable)"
        }
        if settable { line += " (settable)" }
        lines.append(line)

        // A pressable text (a Calendar event) repeats its title and time in its children: skip them.
        if role == "AXStaticText" && pressable { return }
        // Chrome lists a page's drop-down options twice: in the page, where clicking them does nothing, and, while
        // the drop-down is open, in the menu that's really on screen. Only the menu's are worth listing.
        if role == "AXPopUpButton" && inWebPage { return }
        let childEnclosingLabel = Self.labelRepeatingRoles.contains(role) ? label : nil
        visitChildren(of: element, depth: depth + 1, visibleArea: area,
                      inWebPage: inWebPage || role == "AXWebArea", enclosingLabel: childEnclosingLabel)
    }

    /// Lists an element's children. A text that labels form controls on its row ("Starts:") goes on
    /// their lines instead of its own: apps often put the label after its fields in the tree (Calendar
    /// lists "Starts:" after the start fields, right above the end fields), which reads as the wrong field.
    private mutating func visitChildren(of element: AXUIElement, depth: Int,
                                        visibleArea: CGRect?, inWebPage: Bool, enclosingLabel: String? = nil) {
        let kids = AX.children(element)
        let labels = Self.rowLabels(kids)
        for kid in kids {
            if labels.contains(where: { $0.text == kid }) { continue }
            visit(kid, depth: depth, rowLabel: labels.first { $0.control == kid }?.label,
                  visibleArea: visibleArea, inWebPage: inWebPage, enclosingLabel: enclosingLabel)
        }
    }

    private static let formRoles: Set<String> = [
        "AXDateTimeArea", "AXTextField", "AXTextArea", "AXComboBox", "AXPopUpButton", "AXCheckBox",
    ]

    /// For each form control among `kids`, the closest text to its left on the same row.
    private static func rowLabels(_ kids: [AXUIElement]) -> [(control: AXUIElement, text: AXUIElement, label: String)] {
        let texts: [(element: AXUIElement, frame: CGRect, label: String)] = kids.compactMap { kid in
            guard AX.string(kid, kAXRoleAttribute) == "AXStaticText", !AX.actionNames(kid).contains("AXPress"),
                  let frame = AX.frame(kid), let value = AX.string(kid, kAXValueAttribute) else { return nil }
            let label = value.trimmingCharacters(in: .whitespaces).trimmingCharacters(in: CharacterSet(charactersIn: ":"))
            return label.isEmpty ? nil : (kid, frame, label)
        }
        guard !texts.isEmpty else { return [] }
        var pairs: [(control: AXUIElement, text: AXUIElement, label: String)] = []
        for kid in kids {
            guard let role = AX.string(kid, kAXRoleAttribute), formRoles.contains(role), let box = AX.frame(kid) else { continue }
            let onRow = texts.filter { abs($0.frame.midY - box.midY) < max(box.height, $0.frame.height) / 2
                && $0.frame.maxX <= box.minX + 4 }
            if let nearest = onRow.max(by: { $0.frame.maxX < $1.frame.maxX }) {
                pairs.append((kid, nearest.element, nearest.label))
            }
        }
        return pairs
    }

    private static func shortRole(_ role: String) -> String {
        switch role {
        case "AXStaticText": "text"
        case "AXTextField", "AXTextArea": "text field"
        case "AXPopUpButton": "pop-up button"
        case "AXCheckBox": "checkbox"
        case "AXRadioButton": "radio button"
        default: role.hasPrefix("AX") ? String(role.dropFirst(2)).lowercased() : role
        }
    }

    /// What the element shows or is called. Date/time fields show their date and time in local time.
    private static func label(_ element: AXUIElement, role: String) -> String? {
        if role == "AXDateTimeArea" { return TimeFields.formatted(element) }
        if role == "AXCheckBox" {
            let checked = (AX.int(element, kAXValueAttribute) ?? 0) != 0
            let title = AX.string(element, kAXTitleAttribute) ?? AX.string(element, kAXDescriptionAttribute)
            return [title, checked ? "checked" : "unchecked"].compactMap { $0 }.filter { !$0.isEmpty }.joined(separator: ", ")
        }
        var parts: [String] = []
        for attribute in [kAXTitleAttribute, kAXDescriptionAttribute, kAXValueAttribute] {
            if let text = AX.trimmedString(element, attribute), !parts.contains(text) {
                parts.append(text)
            }
        }
        guard !parts.isEmpty else { return nil }
        // Strip the invisible isolation marks Calendar wraps times in, and icon-font glyphs (private-use
        // characters), which web apps use as text and mean nothing outside their font.
        let text = parts.joined(separator: " | ").filter { character in
            character != "\u{2068}" && character != "\u{2069}"
                && character.unicodeScalars.allSatisfy { $0.properties.generalCategory != .privateUse }
        }
        guard !text.isEmpty else { return nil }
        return text.count > 160 ? String(text.prefix(160)) + "…" : text
    }
}
