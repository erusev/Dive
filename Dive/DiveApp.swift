import AppKit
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
    /// In-flight server re-check triggered by push-to-talk when the cached state wasn't ready.
    private var pendingServerCheck: Task<Void, Never>?

    func applicationDidFinishLaunching(_ notification: Notification) {
        if CommandLineMode.runInspection(model: model) { return }

        model.start()
        overlay = OverlayController(model: model)

        pushToTalk.onPress = { [unowned self] in handlePushToTalkPress() }
        pushToTalk.onRelease = { [unowned self] in model.endListening() }
        pushToTalk.onCancel = { [unowned self] in
            pendingServerCheck?.cancel()
            pendingServerCheck = nil
            model.cancelListening()
        }
        pushToTalk.onAbort = { [unowned self] in
            pendingServerCheck?.cancel()
            pendingServerCheck = nil
            model.stop()
        }
        pushToTalk.install()

        if CommandLineMode.runTask(model: model) { return }

        if !model.permissions.allGranted {
            windows.showSetup()
        } else {
            Task {
                await model.server.waitForInitialCheck()
                if !model.permissions.allGranted || model.server.state.opensSetupAtLaunch {
                    windows.showSetup()
                }
            }
        }
    }

    private func handlePushToTalkPress() {
        // Never block a press during a run: it's how people steer, and one failed check shouldn't stop that.
        if model.isRunning {
            model.beginListening()
            return
        }
        // Listening would bring up the microphone alert out of order, so finish permissions first.
        guard model.permissions.allGranted else {
            windows.showSetup()
            return
        }
        // Don't add any delay when the model is already known to be ready.
        if model.server.isReady {
            model.beginListening()
            return
        }
        // The polled state can be up to 15 s old, so re-check before refusing.
        pendingServerCheck?.cancel()
        pendingServerCheck = Task {
            await model.server.refresh()
            guard !Task.isCancelled, !model.isRunning else { return }
            if model.server.isReady {
                if pushToTalk.isDown { model.beginListening() }
            } else {
                windows.showSetup()
            }
        }
    }
}
