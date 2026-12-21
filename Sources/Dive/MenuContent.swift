import SwiftUI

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

        switch model.server.state {
        case .checking:
            Text("Model: checking…")
        case .ready(let id):
            Text("Model: \(id)")
        case .unavailable(let message):
            Button("Model: \(message)", systemImage: "exclamationmark.triangle") {
                Task { await model.server.refresh() }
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
