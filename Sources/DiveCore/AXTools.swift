import AppKit
import ApplicationServices

/// Lets the model act on controls by name through the Accessibility API,
/// alongside the pointer tools. On by default; `AgentConfig.accessibility` turns it off.
///
/// Each observation carries a short text listing of the frontmost app's windows: controls the model
/// can act on get a ref (`e12`), and labels and event text are listed for context. `ax_press` clicks
/// a control by ref with the real pointer; `ax_set_value` clicks a field and types text or sets a
/// date/time picker. Refs point into the latest listing only and are renumbered every step.
@MainActor
public enum AXTools {
    private struct Entry {
        let element: AXUIElement
        let identity: String
        let label: String?
    }

    /// The elements behind the refs of the latest listing, in ref order (`e1` = index 0).
    private static var entries: [Entry] = []

    /// Cap on listed lines, so a huge window can't flood the prompt. A dense page like Hacker News
    /// takes about 11 lines per story (~370 lines for all 30 stories in a tall window), so 400 keeps
    /// a full screen of links intact while adding no cost on shorter pages.
    static let maxLines = 400

    public static var definitions: [[String: Any]] { [
        HoloTools.function(
            "ax_press",
            "Click a control by its ref from the accessibility listing in the latest observation (links, buttons, events, pop-up buttons, checkboxes, tabs). Prefer this over click_desktop whenever the target has a ref. Events open their editor",
            ["ref": ["type": "string", "description": "Ref from the listing, e.g. \"e12\""]],
            required: ["ref"]
        ),
        HoloTools.function(
            "ax_set_value",
            "Click a field by its ref, then set its value from the accessibility listing in the latest observation. Text fields take text. Date/time fields take a date (\"2026-12-21\"), a time (\"13:00\"), or both (\"2026-12-21 13:00\"); a part you leave out keeps its current value",
            ["ref": ["type": "string", "description": "Ref from the listing, e.g. \"e12\""],
             "value": ["type": "string", "description": "The new value"]],
            required: ["ref", "value"]
        ),
    ] }

    public static let toolNames: Set<String> = ["ax_press", "ax_set_value"]

    /// Human-readable label for a ref from the latest listing, for narration in the overlay.
    static func label(forRef ref: String) -> String? {
        guard let index = refIndex(ref) else { return nil }
        return entries[index].label
    }

    // MARK: - Web content

    /// Browsers built on Chromium, by the start of their bundle id. They need a different switch than Electron
    /// apps, one that can disturb other apps' windows, so it's only sent to these.
    private static let chromiumBrowsers = [
        "com.google.Chrome", "com.microsoft.edgemac", "com.brave.Browser", "company.thebrowser.",
        "com.vivaldi.Vivaldi", "com.operasoftware.Opera", "org.chromium.Chromium",
    ]

    /// The apps already asked for their web content. Asking again can restart Chrome's work on it.
    private static var askedForWebContent: Set<pid_t> = []

    /// Chromium browsers and Electron apps (Slack, for one) leave their web content out of the accessibility
    /// tree until asked, which leaves little but the window's buttons to list. Asks the frontmost app once, and
    /// waits for the content: about 0.2 s in Chrome and 2 s in Electron apps. If it takes longer, a later step
    /// lists it. Other apps don't know the switch and ignore it.
    public static func enableWebContent(of target: NSRunningApplication? = nil) async {
        guard let app = target ?? NSWorkspace.shared.frontmostApplication,
              app.bundleIdentifier != Bundle.main.bundleIdentifier, !isVSCodeBased(app),
              askedForWebContent.insert(app.processIdentifier).inserted else { return }
        let root = AXUIElementCreateApplication(app.processIdentifier)
        let isElectron = AXUIElementSetAttributeValue(root, "AXManualAccessibility" as CFString, kCFBooleanTrue) == .success
        let isBrowser = chromiumBrowsers.contains { app.bundleIdentifier?.hasPrefix($0) == true }
        guard isElectron || isBrowser else { return }
        if isBrowser {
            // Chrome answers with an error, but adds the content anyway, and sooner when the role is read next.
            AXUIElementSetAttributeValue(root, "AXEnhancedUserInterface" as CFString, kCFBooleanTrue)
            _ = AX.string(root, kAXRoleAttribute)
        }
        let deadline = Date().addingTimeInterval(2.5)
        while !hasWebContent(root), Date() < deadline, !Task.isCancelled {
            try? await Task.sleep(for: .milliseconds(50))
        }
    }

