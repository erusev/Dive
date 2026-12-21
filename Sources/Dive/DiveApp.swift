import AppKit
import DiveCore
import SwiftUI

@main
struct DiveApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var appDelegate

    var body: some Scene {
        MenuBarExtra {
            MenuContent(model: appDelegate.model, windows: appDelegate.windows)
        } label: {
            if let symbol = appDelegate.model.menuBarSymbol {
                Image(systemName: symbol)
            } else {
                Image(nsImage: Self.logo)
            }
        }
        .menuBarExtraStyle(.menu)
    }

    /// The Dive logo for the menu bar, from `Contents/Resources/MenuBarIcon.svg` (copied there by
    /// `scripts/build_app.sh`). A template image, so macOS tints it for light and dark menu bars like
    /// the system icons. Falls back to an SF Symbol when run outside the app bundle (`swift run`).
    private static let logo: NSImage = {
        guard let url = Bundle.main.url(forResource: "MenuBarIcon", withExtension: "svg"),
              let image = NSImage(contentsOf: url)
        else { return NSImage(systemSymbolName: "arrow.down.circle", accessibilityDescription: "Dive")! }
        // 16 pt tall, as wide as the mark's aspect ratio needs.
        image.size = NSSize(width: 16 * image.size.width / image.size.height, height: 16)
        image.isTemplate = true
        image.accessibilityDescription = "Dive"
        return image
    }()
}

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
    let model = AppModel()
    lazy var windows = WindowPresenter(model: model)
    private lazy var pushToTalk = PushToTalk(key: { [unowned self] in model.settings.pushToTalkKey })
    /// Not made for `--status` and `--ax-listing`, which quit right away.
    private var overlay: OverlayController?

    func applicationDidFinishLaunching(_ notification: Notification) {
        // `--status`: print permission and server status, then quit. Run it through `open` so macOS
        // checks Dive's own permissions, not the terminal's:
        //   open -W -n --stdout status.txt Dive.app --args --status   (--stdout needs a file path)
        if CommandLine.arguments.contains("--status") {
            model.permissions.refresh()
            Task {
                await model.refreshServer()
                printStatus()
                exit(model.permissions.allGranted && model.isServerReady ? 0 : 1)
            }
            return
        }

        // `--ax-listing [bundle id | pid]`: print the accessibility listing the model gets for an app
        // (default: the frontmost one). Prints in-process timing and counts to stderr.
        if CommandLine.arguments.contains("--ax-listing") {
            let target = Self.argument(after: "--ax-listing")
            let app: NSRunningApplication?
            if let target {
                app = pid_t(target).flatMap { NSRunningApplication(processIdentifier: $0) }
                    ?? NSRunningApplication.runningApplications(withBundleIdentifier: target).first
                if app == nil {
                    fputs("no running app matching \(target)\n", stderr)
                    exit(1)
                }
            } else {
                app = nil
            }
            Task {
                func ms(_ duration: Duration) -> Double {
                    Double(duration.components.seconds) * 1000 + Double(duration.components.attoseconds) / 1e15
                }
                let enableStart = ContinuousClock.now
                await AXTools.enableWebContent(of: app)
                let enableMs = ms(enableStart.duration(to: .now))
                let listStart = ContinuousClock.now
                let listing = AXTools.listing(of: app)
                let listMs = ms(listStart.duration(to: .now))
                print(listing ?? "(nothing to list)")
                fflush(stdout)
                let bodyLines = (listing?.split(separator: "\n").dropFirst() ?? [])
                    .filter { !$0.contains("… (listing cut)") }
                let refs = bodyLines.filter { $0.contains("[e") }.count
                let cut = listing?.contains("… (listing cut)") == true
                fputs(String(format: "ax-listing: %d lines, %d refs, cut=%@, enable=%.1fms, list=%.1fms\n",
                             bodyLines.count, refs, cut ? "true" : "false", enableMs, listMs), stderr)
                fflush(stderr)
                exit(0)
            }
            return
        }

        model.start()
        overlay = OverlayController(model: model)

        pushToTalk.onPress = { [unowned self] in
            // Listening would bring up the microphone alert out of order, so finish setup first.
            guard model.permissions.allGranted else { return windows.showOnboarding() }
            model.beginListening()
        }
        pushToTalk.onRelease = { [unowned self] in model.endListening() }
        pushToTalk.onCancel = { [unowned self] in model.cancelListening() }
        pushToTalk.onAbort = { [unowned self] in model.stop() }
        pushToTalk.install()

        // `--utterance file.wav`: speak a recorded instruction through the real recognizer, then run it.
        if let path = Self.argument(after: "--utterance") {
            quitOtherInstances()
            Task {
                await model.waitForSpeech()
                finish(await model.speak(file: URL(fileURLWithPath: path)))
            }
            return
        }

        // `--task "text"`: run a task without speaking. With `--exit-on-done`, quit when it ends:
        // exit code 0 when the model answered, 1 otherwise (step limit, abort, error).
        // `--exit-code-file <path>` also writes the code there, for scripts that launch us through `open`.
        if let text = Self.argument(after: "--task") {
            quitOtherInstances()
            Task { finish(await model.run(task: text)) }
            return
        }

        if !model.permissions.allGranted { windows.showOnboarding() }
    }

    /// End of a scripted run: report the result, and quit with `--exit-on-done`
    /// (exit code 0 when the model answered, 1 otherwise; also written to `--exit-code-file`).
    private func finish(_ outcome: AgentOutcome?) {
        let code: Int32 = outcome?.succeeded == true ? 0 : 1
        if let path = Self.argument(after: "--exit-code-file") {
            try? "\(code)\n".write(toFile: path, atomically: true, encoding: .utf8)
        }
        fflush(stdout)
        if CommandLine.arguments.contains("--exit-on-done") {
            // Leave the outcome on screen for a moment, so a recorded take ends on it.
            Task {
                try? await Task.sleep(for: .seconds(3))
                exit(code)
            }
        }
    }

    /// The value after `flag` on the command line, if any.
    private static func argument(after flag: String) -> String? {
        let arguments = CommandLine.arguments
        guard let index = arguments.firstIndex(of: flag), index + 1 < arguments.count else { return nil }
        return arguments[index + 1]
    }

    /// A take started from a script should be the only Dive on screen (one menu-bar icon, one overlay).
    private func quitOtherInstances() {
        let me = ProcessInfo.processInfo.processIdentifier
        for app in NSRunningApplication.runningApplications(withBundleIdentifier: Bundle.main.bundleIdentifier ?? "")
        where app.processIdentifier != me {
            app.terminate()
        }
    }

    private func printStatus() {
        for kind in Permissions.Kind.allCases {
            print("\(kind.title): \(model.permissions.isGranted(kind) ? "granted" : "not granted")")
        }
        print("Server: \(model.server.statusLine)")
        fflush(stdout)
    }
}

