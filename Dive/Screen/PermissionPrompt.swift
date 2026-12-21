import CoreGraphics
import Darwin
import Foundation

/// Finds macOS's own permission and password prompts, which only the user may answer.
///
/// Seen in runs: macOS asked whether Dive may record the screen, and the model clicked Allow to get the
/// prompt out of its way. So the agent checks for one before every step and every action, and doesn't
/// leave it to the model. It doesn't cover switches in System Settings, or prompts an app draws itself.
enum PermissionPrompt {
    /// The message a run ends with when a prompt is showing.
    static let message = "macOS is asking for permission. Answer it, then try again."

    /// The system programs that show these prompts; they own no other windows. Some plain system alerts
    /// come from the first one too, and also end the run.
    private static let owners: Set<String> = [
        "UserNotificationCenter",   // access to the screen, microphone, files, other apps
        "SecurityAgent",            // passwords, keychain
        "coreautha",                // Touch ID
        "universalAccessAuthWarn",  // Accessibility
    ]

    /// Whether a prompt is on screen, in front or not: it can come up behind the app Dive works in.
    static func isShowing() -> Bool {
        let windows = CGWindowListCopyWindowInfo(.optionOnScreenOnly, kCGNullWindowID) as? [[String: Any]] ?? []
        let pids = Set(windows.compactMap { $0[kCGWindowOwnerPID as String] as? pid_t })
        return pids.contains { isOwner(executablePath: executablePath(of: $0)) }
    }

    /// Goes by the program's path, not its window's owner name, which any app can choose for itself.
    static func isOwner(executablePath path: String) -> Bool {
        path.hasPrefix("/System/Library/") && owners.contains((path as NSString).lastPathComponent)
    }

    /// Empty when the process is gone.
    private static func executablePath(of pid: pid_t) -> String {
        var buffer = [UInt8](repeating: 0, count: 4 * Int(MAXPATHLEN))
        let length = proc_pidpath(pid, &buffer, UInt32(buffer.count))
        return String(decoding: buffer.prefix(Int(max(length, 0))), as: UTF8.self)
    }
}
