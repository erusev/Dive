import ApplicationServices
import CoreGraphics
import Foundation

/// Small wrappers around the macOS Accessibility C API (`AXUIElement`), shared across `DiveCore`.
enum AX {
    static let defaultTimeout: Float = 0.25

    static func focusedElement(timeout: Float = defaultTimeout) -> AXUIElement? {
        let system = AXUIElementCreateSystemWide()
        AXUIElementSetMessagingTimeout(system, timeout)
        return element(system, kAXFocusedUIElementAttribute)
    }

    static func element(at point: CGPoint, timeout: Float = defaultTimeout) -> AXUIElement? {
        let system = AXUIElementCreateSystemWide()
        AXUIElementSetMessagingTimeout(system, timeout)
        var hit: AXUIElement?
        guard AXUIElementCopyElementAtPosition(system, Float(point.x), Float(point.y), &hit) == .success else {
            return nil
        }
        return hit
    }

    // MARK: - Batched reads

    /// Every read is a round trip to the other app, so reading a window's controls attribute by attribute
    /// takes about ten per control (1.3 s for a full Mail window). While `batchingReads` runs, the first read
    /// of an element fetches all of `batchedAttributes` in one, and later ones are answered from memory.
    @MainActor
    static func batchingReads<T>(_ body: () throws -> T) rethrows -> T {
        batch = Batch()
        defer { batch = nil }
        return try body()
    }

    private static let batchedAttributes = [
        kAXRoleAttribute, kAXTitleAttribute, kAXDescriptionAttribute, kAXValueAttribute,
        kAXChildrenAttribute, kAXPositionAttribute, kAXSizeAttribute,
    ]

    private struct ElementKey: Hashable {
        let element: AXUIElement
        static func == (a: Self, b: Self) -> Bool { CFEqual(a.element, b.element) }
        func hash(into hasher: inout Hasher) { hasher.combine(CFHash(element)) }
    }

    /// What was read so far in one `batchingReads` call. Never kept longer: the screen changes.
    private final class Batch {
        var values: [ElementKey: [String: CFTypeRef]] = [:]
        var actions: [ElementKey: [String]] = [:]
    }

    /// Unsafe only for the compiler: it's set on the main actor, where all of Dive's accessibility reads happen.
    private nonisolated(unsafe) static var batch: Batch?

    /// All of `batchedAttributes` the element has; nil when the app refuses the batched read.
    private static func readBatch(_ element: AXUIElement) -> [String: CFTypeRef]? {
        var raw: CFArray?
        guard AXUIElementCopyMultipleAttributeValues(element, batchedAttributes as CFArray,
                                                     AXCopyMultipleAttributeOptions(), &raw) == .success,
              let values = raw as? [AnyObject], values.count == batchedAttributes.count else { return nil }
        var result: [String: CFTypeRef] = [:]
        for (name, value) in zip(batchedAttributes, values) {
            // A missing attribute comes back in its place as an error value.
            if value is NSNull { continue }
            if CFGetTypeID(value) == AXValueGetTypeID(), AXValueGetType(value as! AXValue) == .axError { continue }
            result[name] = value
        }
        return result
    }

    // MARK: - Reading attributes

    static func value(_ element: AXUIElement, _ attribute: String) -> CFTypeRef? {
        if let batch, batchedAttributes.contains(attribute) {
            let key = ElementKey(element: element)
            if let known = batch.values[key] { return known[attribute] }
            if let values = readBatch(element) {
                batch.values[key] = values
                return values[attribute]
            }
        }
        var value: CFTypeRef?
        guard AXUIElementCopyAttributeValue(element, attribute as CFString, &value) == .success else { return nil }
        return value
    }

    static func string(_ element: AXUIElement, _ attribute: String) -> String? {
        value(element, attribute) as? String
    }

    static func trimmedString(_ element: AXUIElement, _ attribute: String) -> String? {
        guard let text = string(element, attribute)?.trimmingCharacters(in: .whitespacesAndNewlines),
              !text.isEmpty else { return nil }
        return text
    }

    static func int(_ element: AXUIElement, _ attribute: String) -> Int? {
        (value(element, attribute) as? NSNumber)?.intValue
    }

    static func date(_ element: AXUIElement) -> Date? {
        value(element, kAXValueAttribute) as? Date
    }

    static func element(_ element: AXUIElement, _ attribute: String) -> AXUIElement? {
        guard let ref = value(element, attribute), CFGetTypeID(ref) == AXUIElementGetTypeID() else { return nil }
        return (ref as! AXUIElement)
    }

    static func children(_ element: AXUIElement, _ attribute: String = kAXChildrenAttribute) -> [AXUIElement] {
        (value(element, attribute) as? [AXUIElement]) ?? []
    }

    /// Minimum width and height (in points) for a control to be clickable. Chrome clips web elements
    /// scrolled off the bottom/right to 0 pt and off the top/left to a 1 pt sliver along the viewport
    /// edge; clicking that sliver hits whatever visible control sits at the edge instead.
    static let minClickableSize: CGFloat = 2

    /// The element's reported screen rectangle, including zero- or 1-pt frames. Nil only when
    /// position or size is unavailable.
    static func reportedFrame(_ element: AXUIElement) -> CGRect? {
        guard let posRef = value(element, kAXPositionAttribute),
              let sizeRef = value(element, kAXSizeAttribute),
              CFGetTypeID(posRef) == AXValueGetTypeID(),
              CFGetTypeID(sizeRef) == AXValueGetTypeID()
        else { return nil }
        var position = CGPoint.zero
        var size = CGSize.zero
        guard AXValueGetValue(posRef as! AXValue, .cgPoint, &position),
              AXValueGetValue(sizeRef as! AXValue, .cgSize, &size)
        else { return nil }
        return CGRect(origin: position, size: size)
    }

    /// A clickable screen rectangle for the element, or nil when unavailable or collapsed (<= 1 pt).
    static func frame(_ element: AXUIElement) -> CGRect? {
        guard let rect = reportedFrame(element),
              rect.width >= minClickableSize, rect.height >= minClickableSize else { return nil }
        return rect
    }

    static func actionNames(_ element: AXUIElement) -> [String] {
        let key = ElementKey(element: element)
        if let known = batch?.actions[key] { return known }
        var names: CFArray?
        guard AXUIElementCopyActionNames(element, &names) == .success else { return [] }
        let result = (names as? [String]) ?? []
        batch?.actions[key] = result
        return result
    }

    static func isSettable(_ element: AXUIElement, _ attribute: String = kAXValueAttribute) -> Bool {
        var settable = DarwinBoolean(false)
        return AXUIElementIsAttributeSettable(element, attribute as CFString, &settable) == .success && settable.boolValue
    }

    /// Which parts an `AXDateTimeArea` shows, from `NSDatePicker.ElementFlags`
    /// (`0xE0` = year/month/day, `0x0C` = hour/minute).
    static func dateTimeParts(_ element: AXUIElement) -> (date: Bool, time: Bool) {
        guard let flags = int(element, "AXDateTimeComponents") else { return (true, true) }
        return (flags & 0xE0 != 0, flags & 0x0C != 0)
    }
}
