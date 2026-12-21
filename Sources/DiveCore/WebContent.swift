import AppKit
import ApplicationServices

/// Gets web pages into the accessibility tree, so `AXListing` can list them.
///
/// Chromium browsers and Electron apps (Slack, for one) leave their web content out of the tree until asked,
/// which leaves little but the window's buttons to list.
@MainActor
public enum WebContent {
    /// Browsers built on Chromium, by the start of their bundle id. They need a different switch than Electron
    /// apps, one that can disturb other apps' windows, so it's only sent to these.
    private static let chromiumBrowsers = [
        "com.google.Chrome", "com.microsoft.edgemac", "com.brave.Browser", "company.thebrowser.",
        "com.vivaldi.Vivaldi", "com.operasoftware.Opera", "org.chromium.Chromium",
    ]

    /// The apps already asked for their web content. Asking again can restart Chrome's work on it.
    private static var asked: Set<pid_t> = []

    /// Asks an app (default: the frontmost one) for its web content, once, and waits for it: about 0.2 s in
    /// Chrome and 2 s in Electron apps. If it takes longer, a later step lists it. Other apps don't know the
    /// switch and ignore it.
    public static func enable(in target: NSRunningApplication? = nil) async {
        guard let app = target ?? NSWorkspace.shared.frontmostApplication,
              app.bundleIdentifier != Bundle.main.bundleIdentifier, !isVSCodeBased(app),
              asked.insert(app.processIdentifier).inserted else { return }
        let root = AXUIElementCreateApplication(app.processIdentifier)
        let isElectron = AXUIElementSetAttributeValue(root, "AXManualAccessibility" as CFString, kCFBooleanTrue) == .success
        let isBrowser = chromiumBrowsers.contains { app.bundleIdentifier?.hasPrefix($0) == true }
        guard isElectron || isBrowser else { return }
        if isBrowser {
            // Chrome answers with an error, but adds the content anyway, and sooner when the role is read next.
            AXUIElementSetAttributeValue(root, "AXEnhancedUserInterface" as CFString, kCFBooleanTrue)
            _ = AX.string(root, kAXRoleAttribute)
        }
        let deadline = Date().addingTimeInterval(2.5)
        while !isLoaded(root), Date() < deadline, !Task.isCancelled {
            try? await Task.sleep(for: .milliseconds(50))
        }
    }

    /// VS Code and the editors built on it (they all ship a `product.json`). They take the request for a screen
    /// reader: the editor changes mode and shows a notification about it. Not worth it, so they're never asked.
    private static func isVSCodeBased(_ app: NSRunningApplication) -> Bool {
        guard let bundle = app.bundleURL else { return false }
        return FileManager.default.fileExists(atPath: bundle.appending(path: "Contents/Resources/app/product.json").path)
    }

    /// Whether any window has a web page with something in it.
    private static func isLoaded(_ root: AXUIElement) -> Bool {
        AX.batchingReads {
            // Breadth first, and bounded: the page sits a few layout levels down, before its own many elements.
            var queue = AX.children(root, kAXWindowsAttribute)
            var next = 0
            while next < queue.count, next < 400 {
                let element = queue[next]
                next += 1
                let children = AX.children(element)
                if AX.string(element, kAXRoleAttribute) == "AXWebArea", !children.isEmpty { return true }
                queue += children
            }
            return false
        }
    }
}
