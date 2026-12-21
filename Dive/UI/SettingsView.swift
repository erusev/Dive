import SwiftUI

/// Push-to-talk key and agent settings.
struct SettingsView: View {
    @Bindable var settings: AppSettings

    var body: some View {
        Form {
            Section {
                Picker("Push to talk", selection: $settings.pushToTalkKey) {
                    ForEach(PushToTalkKey.allCases) { Text($0.title).tag($0) }
                }
                Stepper("Max steps: \(settings.maxSteps)", value: $settings.maxSteps, in: 1...100)
            }
        }
        .formStyle(.grouped)
        .frame(width: 400)
        .fixedSize(horizontal: false, vertical: true)
    }
}
