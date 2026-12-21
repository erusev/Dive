import ApplicationServices
import CoreGraphics

/// Lets the model act on controls by name through the Accessibility API,
/// alongside the pointer tools. On by default; `AgentConfig.accessibility` turns it off.
///
/// Each observation carries an `AXListing` of the frontmost app. `ax_press` clicks a control by its ref with
/// the real pointer; `ax_set_value` clicks a field and types text or sets a date/time picker.
@MainActor
enum AXTools {
    /// Runs `ax_press` or `ax_set_value` with the real pointer, so they look like any other click:
    /// `ax_press` clicks the control's centre, and `ax_set_value` clicks the field before setting it.
    static func execute(_ call: ToolCall, on listing: AXListing?, executor: ActionExecutor) async -> ActionResult {
        let args = call.argumentsObject
        guard let listing, let ref = args["ref"] as? String, let index = listing.index(ofRef: ref) else {
            return .failure("unknown ref; use a ref from the latest accessibility listing")
        }
        let entry = listing.entries[index]
        // Act only on the control the model saw.
        guard entry.isCurrent else {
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
                if let refusal = await executor.write(value, overwrite: true, pressEnter: false) {
                    return .failure(refusal)
                }
                return .success(at: point, clicked: true)
            }
            let neighbors = [index + 1, index - 1].filter(listing.entries.indices.contains).map { listing.entries[$0].element }
            var result = TimeFields.set(entry.element, neighbors: neighbors, to: value).map(ActionResult.failure) ?? .success()
            result.point = point
            result.didClick = true
            return result
        default:
            return .failure("unknown tool \(call.name)")
        }
    }
}