/// The menu shown from the menu-bar icon.
struct MenuContent: View {
    let model: AppModel
    let windows: WindowPresenter

    var body: some View {
        Text("Dive: \(model.agentState.title)")
        if model.isRunning {
            if let narration = model.narration { Text("Step \(model.step): \(narration)") }
            Button("Stop") { model.stop() }
                .keyboardShortcut(.escape, modifiers: [])
        }
        // A task within 5 minutes of the last one continues its conversation; this starts over.
        Button("New Conversation") { model.newConversation() }
            .disabled(!model.hasConversation || model.isRunning)

        Divider()

        switch model.server {
        case .checking:
            Text("Model: checking…")
        case .ready(let id):
            Text("Model: \(id)")
        case .unavailable(let message):
            Button("Model: \(message)", systemImage: "exclamationmark.triangle") {
                Task { await model.refreshServer() }
            }
        }

        ForEach(Permissions.Kind.allCases) { kind in
            if model.permissions.isGranted(kind) {
                Text("\(kind.title): Allowed")
            } else {
                Button("\(kind.title): Allow…", systemImage: "exclamationmark.triangle") {
                    windows.showOnboarding()
                }
            }
        }

        Divider()

        Button("Permissions…") { windows.showOnboarding() }
        Button("Settings…") { windows.showSettings() }
            .keyboardShortcut(",")

        Divider()

        Button("Quit Dive") { NSApp.terminate(nil) }
            .keyboardShortcut("q")
    }
}

/// Opens the app's few windows. A menu-bar app (LSUIElement) has no main window or Dock icon,
/// so windows are made by hand and the app is activated to bring them to the front.
@MainActor
final class WindowPresenter: NSObject, NSWindowDelegate {
    private let model: AppModel
    private var windows: [String: NSWindow] = [:]

    init(model: AppModel) { self.model = model }

    func showOnboarding() {
        show(id: "onboarding", title: "Dive Permissions",
             view: OnboardingView(permissions: model.permissions, close: { [weak self] in self?.close("onboarding") }))
    }

    func showSettings() {
        show(id: "settings", title: "Dive Settings", view: SettingsView(model: model))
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
        if !windows.values.contains(where: { $0.isVisible && $0 !== closing }) {
            NSApp.setActivationPolicy(.accessory)
        }
    }
}