    /// VS Code and the editors built on it (they all ship a `product.json`). They take the request for a screen
    /// reader: the editor changes mode and shows a notification about it. Not worth it, so they're never asked.
    private static func isVSCodeBased(_ app: NSRunningApplication) -> Bool {
        guard let bundle = app.bundleURL else { return false }
        return FileManager.default.fileExists(atPath: bundle.appending(path: "Contents/Resources/app/product.json").path)
    }

    /// Whether any window has a web page with something in it.
    private static func hasWebContent(_ root: AXUIElement) -> Bool {
        AX.batchingReads {
            // Breadth first, and bounded: the page sits a few layout levels down, before its own many elements.
            var queue = AX.children(root, kAXWindowsAttribute)
            var next = 0
            while next < queue.count, next < 400 {
                let element = queue[next]
                next += 1
                let children = AX.children(element)
                if AX.string(element, kAXRoleAttribute) == "AXWebArea", !children.isEmpty { return true }
                queue += children
            }
            return false
        }
    }

    // MARK: - Listing

    /// The listing of the frontmost app's windows, or nil when there is no app to list
    /// (Dive itself, or an app that exposes nothing).
    public static func listing(of target: NSRunningApplication? = nil) -> String? {
        entries = []
        guard let app = target ?? NSWorkspace.shared.frontmostApplication,
              app.bundleIdentifier != Bundle.main.bundleIdentifier else { return nil }
        let root = AXUIElementCreateApplication(app.processIdentifier)
        var lines: [String] = []
        AX.batchingReads {
            for window in AX.children(root, kAXWindowsAttribute) {
                visit(window, depth: 0, into: &lines, visibleArea: nil, inWebPage: false)
            }
        }
        guard !lines.isEmpty else { return nil }
        if lines.count > maxLines { lines = Array(lines.prefix(maxLines)) + ["… (listing cut)"] }
        return "Accessibility listing of \(app.localizedName ?? "the frontmost app") (refs for ax_press and ax_set_value):\n"
            + lines.joined(separator: "\n")
    }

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

