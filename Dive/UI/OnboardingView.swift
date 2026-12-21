import AppKit
import SwiftUI

/// Walks through the three permissions one at a time, with live status.
/// Opens at launch while any permission is missing, and from the menu.
struct OnboardingView: View {
    let permissions: Permissions
    let close: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 20) {
            Text(permissions.allGranted ? "All set. Dive has the permissions it needs."
                                        : "Dive needs three permissions. Allow them one at a time.")
                .foregroundStyle(.secondary)

            VStack(spacing: 0) {
                ForEach(Array(Permissions.Kind.allCases.enumerated()), id: \.element) { index, kind in
                    row(index + 1, kind)
                    if kind != Permissions.Kind.allCases.last { Divider() }
                }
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

            HStack {
                Spacer()
                Button("Done", action: close)
                    .keyboardShortcut(.defaultAction)
                    .disabled(!permissions.allGranted)
            }
        }
        .padding(20)
        .frame(width: 460)
    }

    /// Allowed steps get a check, the current one the only button. Later ones have no button rather than a
    /// disabled one, which would leave people wondering why it's off.
    private func row(_ number: Int, _ kind: Permissions.Kind) -> some View {
        let isGranted = permissions.isGranted(kind)
        let isCurrent = kind == permissions.nextMissing
        return HStack(spacing: 12) {
            Image(systemName: isGranted ? "checkmark.circle.fill" : "\(number).circle")
                .font(.title2)
                .foregroundStyle(isGranted ? AnyShapeStyle(.green) : AnyShapeStyle(.secondary))
                .frame(width: 28)
            VStack(alignment: .leading, spacing: 2) {
                Text(kind.title).fontWeight(.medium)
                Text(kind.purpose).font(.callout).foregroundStyle(.secondary)
            }
            Spacer()
            if isGranted {
                Text("Allowed").foregroundStyle(.secondary)
            } else if isCurrent {
                Button("Allow…") { permissions.request(kind) }
            }
        }
        .opacity(isGranted || isCurrent ? 1 : 0.5)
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
