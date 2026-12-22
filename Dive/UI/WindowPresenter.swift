import AppKit
import SwiftUI

/// Opens the app's few windows. A menu-bar app (LSUIElement) has no main window or Dock icon,
/// so windows are made by hand and the app is activated to bring them to the front.
@MainActor
final class WindowPresenter: NSObject, NSWindowDelegate {
    private let model: AppModel
    private var windows: [String: NSWindow] = [:]
    private var pendingHint: Task<Void, Never>?

    init(model: AppModel) { self.model = model }

    func showSetup() {
        pendingHint?.cancel()
        model.server.setFastPolling(true)
        show(id: "setup", title: "Dive Setup",
             view: SetupView(permissions: model.permissions, server: model.server, close: { [weak self] in self?.close("setup") }))
    }

    func showSettings() {
        show(id: "settings", title: "Dive Settings", view: SettingsView(settings: model.settings))
    }

    private func show(id: String, title: String, view: some View) {
        let window = windows[id] ?? {
            // We size the window ourselves. Left to SwiftUI, by its default sizing or by `preferredContentSize`,
            // the window's size is part of the layout pass: the window follows the content, the content reacts
            // to the window, and AppKit throws after too many rounds. That crashed Setup on macOS 26 and
            // Settings on macOS 27. So SwiftUI only reports the content's size, and we apply it after the pass.
            weak var sized: NSWindow?
            let content = NSHostingController(rootView: view
                .fixedSize()
                .onGeometryChange(for: CGSize.self, of: \.size) { size in
                    DispatchQueue.main.async { sized?.setContentSize(size) }
                })
            content.sizingOptions = []
            let window = NSWindow(contentViewController: content)
            sized = window
            window.title = title
            window.styleMask = [.titled, .closable]
            window.isReleasedWhenClosed = false
            window.delegate = self
            // The size to open with, so it doesn't visibly resize; the style above has to be set first.
            window.setContentSize(content.sizeThatFits(in: CGSize(width: 10_000, height: 10_000)))
            window.center()
            windows[id] = window
            return window
        }()
        // A Dock icon while a window is open, so Cmd-Tab can get back to it: setup sends people to System
        // Settings and back. Dive is menu-bar only the rest of the time.
        NSApp.setActivationPolicy(.regular)
        // `ignoringOtherApps` is deprecated, but plain `activate()` is declined while another app is in front
        // (cooperative activation), which left Setup on top at launch without the keyboard focus. The window is
        // also ordered front regardless, so it shows on top even if macOS stops honoring this.
        NSApp.activate(ignoringOtherApps: true)
        window.makeKeyAndOrderFront(nil)
        window.orderFrontRegardless()
    }

    private func close(_ id: String) {
        windows[id]?.close()
    }

    /// After Setup closes, tells people which key to hold. Not in Setup itself: they'd try it right there,
    /// and Dive can't see its own window covering the screen. Many close Setup while the model is still
    /// downloading, so this waits for it, which also tells them the download is done.
    private func showHintWhenReady() {
        pendingHint?.cancel()
        pendingHint = Task { [model] in
            while !model.isReadyToUse {
                try? await Task.sleep(for: .seconds(1))
                if Task.isCancelled { return }
            }
            model.showPushToTalkHint()
        }
    }

    /// Takes the Dock icon away again with the last window (the closing one still counts as visible here).
    func windowWillClose(_ notification: Notification) {
        let closing = notification.object as? NSWindow
        if closing === windows["setup"] {
            model.server.setFastPolling(false)
            model.server.forgetInstallRequest()
            showHintWhenReady()
        }
        if !windows.values.contains(where: { $0.isVisible && $0 !== closing }) {
            NSApp.setActivationPolicy(.accessory)
        }
    }
}
