import AppKit
import SwiftUI

/// Walks through the three permissions (one at a time) and the local Holo4 model (available right
/// away so the download can run while permissions are granted).
/// Opens at launch when a permission, Llama or Holo4 is missing, and from the menu or push-to-talk.
struct SetupView: View {
    let permissions: Permissions
    let server: ModelServer
    let close: () -> Void

    private var allReady: Bool { permissions.allGranted && server.isReady }

    var body: some View {
        VStack(alignment: .leading, spacing: 20) {
            Text(allReady ? "All set. Dive is ready to use."
                          : "Dive needs three permissions and the local Holo4 model.")
                .foregroundStyle(.secondary)

            VStack(spacing: 0) {
                ForEach(Array(Permissions.Kind.allCases.enumerated()), id: \.element) { index, kind in
                    permissionRow(index + 1, kind)
                    Divider()
                }
                modelRow(Permissions.Kind.allCases.count + 1)
            }
            .background(.background, in: .rect(cornerRadius: 10))
            .overlay(RoundedRectangle(cornerRadius: 10).strokeBorder(.separator))

            // Screen Recording often reads as denied until the app restarts after the grant.
            if permissions.hasAsked(for: .screenRecording) && !permissions.screenRecording {
                HStack {
                    Text("Allowed Screen Recording? macOS applies it after a relaunch.")
                        .foregroundStyle(.secondary)
                    Spacer()
                    Button("Relaunch") { relaunch() }
                }
            }

            // Dive acts in whatever app is in front, Terminal included, with no confirmation step. People
            // should know that, and how to stop it, before their first task.
            Label {
                Text("Dive clicks and types in your apps without asking first, and it can make mistakes. Watch it while it works, and press Esc to stop it.")
                    .fixedSize(horizontal: false, vertical: true)
            } icon: {
                Image(systemName: "exclamationmark.triangle.fill")
                    .foregroundStyle(.orange)
            }

            HStack {
                Spacer()
                // Off until everything is ready, so it never suggests Dive works when it doesn't. To leave
                // earlier (say, during the model download), there's the window's close button.
                Button("Done", action: close)
                    .keyboardShortcut(.defaultAction)
                    .disabled(!allReady)
            }
        }
        .padding(20)
        .frame(width: 480)
    }

    /// Allowed permissions get a check, the current one the only button. Later ones have no button
    /// rather than a disabled one, which would leave people wondering why it's off.
    private func permissionRow(_ number: Int, _ kind: Permissions.Kind) -> some View {
        let isGranted = permissions.isGranted(kind)
        let isCurrent = kind == permissions.nextMissing
        return row(
            number: number,
            done: isGranted,
            title: kind.title,
            subtitle: kind.purpose,
            status: isGranted ? "Allowed" : nil,
            actionTitle: isCurrent ? "Allow…" : nil,
            dimmed: !(isGranted || isCurrent),
            action: { permissions.request(kind) }
        )
    }

    /// The model row's button works from the start, independent of permissions, so the ~22 GB
    /// download can run while permissions are granted.
    private func modelRow(_ number: Int) -> some View {
        let subtitle: String
        let status: String?
        let actionTitle: String?
        let action: () -> Void

        switch server.state {
        case .checking:
            subtitle = "Checking for the local model…"
            status = nil
            actionTitle = nil
            action = {}
        case .ready(let id):
            subtitle = id
            status = "Ready"
            actionTitle = nil
            action = {}
        case .llamaNotInstalled:
            subtitle = "Install Llama to run Holo4 locally"
            status = nil
            actionTitle = "Download Llama…"
            action = { server.downloadLlama() }
        case .llamaNotRunning:
            subtitle = "Llama isn’t running"
            status = nil
            actionTitle = "Open Llama"
            action = { server.openLlama() }
        case .holoNotInstalled:
            // Once asked for, no button: it looked as if the click had done nothing. Dive can't see the
            // download itself, so if it's cancelled in Llama, reopening Setup brings the button back.
            // Keep the texts to one line: a longer one gets cut off.
            subtitle = server.installRequested
                ? "See progress in the Llama menu"
                : "Install Holo4-35B-A3B (~22 GB) in Llama"
            status = server.installRequested ? "Downloading…" : nil
            actionTitle = server.installRequested ? nil : "Install Holo4…"
            action = { server.installHolo() }
        case .contextTooSmall:
            // Llama has no link for changing this, so say where to click. The row turns Ready by itself after.
            subtitle = "In Llama’s menu, click Holo4 and set context length to 32k"
            status = nil
            actionTitle = nil
            action = {}
        case .serverUnreachable, .noSuitableModel:
            subtitle = server.state.problem
            status = nil
            actionTitle = nil
            action = {}
        }

        return row(
            number: number,
            done: server.isReady,
            title: "Holo4 model",
            subtitle: subtitle,
            status: status,
            actionTitle: actionTitle,
            dimmed: false,
            action: action
        )
    }

    private func row(number: Int, done: Bool, title: String, subtitle: String,
                     status: String?, actionTitle: String?, dimmed: Bool, action: @escaping () -> Void) -> some View {
        HStack(spacing: 12) {
            Image(systemName: done ? "checkmark.circle.fill" : "\(number).circle")
                .font(.title2)
                .foregroundStyle(done ? AnyShapeStyle(.green) : AnyShapeStyle(.secondary))
                .frame(width: 28)
            VStack(alignment: .leading, spacing: 2) {
                Text(title).fontWeight(.medium)
                Text(subtitle).font(.callout).foregroundStyle(.secondary)
            }
            Spacer()
            if let status {
                Text(status).foregroundStyle(.secondary)
            } else if let actionTitle {
                Button(actionTitle, action: action)
            }
        }
        .opacity(dimmed ? 0.5 : 1)
        .padding(12)
    }

    /// Starts a fresh copy of the app, then quits this one.
    private func relaunch() {
        let configuration = NSWorkspace.OpenConfiguration()
        configuration.createsNewApplicationInstance = true
        NSWorkspace.shared.openApplication(at: Bundle.main.bundleURL, configuration: configuration) { _, _ in
            Task { @MainActor in NSApp.terminate(nil) }
        }
    }
}
