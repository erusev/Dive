import AppKit
import DiveCore

/// Which key to hold for push-to-talk. Right-hand modifiers: rarely used alone, and holding one
/// doesn't type anything.
enum PushToTalkKey: String, CaseIterable, Identifiable {
    case rightOption, rightCommand, rightControl, fn

    var id: Self { self }

    var title: String {
        switch self {
        case .rightOption: "Right Option"
        case .rightCommand: "Right Command"
        case .rightControl: "Right Control"
        case .fn: "Fn"
        }
    }

    var keyCode: UInt16 {
        switch self {
        case .rightOption: 61
        case .rightCommand: 54
        case .rightControl: 62
        case .fn: 63
        }
    }

    /// Device-dependent bit in the modifier flags that tells this exact key is down
    /// (the generic .option flag can't tell left from right). Values from IOKit's NX_DEVICE*KEYMASK.
    var deviceFlag: UInt {
        switch self {
        case .rightOption: 0x40
        case .rightCommand: 0x10
        case .rightControl: 0x2000
        case .fn: NSEvent.ModifierFlags.function.rawValue
        }
    }
}

/// Watches global hotkeys everywhere (needs Accessibility): the push-to-talk modifier and Esc to abort.
///
/// Holding the push-to-talk key calls `onPress`, letting go calls `onRelease`. Pressing another key
/// while holding it (e.g. Right Option+O to type "ø") cancels listening (`onCancel`). Esc always calls
/// `onAbort`, ignoring the agent's own synthetic key presses.
@MainActor
final class PushToTalk {
    /// Read on every event, so a change in Settings applies at once.
    var key: () -> PushToTalkKey
    var onPress: () -> Void = {}
    var onRelease: () -> Void = {}
    var onCancel: () -> Void = {}
    var onAbort: () -> Void = {}

    private var isDown = false
    private var monitors: [Any] = []

    init(key: @escaping () -> PushToTalkKey) {
        self.key = key
    }

    func install() {
        let handler: (NSEvent) -> Void = { [weak self] event in
            // Ignore the agent's own synthetic key events.
            guard event.cgEvent?.getIntegerValueField(.eventSourceUserData) != ActionExecutor.eventMarker else { return }
            MainActor.assumeIsolated { self?.handle(event) }
        }
        monitors.append(NSEvent.addGlobalMonitorForEvents(matching: [.flagsChanged, .keyDown], handler: handler) as Any)
        monitors.append(NSEvent.addLocalMonitorForEvents(matching: [.flagsChanged, .keyDown]) { event in
            handler(event)
            return event
        } as Any)
    }

    private func handle(_ event: NSEvent) {
        switch event.type {
        case .flagsChanged where event.keyCode == key().keyCode:
            let down = event.modifierFlags.rawValue & key().deviceFlag != 0
            if down, !isDown {
                isDown = true
                onPress()
            } else if !down, isDown {
                isDown = false
                onRelease()
            }
        case .keyDown where event.keyCode == 53:  // Esc
            isDown = false
            onAbort()
        case .keyDown where isDown:
            isDown = false
            onCancel()
        default:
            break
        }
    }
}
