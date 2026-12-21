import ApplicationServices
import CoreGraphics
import Foundation

/// Catches clicks whose coordinates contradict the model's own description of the target.
///
/// The model names every pointer target in `element` ("6 button on Calculator") and gives
/// coordinates separately. Sometimes the coordinates are wrong while the name is right. Before
/// clicking, we ask the accessibility API what control is under the point. If that control's label
/// is not in the description, and exactly one nearby control of the same kind has a label that is,
/// we click that control's centre instead.
///
/// Deliberately conservative: only labelled controls, only a unique match of the same role, and
/// only within `searchRadius`.
public enum TargetCheck {
    public struct Correction: Sendable {
        /// Centre of the control to click instead, in global screen points.
        public var point: CGPoint
        public var label: String
        /// Label of the control that was under the model's point; nil when it was on nothing labelled.
        public var hitLabel: String?
    }

    /// How far from the model's point a better match may be, in screen points.
    static let searchRadius: CGFloat = 150
    /// The same when the point is on no control at all: only a near miss, so a deliberate click on
    /// empty space ("empty note content area") is not pulled onto some nearby button.
    static let nearMissRadius: CGFloat = 20
    /// Upper bound on controls inspected, so a huge web page cannot stall a click.
    static let maxElements = 600

    /// Roles that are worth correcting: things one clicks.
    static let clickableRoles: Set<String> = [
        kAXButtonRole, kAXCheckBoxRole, kAXRadioButtonRole, kAXMenuItemRole, kAXMenuButtonRole,
        kAXPopUpButtonRole, "AXLink", "AXTab", kAXCellRole,
    ]

    /// The control to click instead of the one at `point`, or nil to click `point` as given.
    @MainActor
    public static func correction(at point: CGPoint, element description: String) -> Correction? {
        let words = tokens(description)
        // A replacement must be named before any anchor ("Search button next to Cancel" must not
        // move a click onto Cancel); the control under the point may match anywhere in the text.
        let targetWords = self.targetWords(description)
        guard !targetWords.isEmpty, let hit = AX.element(at: point) else { return nil }

        // Either a labelled control that contradicts the description, or nothing labelled at all
        // (empty space, or an unlabelled control such as a menu separator).
        let control = clickableSelfOrAncestor(hit)
        let hitLabel = control.flatMap { label(of: $0) }
        if let hitLabel, matches(label: hitLabel, words: words) { return nil }
        let role = hitLabel == nil ? nil : control.flatMap { AX.string($0, kAXRoleAttribute) }
        let radius = hitLabel == nil ? nearMissRadius : searchRadius

        let anchor = control ?? hit
        var container = anchor
        for _ in 0..<3 {
            guard let parent = AX.element(container, kAXParentAttribute),
                  AX.string(parent, kAXRoleAttribute) != kAXApplicationRole else { break }
            container = parent
        }
        var candidates: [Correction] = []
        var budget = maxElements
        visit(container, budget: &budget) { candidate in
            guard !CFEqual(candidate, anchor),
                  let candidateRole = AX.string(candidate, kAXRoleAttribute),
                  role.map({ $0 == candidateRole }) ?? clickableRoles.contains(candidateRole),
                  let candidateLabel = label(of: candidate),
                  matches(label: candidateLabel, words: targetWords),
                  let frame = AX.frame(candidate)
            else { return }
            // Distance to the control's edge, not its centre: a near miss lands just outside it.
            let dx = max(frame.minX - point.x, 0, point.x - frame.maxX)
            let dy = max(frame.minY - point.y, 0, point.y - frame.maxY)
            guard hypot(dx, dy) <= radius else { return }
            candidates.append(Correction(point: CGPoint(x: frame.midX, y: frame.midY), label: candidateLabel, hitLabel: hitLabel))
        }
        return candidates.count == 1 ? candidates[0] : nil
    }

    // MARK: - Matching (pure, unit-tested)

    /// Lowercased words of a description, with symbols such as "×" or "=" as words of their own.
    /// Quotes, brackets and other punctuation are dropped: "Equals (=) button" -> equals, =, button.
    static func tokens(_ text: String) -> [String] {
        let symbols: Set<Character> = ["×", "÷", "+", "-", "−", "=", "%", "*", "/", "±", "."]
        var result: [String] = []
        var word = ""
        for character in text.lowercased() {
            if character.isLetter || character.isNumber {
                word.append(character)
                continue
            }
            if !word.isEmpty { result.append(word); word = "" }
            if symbols.contains(character) { result.append(String(character)) }
        }
        if !word.isEmpty { result.append(word) }
        return result
    }

    /// Words that point at another control rather than describe the target itself.
    static let anchorWords: Set<String> = [
        "next", "near", "beside", "below", "above", "under", "underneath", "left", "right",
        "between", "after", "before", "beneath", "over", "adjacent", "following", "preceding",
    ]

    /// The description's words up to the first anchor word: the part that names the target.
    /// "Search button next to Cancel" -> search, button.
    static func targetWords(_ text: String) -> [String] {
        Array(tokens(text).prefix { !anchorWords.contains($0) })
    }

    /// Whether every word of a control's label appears in the description's words.
    static func matches(label: String, words: [String]) -> Bool {
        let labelWords = tokens(label)
        return !labelWords.isEmpty && labelWords.allSatisfy(words.contains)
    }

    // MARK: - Accessibility helpers

    private static func clickableSelfOrAncestor(_ start: AXUIElement) -> AXUIElement? {
        var current: AXUIElement? = start
        for _ in 0..<3 {
            guard let element = current else { return nil }
            if let role = AX.string(element, kAXRoleAttribute), clickableRoles.contains(role) { return element }
            current = AX.element(element, kAXParentAttribute)
        }
        return nil
    }

    /// The text a person would read on or for the control: title, description or value.
    private static func label(of element: AXUIElement) -> String? {
        for attribute in [kAXTitleAttribute, kAXDescriptionAttribute, kAXValueAttribute] {
            if let text = AX.trimmedString(element, attribute) { return text }
        }
        return nil
    }

    private static func visit(_ element: AXUIElement, budget: inout Int, _ body: (AXUIElement) -> Void) {
        guard budget > 0 else { return }
        budget -= 1
        body(element)
        for child in AX.children(element) { visit(child, budget: &budget, body) }
    }
}
