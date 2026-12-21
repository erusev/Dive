import DiveCore
import Foundation
import Observation
import os

/// The model server (llama.app): whether it answers, which model we will use, and keeping that model loaded.
@MainActor @Observable
final class ModelServer {
    enum State: Equatable {
        case checking
        case ready(model: String)
        case unavailable(String)  // unreachable, or answers without a suitable model

        var problem: String {
            if case .unavailable(let message) = self { return message }
            return "The model server is not ready"
        }

        var statusLine: String {
            switch self {
            case .checking: "checking"
            case .ready(let id): "ready, model \(id)"
            case .unavailable(let message): message
            }
        }
    }

    private(set) var state = State.checking
    /// llama.app unloads a model after 5 idle minutes; we wake it when you start speaking.
    private var lastModelUse: Date?
    private let settings: AppSettings
    private let log = Logger(subsystem: Logging.subsystem, category: "app")

    init(settings: AppSettings) {
        self.settings = settings
    }

    /// A client for the server in effect now: Settings can change it at any time.
    var client: LLMClient { LLMClient(config: settings.serverConfig) }

    var isReady: Bool {
        if case .ready = state { return true }
        return false
    }

    /// Checks the server now and every 15 s, so the menu shows when llama.app goes away or comes back.
    func startPolling() {
        Task { [weak self] in
            while let self {
                await self.refresh()
                try? await Task.sleep(for: .seconds(15))
            }
        }
    }

    func refresh() async {
        let client = self.client
        do {
            let ids = try await client.listModels()
            if let model = ModelResolver.pick(requested: client.config.model, from: ids) {
                state = .ready(model: model)
            } else if let requested = client.config.model {
                state = .unavailable("\(requested) is not served")
            } else {
                state = .unavailable("No Holo4 model is served")
            }
        } catch {
            state = .unavailable("Cannot reach \(client.config.baseURL.absoluteString)")
            log.error("Server check failed: \(error.localizedDescription, privacy: .public)")
        }
    }

    /// Call when a run ends: the model was just in use, so it doesn't need waking for a while.
    func noteModelUse() {
        lastModelUse = Date()
    }

    /// Wakes the model while you are still speaking, if llama.app may have unloaded it.
    func warmUpModel() {
        guard case .ready(let modelID) = state,
              Date().timeIntervalSince(lastModelUse ?? .distantPast) > 4 * 60 else { return }
        noteModelUse()
        let client = self.client
        Task {
            _ = try? await client.complete(model: modelID, body: [
                "messages": [["role": "user", "content": "Hi"]],
                "max_tokens": 1,
            ])
        }
    }
}
