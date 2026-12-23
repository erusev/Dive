import AppKit
import Testing
@testable import Dive

@MainActor
struct PushToTalkTests {
    private final class Calls { var names: [String] = [] }

    private func make() -> (PushToTalk, Calls) {
        let calls = Calls()
        let pushToTalk = PushToTalk(key: { .rightOption })
        pushToTalk.onPress = { calls.names.append("press") }
        pushToTalk.onRelease = { calls.names.append("release") }
        pushToTalk.onCancel = { calls.names.append("cancel") }
        pushToTalk.onAbort = { calls.names.append("abort") }
        return (pushToTalk, calls)
    }

    private func rightOption(down: Bool) -> NSEvent {
        let event = CGEvent(keyboardEventSource: nil, virtualKey: 61, keyDown: down)!
        event.type = .flagsChanged
        event.flags = down ? CGEventFlags(rawValue: CGEventFlags.maskAlternate.rawValue | 0x40) : []
        return NSEvent(cgEvent: event)!
    }

    private func key(_ code: CGKeyCode) -> NSEvent {
        NSEvent(cgEvent: CGEvent(keyboardEventSource: nil, virtualKey: code, keyDown: true)!)!
    }

    private let longEnough = PushToTalk.holdDelay * 2

    @Test func tapDoesNothing() async throws {
        let (pushToTalk, calls) = make()
        pushToTalk.handle(rightOption(down: true))
        pushToTalk.handle(rightOption(down: false))
        try await Task.sleep(for: longEnough)
        #expect(calls.names.isEmpty)
    }

    @Test func holdListensUntilReleased() async throws {
        let (pushToTalk, calls) = make()
        pushToTalk.handle(rightOption(down: true))
        try await Task.sleep(for: longEnough)
        #expect(calls.names == ["press"])
        pushToTalk.handle(rightOption(down: false))
        #expect(calls.names == ["press", "release"])
    }

    /// A tap right before a hold must not start the hold early or twice.
    @Test func tapThenHoldPressesOnce() async throws {
        let (pushToTalk, calls) = make()
        pushToTalk.handle(rightOption(down: true))
        pushToTalk.handle(rightOption(down: false))
        pushToTalk.handle(rightOption(down: true))
        try await Task.sleep(for: longEnough)
        pushToTalk.handle(rightOption(down: false))
        #expect(calls.names == ["press", "release"])
    }

    /// Right Option+O types "ø": typed quickly it never listens, typed slowly it cancels.
    @Test func shortcutsAreNotSpeech() async throws {
        let (pushToTalk, calls) = make()
        pushToTalk.handle(rightOption(down: true))
        pushToTalk.handle(key(31))
        pushToTalk.handle(rightOption(down: false))
        try await Task.sleep(for: longEnough)
        #expect(calls.names.isEmpty)

        pushToTalk.handle(rightOption(down: true))
        try await Task.sleep(for: longEnough)
        pushToTalk.handle(key(31))
        pushToTalk.handle(rightOption(down: false))
        #expect(calls.names == ["press", "cancel"])
    }

    @Test func escapeAlwaysAborts() async throws {
        let (pushToTalk, calls) = make()
        pushToTalk.handle(key(53))
        pushToTalk.handle(rightOption(down: true))
        pushToTalk.handle(key(53))
        try await Task.sleep(for: longEnough)
        #expect(calls.names == ["abort", "abort"])
    }
}
