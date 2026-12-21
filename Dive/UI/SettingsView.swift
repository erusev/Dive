import SwiftUI

/// Push-to-talk key and agent settings.
struct SettingsView: View {
    @Bindable var settings: AppSettings

    private static let stepLimitPresets = [10, 20, 30, 50]

    /// Includes the stored value if it was set outside the presets (e.g. from an earlier build).
    private var stepLimitOptions: [Int] {
        Array(Set(Self.stepLimitPresets + [settings.maxSteps])).sorted()
    }

    var body: some View {
        Form {
            Section {
                Picker("Push to talk", selection: $settings.pushToTalkKey) {
                    ForEach(PushToTalkKey.allCases) { Text($0.title).tag($0) }
                }
                Picker(selection: $settings.maxSteps) {
                    ForEach(stepLimitOptions, id: \.self) { count in
                        Text("\(count) steps").tag(count)
                    }
                } label: {
                    Text("Step limit")
                    Text("Maximum actions Dive will take on a single task")
                }
            }
        }
        .formStyle(.grouped)
        .frame(width: 440)
        .fixedSize(horizontal: false, vertical: true)
    }
}
