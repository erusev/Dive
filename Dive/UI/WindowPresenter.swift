import AppKit
import SwiftUI

/// Opens the app's few windows. A menu-bar app (LSUIElement) has no main window or Dock icon,
/// so windows are made by hand and the app is activated to bring them to the front.
@MainActor
final class WindowPresenter: NSObject, NSWindowDelegate {
    private let model: AppModel
    private var windows: [String: NSWindow] = [:]

    init(model: AppModel) { self.model = model }

    func showSetup() {
        model.server.setFastPolling(true)
        show(id: "setup", title: "Dive Setup",
             view: SetupView(permissions: model.permissions, server: model.server, close: { [weak self] in self?.close("setup") }))
    }

    func showSettings() {
        show(id: "settings", title: "Dive Settings", view: SettingsView(settings: model.settings))
    }

    private func show(id: String, title: String, view: some View) {
        let window = windows[id] ?? {
            let window = NSWindow(contentViewController: NSHostingController(rootView: view))
            window.title = title
            window.styleMask = [.titled, .closable]
            window.isReleasedWhenClosed = false
            window.delegate = self
            window.center()
            windows[id] = window
            return window
        }()
        // A Dock icon while a window is open, so Cmd-Tab can get back to it: setup sends people to System
        // Settings and back. Dive is menu-bar only the rest of the time.
        NSApp.setActivationPolicy(.regular)
        // macOS may decline to activate us while another app is in front (cooperative activation),
        // so also order the window front regardless; it then shows on top either way.
        NSApp.activate()
        window.makeKeyAndOrderFront(nil)
        window.orderFrontRegardless()
    }

    private func close(_ id: String) {
        windows[id]?.close()
    }

    /// Takes the Dock icon away again with the last window (the closing one still counts as visible here).
    func windowWillClose(_ notification: Notification) {
        let closing = notification.object as? NSWindow
        if closing === windows["setup"] {
            model.server.setFastPolling(false)
        }
        if !windows.values.contains(where: { $0.isVisible && $0 !== closing }) {
            NSApp.setActivationPolicy(.accessory)
        }
    }
}
