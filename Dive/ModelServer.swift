import AppKit
import Foundation
import Observation
import os

/// The model server (Llama.app by default): whether it answers, which model we will use, and keeping
/// that model loaded.
@MainActor @Observable
final class ModelServer {
    nonisolated static let llamaBundleID = "app.llama.Llama"
    nonisolated static let llamaDownloadURL = URL(string: "https://llama.app")!
    nonisolated static let holoInstallURL = URL(string: "llama://install?repo=Hcompany/Holo4-35B-A3B-GGUF")!

    /// The smallest context Dive works with. The first request alone is about 5k tokens, and each step adds
    /// a screenshot. Llama runs every chat model at 4k until the user picks a larger size.
    nonisolated static let minimumContextSize = 32_768

    enum State: Equatable, Sendable {
        case checking
        case ready(model: String)
        case llamaNotInstalled
        case llamaNotRunning
        case holoNotInstalled
        case contextTooSmall
        case serverUnreachable(String)
        case noSuitableModel(String)

        var isReady: Bool {
            if case .ready = self { return true }
            return false
        }

        /// Whether this state should open Setup automatically at launch.
        /// Missing Llama or Holo4 opens Setup; Llama installed but just not running only warns in the menu bar.
        var opensSetupAtLaunch: Bool {
            switch self {
            case .llamaNotInstalled, .holoNotInstalled, .contextTooSmall, .noSuitableModel: true
            case .checking, .ready, .llamaNotRunning, .serverUnreachable: false
            }
        }

        /// Plain-word problem shown in the menu bar, failure notices and `--status`.
        var problem: String {
            switch self {
            case .checking: "Checking for Llama…"
            case .ready: ""
            case .llamaNotInstalled: "Llama isn’t installed"
            case .llamaNotRunning: "Llama isn’t running"
            case .holoNotInstalled: "Holo4 model isn’t installed"
            case .contextTooSmall: "Holo4 needs a 32k context length"
            case .serverUnreachable(let url): "Can’t reach \(url)"
            case .noSuitableModel(let message): message
            }
        }

        var statusLine: String {
            switch self {
            case .checking: "checking"
            case .ready(let id): "ready, model \(id)"
            default: problem
            }
        }
    }

    private(set) var state = State.checking
    /// Set after the user clicks "Install Holo4…" in Setup; cleared once Holo4 becomes ready, Llama stops,
    /// or Setup closes.
    private(set) var installRequested = false
    /// llama.app unloads a model after 5 idle minutes; we wake it when you start speaking.
    private var lastModelUse: Date?
    private var initialCheck: Task<Void, Never>?
    private var pollingTask: Task<Void, Never>?
    private var fastPolling = false
    private let settings: AppSettings
    private let log = Logger(subsystem: Logging.subsystem, category: "app")

    init(settings: AppSettings) {
        self.settings = settings
    }

    /// A client for the configured server.
    var client: LLMClient { LLMClient(config: settings.serverConfig) }

    var isReady: Bool { state.isReady }

    /// Decides the server state from `GET /v1/models` (or `nil` if the server didn't answer).
    /// Always checks the server first; only inspects `app.llama.Llama` when the default server is unreachable.
    nonisolated static func resolve(config: ServerConfig, models: [ServedModel]?, isLlamaInstalled: () -> Bool) -> State {
        if let models {
            if let picked = ModelResolver.pick(requested: config.model, from: models.map(\.id)) {
                // A server that doesn't report its context size gets the benefit of the doubt.
                if let size = models.first(where: { $0.id == picked })?.contextSize, size < minimumContextSize {
                    return .contextTooSmall
                }
                return .ready(model: picked)
            }
            if let requested = config.model, !requested.isEmpty {
                return .noSuitableModel("\(requested) isn’t served")
            }
            if config.isCustomServer {
                return .noSuitableModel("No suitable model on \(config.baseURL.absoluteString)")
            }
            return .holoNotInstalled
        }
        if config.isCustomServer {
            return .serverUnreachable(config.baseURL.absoluteString)
        }
        return isLlamaInstalled() ? .llamaNotRunning : .llamaNotInstalled
    }

    nonisolated static func isLlamaInstalled() -> Bool {
        NSWorkspace.shared.urlForApplication(withBundleIdentifier: llamaBundleID) != nil
    }

    /// Checks the server now and keeps polling (every 2 s while Setup is open, 15 s otherwise).
    func startPolling() {
        let first = Task { await self.refresh() }
        initialCheck = first
        schedulePolling(after: first)
    }

    /// Waits for the first server check started by `startPolling()`.
    func waitForInitialCheck() async {
        await initialCheck?.value
    }

    /// Speeds up polling to every 2 s while Setup is open, returning to 15 s when it closes.
    func setFastPolling(_ enabled: Bool) {
        guard enabled != fastPolling else { return }
        fastPolling = enabled
        schedulePolling(after: nil, refreshImmediately: enabled)
    }

    private func schedulePolling(after first: Task<Void, Never>?, refreshImmediately: Bool = false) {
        pollingTask?.cancel()
        pollingTask = Task { [weak self] in
            if let first { await first.value }
            else if refreshImmediately, let self { await self.refresh() }
            while let self, !Task.isCancelled {
                let interval = self.fastPolling ? 2 : 15
                try? await Task.sleep(for: .seconds(interval))
                guard !Task.isCancelled else { return }
                await self.refresh()
            }
        }
    }

    func refresh() async {
        let client = self.client
        let models: [ServedModel]?
        do {
            models = try await client.listModels()
        } catch {
            if Task.isCancelled || error is CancellationError || (error as? URLError)?.code == .cancelled {
                return
            }
            models = nil
            log.error("Server check failed: \(error.localizedDescription, privacy: .public)")
        }
        guard !Task.isCancelled else { return }
        state = Self.resolve(config: client.config, models: models, isLlamaInstalled: Self.isLlamaInstalled)
        if state != .holoNotInstalled { installRequested = false }
    }

    func downloadLlama() {
        NSWorkspace.shared.open(Self.llamaDownloadURL)
    }

    func openLlama() {
        guard let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: Self.llamaBundleID) else {
            downloadLlama()
            return
        }
        let configuration = NSWorkspace.OpenConfiguration()
        configuration.activates = false  // Llama lives in the menu bar; keep Dive Setup in front
        NSWorkspace.shared.openApplication(at: url, configuration: configuration)
    }

    func installHolo() {
        installRequested = true
        NSWorkspace.shared.open(Self.holoInstallURL)
    }

    /// Call when Setup closes: the download may have been cancelled in Llama, and the next Setup should
    /// offer to install again. Clicking while it's still downloading is harmless, as Llama continues it.
    func forgetInstallRequest() {
        installRequested = false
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
