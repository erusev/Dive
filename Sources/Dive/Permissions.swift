import AppKit
import ApplicationServices
import AVFoundation
import CoreGraphics
import DiveCore
import Observation
import ScreenCaptureKit

/// The three macOS privacy permissions Dive needs, and their live status.
///
/// macOS ties these grants to the app's code signature, which is why every build is signed with the
/// same identity (see scripts/build_app.sh): an ad-hoc signature changes on each build and the grants reset.
@MainActor @Observable
final class Permissions {
    enum Kind: String, CaseIterable, Identifiable {
        case accessibility, screenRecording, microphone
        var id: Self { self }

        var title: String {
            switch self {
            case .accessibility: "Accessibility"
            case .screenRecording: "Screen Recording"
            case .microphone: "Microphone"
            }
        }

        /// What the permission lets Dive do, in one plain sentence.
        var purpose: String {
            switch self {
            case .accessibility: "Click, type and press keys for you"
            case .screenRecording: "See the screen so the model can read it"
            case .microphone: "Hear your spoken instructions"
            }
        }

        /// The matching pane in System Settings > Privacy & Security.
        var settingsURL: URL {
            let anchor = switch self {
            case .accessibility: "Privacy_Accessibility"
            case .screenRecording: "Privacy_ScreenCapture"
            case .microphone: "Privacy_Microphone"
            }
            return URL(string: "x-apple.systempreferences:com.apple.preference.security?\(anchor)")!
        }
    }

    private(set) var accessibility = false
    private(set) var screenRecording = false
    private(set) var microphone = AVCaptureDevice.authorizationStatus(for: .audio)
    private let defaults = UserDefaults.standard
    /// The permissions whose system alert was already shown. Stored, as setup usually spans a relaunch.
    private var asked = Set(UserDefaults.standard.stringArray(forKey: "askedPermissions") ?? []) {
        didSet { defaults.set(asked.sorted(), forKey: "askedPermissions") }
    }

    /// The one to ask for now. Setup goes one at a time, in this order: macOS shows a single permission
    /// alert at a time and can drop a second one, which would make a click seem to do nothing.
    var nextMissing: Kind? { Kind.allCases.first { !isGranted($0) } }

    var allGranted: Bool { nextMissing == nil }

    func isGranted(_ kind: Kind) -> Bool {
        switch kind {
        case .accessibility: accessibility
        case .screenRecording: screenRecording
        case .microphone: microphone == .authorized
        }
    }

    func hasAsked(for kind: Kind) -> Bool { asked.contains(kind.rawValue) }

    func refresh() {
        accessibility = AXIsProcessTrusted()
        screenRecording = CGPreflightScreenCaptureAccess()
        microphone = AVCaptureDevice.authorizationStatus(for: .audio)
        confirmScreenCapture()
    }

    /// Re-reads the status every second. The checks are cheap, and there is no notification for
    /// Accessibility or Screen Recording changes, so polling is the simplest way to stay current.
    func startPolling() {
        refresh()
        Task { [weak self] in
            while let self {
                try? await Task.sleep(for: .seconds(1))
                self.refresh()
            }
        }
    }

    /// Does one thing per click, so prompts never stack up: the first click shows the system alert
    /// (which also adds Dive to the list in System Settings), later ones open the Settings pane,
    /// since macOS may not show its alert again.
    func request(_ kind: Kind) {
        // macOS tells whether the microphone was ever decided; for the other two we keep track ourselves.
        // After a "Don't Allow", macOS never shows the microphone alert again.
        let alreadyAsked = kind == .microphone ? microphone != .notDetermined : hasAsked(for: kind)
        guard !alreadyAsked else {
            NSWorkspace.shared.open(kind.settingsURL)
            return
        }
        asked.insert(kind.rawValue)
        switch kind {
        case .accessibility:
            _ = AXIsProcessTrustedWithOptions(["AXTrustedCheckOptionPrompt": true] as CFDictionary)
        case .screenRecording:
            // Not CGRequestScreenCaptureAccess: on its own it doesn't add Dive to the list in System
            // Settings, leaving nothing to switch on. A ScreenCaptureKit call does.
            Task { _ = try? await SCShareableContent.current }
        case .microphone:
            AVCaptureDevice.requestAccess(for: .audio) { _ in
                Task { @MainActor in self.refresh() }
            }
        }
    }

    /// Takes one throwaway screenshot as soon as Screen Recording is first allowed (often right after a
    /// relaunch). macOS has a second prompt, about bypassing its window picker, that only a real capture
    /// brings up: this way it comes during setup, not in the middle of the first task.
    private func confirmScreenCapture() {
        guard screenRecording, hasAsked(for: .screenRecording), !defaults.bool(forKey: "screenCaptureConfirmed") else { return }
        defaults.set(true, forKey: "screenCaptureConfirmed")
        Task { _ = try? await ScreenCapture.captureMainDisplay(width: 64) }
    }
}