    private static func visit(_ element: AXUIElement, depth: Int, into lines: inout [String], rowLabel: String? = nil,
                              visibleArea parentArea: CGRect?, inWebPage: Bool, enclosingLabel: String? = nil) {
        guard lines.count <= maxLines else { return }
        let role = AX.string(element, kAXRoleAttribute) ?? "?"
        if skippedRoles.contains(role) { return }
        let frame = AX.reportedFrame(element)
        if isScrolledAway(role: role, frame: frame, visibleArea: parentArea) { return }
        let area = visibleArea(inside: role, frame: frame, parent: parentArea)
        // A collapsed element (<= 1 pt) can't be clicked safely (Chrome clips scrolled-off web elements
        // to 0 pt on the bottom/right and 1 pt on the top/left), so don't list it or give it a ref --
        // but still visit its children in case a collapsed wrapper holds visible content.
        if isCollapsed(frame) {
            if role == "AXPopUpButton" && inWebPage { return }
            visitChildren(of: element, depth: depth, into: &lines, visibleArea: area,
                          inWebPage: inWebPage || role == "AXWebArea", enclosingLabel: enclosingLabel)
            return
        }
        let label = Self.label(element, role: role)
        let pressable = pressableRoles.contains(role) || AX.actionNames(element).contains("AXPress")
        let settable = AX.isSettable(element) && ["AXTextField", "AXTextArea", "AXDateTimeArea", "AXComboBox"].contains(role)

        // Listed: what the model can act on, what shows text, and the containers that give context
        // (windows, popovers, sheets, a calendar day). Anything else is layout: its children are
        // listed in its place, at the same depth.
        let isHeader = ["AXWindow", "AXPopover", "AXSheet", "AXList"].contains(role)
        // Web apps make many unnamed groups pressable; with no name, the model can't tell what one does.
        let isUnnamedGroup = role == "AXGroup" && label == nil && rowLabel == nil
        let isRedundant = !pressable && !settable
            && isRedundantChild(role: role, label: label, inEnclosingLabel: enclosingLabel)
        let listed = !isUnnamedGroup && !isRedundant
            && (pressable || settable || isHeader || (label != nil && !transparentRoles.contains(role)))
        if !listed {
            visitChildren(of: element, depth: depth, into: &lines, visibleArea: area,
                          inWebPage: inWebPage || role == "AXWebArea", enclosingLabel: enclosingLabel)
            return
        }

        var line = String(repeating: "  ", count: depth)
        if pressable || settable {
            entries.append(Entry(element: element, identity: identity(element), label: rowLabel ?? label))
            line += "[e\(entries.count)] "
        }
        if role == "AXDateTimeArea" {
            let parts = AX.dateTimeParts(element)
            line += parts.date && parts.time ? "date/time field" : parts.time ? "time field" : "date field"
        } else {
            line += shortRole(role)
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
        let childEnclosingLabel = labelRepeatingRoles.contains(role) ? label : nil
        visitChildren(of: element, depth: depth + 1, into: &lines, visibleArea: area,
                      inWebPage: inWebPage || role == "AXWebArea", enclosingLabel: childEnclosingLabel)
    }

    /// Lists an element's children. A text that labels form controls on its row ("Starts:") goes on
    /// their lines instead of its own: apps often put the label after its fields in the tree (Calendar
    /// lists "Starts:" after the start fields, right above the end fields), which reads as the wrong field.
    private static func visitChildren(of element: AXUIElement, depth: Int, into lines: inout [String],
                                      visibleArea: CGRect?, inWebPage: Bool, enclosingLabel: String? = nil) {
        let kids = AX.children(element)
        let labels = rowLabels(kids)
        for kid in kids {
            if labels.contains(where: { $0.text == kid }) { continue }
            visit(kid, depth: depth, into: &lines, rowLabel: labels.first { $0.control == kid }?.label,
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
        if role == "AXDateTimeArea", let date = AX.date(element) {
            let parts = AX.dateTimeParts(element)
            return parts.date && parts.time ? dateFormatter.string(from: date)
                : parts.time ? timeFormatter.string(from: date) : dayFormatter.string(from: date)
        }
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

    private static func formatter(_ format: String) -> DateFormatter {
        let formatter = DateFormatter()
        formatter.dateFormat = format
        formatter.locale = Locale(identifier: "en_US_POSIX")
        return formatter
    }
    private static let dateFormatter = formatter("EEEE yyyy-MM-dd HH:mm")
    private static let dayFormatter = formatter("EEEE yyyy-MM-dd")
    private static let timeFormatter = formatter("HH:mm")

    // MARK: - Actions

    /// Runs `ax_press` or `ax_set_value` with the real pointer, so they look like any other click:
    /// `ax_press` clicks the control's centre, and `ax_set_value` clicks the field before setting it.
    public static func execute(_ call: ToolCall, executor: ActionExecutor) async -> ActionResult {
        let args = call.argumentsObject
        guard let ref = args["ref"] as? String, let index = refIndex(ref) else {
            return .failure("unknown ref; use a ref from the latest accessibility listing")
        }
        let entry = entries[index]
        // Lists and tables reuse their rows for other content, and a closed popover's controls are gone:
        // act only on the control the model saw.
        guard identity(entry.element) == entry.identity else {
            return .failure("\(ref) changed since the listing; look at the latest observation and use a ref from it")
        }
        guard let box = AX.frame(entry.element) else { return .failure("the control has no position on screen") }
        let point = CGPoint(x: box.midX, y: box.midY)

        switch call.name {
        case "ax_press":
            // A pressable text is an item that opens on double-click (a Calendar event: a single click
            // only selects it; the accessibility press opens it). Anything else is a button-like control.
            let opensOnDoubleClick = AX.string(entry.element, kAXRoleAttribute) == "AXStaticText"
            await executor.click(at: point, button: "left", count: opensOnDoubleClick ? 2 : 1)
            return .success(at: point, clicked: true)
        case "ax_set_value":
            guard let value = args["value"] as? String else { return .failure("ax_set_value needs value") }
            await executor.click(at: point, button: "left", count: 1)
            try? await Task.sleep(for: .milliseconds(150))
            // Text is typed, like a person would: an app may not notice a value set through
            // accessibility (Calendar kept a new event's "Title" placeholder, then dropped the event).
            if AX.string(entry.element, kAXRoleAttribute) != "AXDateTimeArea" {
                _ = await executor.hotkey(["cmd", "a"])
                await executor.type(value)
                return .success(at: point, clicked: true)
            }
            var result = setDateTimeValue(at: index, text: value)
            result.point = point
            result.didClick = true
            return result
        default:
            return .failure("unknown tool \(call.name)")
        }
    }

    private static func refIndex(_ ref: String) -> Int? {
        guard let number = Int(ref.trimmingCharacters(in: CharacterSet(charactersIn: "eE[] "))),
              number >= 1, number <= entries.count else { return nil }
        return number - 1
    }

    private static func setDateTimeValue(at index: Int, text: String) -> ActionResult {
        guard let parsed = parseDateTime(text) else {
            return .failure("could not read \"\(text)\" as a date and/or time; use \"2026-12-21\", \"13:00\" or \"2026-12-21 13:00\"")
        }
        let element = entries[index].element
        let parts = AX.dateTimeParts(element)
        // Each picker saves only its own part, so a date and a time go to the date picker and the
        // time picker next to it, whichever of the two the model named.
        let neighbors = [index + 1, index - 1].compactMap { entries.indices.contains($0) ? entries[$0].element : nil }
        func picker(showing time: Bool) -> AXUIElement? {
            if (time ? parts.time : parts.date) { return element }
            return neighbors.first {
                AX.string($0, kAXRoleAttribute) == "AXDateTimeArea"
                    && (time ? AX.dateTimeParts($0).time : AX.dateTimeParts($0).date)
            }
        }
        var targets: [(AXUIElement, DateComponents)] = []
        if let day = parsed.day {
            guard let target = picker(showing: false) else { return .failure("this field has no date") }
            targets.append((target, day))
        }
        if let time = parsed.time {
            guard let target = picker(showing: true) else { return .failure("this field has no time") }
            targets.append((target, time))
        }
        for (target, change) in targets {
            guard let current = AX.date(target) else { return .failure("could not read the field's value") }
            var merged = Calendar.current.dateComponents([.year, .month, .day, .hour, .minute], from: current)
            if let year = change.year { merged.year = year; merged.month = change.month; merged.day = change.day }
            if let hour = change.hour { merged.hour = hour; merged.minute = change.minute }
            guard let date = Calendar.current.date(from: merged) else { return .failure("invalid date") }
            let error = AXUIElementSetAttributeValue(target, kAXValueAttribute as CFString, date as CFDate)
            guard error == .success else { return .failure("setting the value failed (\(error.rawValue))") }
        }
        return .success("ok")
    }

    /// The date (year, month, day) and/or time (hour, minute) in `text`; nil when neither parses.
    static func parseDateTime(_ text: String) -> (day: DateComponents?, time: DateComponents?)? {
        let trimmed = text.trimmingCharacters(in: .whitespaces)
        var day: DateComponents?
        if let match = trimmed.firstMatch(of: /(\d{4})-(\d{1,2})-(\d{1,2})/) {
            day = DateComponents(year: Int(match.1), month: Int(match.2), day: Int(match.3))
        } else if let match = trimmed.firstMatch(of: /(\d{1,2})\.(\d{1,2})\.(\d{4})/) {
            day = DateComponents(year: Int(match.3), month: Int(match.2), day: Int(match.1))
        }
        // A time: "13:00" or "1:30 PM" (TimeFields' parser), outside any date.
        var time: DateComponents?
        let rest = trimmed.replacing(/\d{4}-\d{1,2}-\d{1,2}|\d{1,2}\.\d{1,2}\.\d{4}/, with: "").trimmingCharacters(in: .whitespaces)
        if !rest.isEmpty {
            guard let parsed = TimeFields.parse(rest) else { return nil }
            time = DateComponents(hour: parsed.hour, minute: parsed.minute)
        }
        return day == nil && time == nil ? nil : (day, time)
    }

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
