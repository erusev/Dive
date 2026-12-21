import Foundation
import DiveCore
import Observation

/// User settings, stored in UserDefaults. Environment variables (`DIVE_BASE_URL`, `DIVE_MODEL`)
/// override the stored values for the process, so scripts can pick a server or model per run.
@MainActor @Observable
final class AppSettings {
    private let defaults = UserDefaults.standard
    private let environment = ProcessInfo.processInfo.environment

    /// Base URL of the OpenAI-compatible server, e.g. `http://localhost:9931/v1`.
    var baseURL: String { didSet { defaults.set(baseURL, forKey: "baseURL") } }
    /// Model id; empty means "pick a Holo4 model from the server's list".
    var modelID: String { didSet { defaults.set(modelID, forKey: "modelID") } }
    /// The agent stops after this many model calls.
    var maxSteps: Int { didSet { defaults.set(maxSteps, forKey: "maxSteps") } }
    /// The key held to speak.
    var pushToTalkKey: PushToTalkKey { didSet { defaults.set(pushToTalkKey.rawValue, forKey: "pushToTalkKey") } }

    init() {
        baseURL = defaults.string(forKey: "baseURL") ?? ServerConfig.defaultBaseURL.absoluteString
        modelID = defaults.string(forKey: "modelID") ?? ""
        maxSteps = defaults.object(forKey: "maxSteps") as? Int ?? 20
        pushToTalkKey = defaults.string(forKey: "pushToTalkKey").flatMap(PushToTalkKey.init(rawValue:)) ?? .rightOption
    }

    /// Set when an environment variable overrides the stored value (shown in Settings).
    var baseURLOverride: String? { environment["DIVE_BASE_URL"].flatMap { $0.isEmpty ? nil : $0 } }
    var modelOverride: String? { environment["DIVE_MODEL"].flatMap { $0.isEmpty ? nil : $0 } }

    /// The server configuration in effect: environment first, then settings.
    var serverConfig: ServerConfig {
        let url = URL(string: baseURLOverride ?? baseURL) ?? ServerConfig.defaultBaseURL
        return ServerConfig(baseURL: url, model: modelOverride ?? (modelID.isEmpty ? nil : modelID))
    }
}
