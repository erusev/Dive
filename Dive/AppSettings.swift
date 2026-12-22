import Foundation
import Observation

/// User settings, stored in UserDefaults. The server URL and model default to llama.app's
/// `http://localhost:9931/v1` and the served Holo4 model, overridable via `DIVE_BASE_URL` / `DIVE_MODEL`.
@MainActor @Observable
final class AppSettings {
    private let defaults = UserDefaults.standard
    private let environment = ProcessInfo.processInfo.environment

    /// The agent stops after this many model calls.
    var maxSteps: Int { didSet { defaults.set(maxSteps, forKey: "maxSteps") } }
    /// The key held to speak.
    var pushToTalkKey: PushToTalkKey { didSet { defaults.set(pushToTalkKey.rawValue, forKey: "pushToTalkKey") } }

    init() {
        maxSteps = defaults.object(forKey: "maxSteps") as? Int ?? 20
        pushToTalkKey = defaults.string(forKey: "pushToTalkKey").flatMap(PushToTalkKey.init(rawValue:)) ?? .rightOption
    }

    /// Server configuration: defaults to llama.app, overridable by `DIVE_BASE_URL` / `DIVE_MODEL`.
    var serverConfig: ServerConfig {
        let custom = environment["DIVE_BASE_URL"].flatMap { $0.isEmpty ? nil : $0 }
        let url = custom.flatMap(URL.init(string:)) ?? ServerConfig.defaultBaseURL
        let model = environment["DIVE_MODEL"].flatMap { $0.isEmpty ? nil : $0 }
        return ServerConfig(baseURL: url, model: model, isCustomServer: custom != nil)
    }
}
