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
        } else {
            Text("Hold \(model.settings.pushToTalkKey.title) to speak")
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
        default:
            Button(model.server.state.problem, systemImage: "exclamationmark.triangle") {
                windows.showSetup()
            }
        }

        ForEach(Permissions.Kind.allCases) { kind in
            if model.permissions.isGranted(kind) {
                Text("\(kind.title): Allowed")
            } else {
                Button("\(kind.title): Allow…", systemImage: "exclamationmark.triangle") {
                    windows.showSetup()
                }
            }
        }

        Divider()

        Button("Setup…") { windows.showSetup() }
        Button("Settings…") { windows.showSettings() }
            .keyboardShortcut(",")

        Divider()

        Button("Quit Dive") { NSApp.terminate(nil) }
            .keyboardShortcut("q")
    }
}
