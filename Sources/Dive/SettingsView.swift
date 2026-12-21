import SwiftUI

/// Server, model, push-to-talk key and agent settings.
struct SettingsView: View {
    @Bindable var settings: AppSettings
    let model: AppModel

    init(model: AppModel) {
        self.model = model
        self.settings = model.settings
    }

    var body: some View {
        Form {
            Section {
                TextField("Server", text: $settings.baseURL, prompt: Text("http://localhost:9931/v1"))
                    .disabled(settings.baseURLOverride != nil)
                if let value = settings.baseURLOverride {
                    Text("Set by DIVE_BASE_URL: \(value)").font(.callout).foregroundStyle(.secondary)
                }

                TextField("Model", text: $settings.modelID, prompt: Text("Automatic"))
                    .disabled(settings.modelOverride != nil)
                if let value = settings.modelOverride {
                    Text("Set by DIVE_MODEL: \(value)").font(.callout).foregroundStyle(.secondary)
                } else {
                    Text(modelHelp).font(.callout).foregroundStyle(.secondary)
                }
            }

            Section {
                Picker("Push to talk", selection: $settings.pushToTalkKey) {
                    ForEach(PushToTalkKey.allCases) { Text($0.title).tag($0) }
                }
                Stepper("Max steps: \(settings.maxSteps)", value: $settings.maxSteps, in: 1...100)
            }
        }
        .formStyle(.grouped)
        .frame(width: 460)
        .fixedSize(horizontal: false, vertical: true)
        // Re-check the server shortly after the URL or model changes.
        .task(id: "\(settings.baseURL)|\(settings.modelID)") {
            try? await Task.sleep(for: .milliseconds(500))
            await model.refreshServer()
        }
    }

    private var modelHelp: String {
        switch model.server {
        case .checking: "Checking the server…"
        case .ready(let id): "Using \(id)"
        case .noModel(let message), .unreachable(let message): message
        }
    }
}
