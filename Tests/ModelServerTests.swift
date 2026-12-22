import Foundation
import Testing
@testable import Dive

/// How `ModelServer.resolve` decides the model state from the server response, `DIVE_BASE_URL` /
/// `DIVE_MODEL` and whether `app.llama.Llama` is installed.
struct ModelServerTests {
    let defaultConfig = ServerConfig()
    let customConfig = ServerConfig(baseURL: URL(string: "http://localhost:8080/v1")!, model: nil, isCustomServer: true)

    @Test func readyWhenDefaultServerServesHolo4EvenWithoutLlamaApp() {
        var checkedLlama = false
        let state = ModelServer.resolve(
            config: defaultConfig,
            models: [ServedModel(id: "Hcompany/Holo4-35B-A3B-GGUF:Q4_K_M")],
            isLlamaInstalled: { checkedLlama = true; return false }
        )
        #expect(state == .ready(model: "Hcompany/Holo4-35B-A3B-GGUF:Q4_K_M"))
        #expect(!checkedLlama)
        #expect(state.isReady)
        #expect(!state.opensSetupAtLaunch)
    }

    @Test func llamaNotRunningWhenDefaultServerUnreachableAndLlamaInstalled() {
        let state = ModelServer.resolve(
            config: defaultConfig,
            models: nil,
            isLlamaInstalled: { true }
        )
        #expect(state == .llamaNotRunning)
        #expect(!state.isReady)
        #expect(!state.opensSetupAtLaunch)
        #expect(state.problem == "Llama isn’t running")
    }

    @Test func llamaNotInstalledWhenDefaultServerUnreachableAndLlamaMissing() {
        let state = ModelServer.resolve(
            config: defaultConfig,
            models: nil,
            isLlamaInstalled: { false }
        )
        #expect(state == .llamaNotInstalled)
        #expect(!state.isReady)
        #expect(state.opensSetupAtLaunch)
        #expect(state.problem == "Llama isn’t installed")
    }

    @Test func holoNotInstalledWhenDefaultServerAnswersWithoutHolo4() {
        var checkedLlama = false
        let state = ModelServer.resolve(
            config: defaultConfig,
            models: [ServedModel(id: "Qwen4-35B-A3B")],
            isLlamaInstalled: { checkedLlama = true; return false }
        )
        #expect(state == .holoNotInstalled)
        #expect(!checkedLlama)
        #expect(state.opensSetupAtLaunch)
        #expect(state.problem == "Holo4 model isn’t installed")
    }

    @Test func customServerUnreachableNeverSuggestsLlama() {
        var checkedLlama = false
        let state = ModelServer.resolve(
            config: customConfig,
            models: nil,
            isLlamaInstalled: { checkedLlama = true; return false }
        )
        #expect(state == .serverUnreachable("http://localhost:8080/v1"))
        #expect(!checkedLlama)
        #expect(!state.opensSetupAtLaunch)
        #expect(!state.problem.localizedCaseInsensitiveContains("llama"))
    }

    @Test func customServerWithoutHolo4NeverSuggestsLlama() {
        let state = ModelServer.resolve(
            config: customConfig,
            models: [ServedModel(id: "other-model")],
            isLlamaInstalled: { false }
        )
        #expect(state == .noSuitableModel("No suitable model on http://localhost:8080/v1"))
        #expect(state.opensSetupAtLaunch)
        #expect(!state.problem.localizedCaseInsensitiveContains("llama"))
    }

    @Test func customServerReadyWhenServingHolo4() {
        let state = ModelServer.resolve(
            config: customConfig,
            models: [ServedModel(id: "Hcompany/Holo4-27B-GGUF:Q4_K_M")],
            isLlamaInstalled: { false }
        )
        #expect(state == .ready(model: "Hcompany/Holo4-27B-GGUF:Q4_K_M"))
    }

    /// Llama's default context is 4k, which fails on the first request, so Setup has to ask for more.
    @Test(arguments: [(4096, false), (16384, false), (32768, true), (262_144, true)])
    func needsA32kContext(size: Int, isReady: Bool) {
        let state = ModelServer.resolve(
            config: defaultConfig,
            models: [ServedModel(id: "Hcompany/Holo4-35B-A3B-GGUF:Q4_K_M", contextSize: size)],
            isLlamaInstalled: { true }
        )
        #expect(state.isReady == isReady)
        #expect(state.opensSetupAtLaunch == !isReady)
    }

    @Test func readsContextSizeFromPreset() {
        #expect(ServedModel.contextSize(inPreset: "[Holo4]\nlog-colors = off\nctx-size = 4096\nmodel = /a=b.gguf\n") == 4096)
        #expect(ServedModel.contextSize(inPreset: "[Holo4]\nmodel = /a.gguf\n") == nil)
    }

    @Test func requestedModelMissingReportsRequestedName() {
        let config = ServerConfig(baseURL: ServerConfig.defaultBaseURL, model: "Holo4-27B", isCustomServer: false)
        let state = ModelServer.resolve(
            config: config,
            models: [ServedModel(id: "Hcompany/Holo4-35B-A3B-GGUF:Q4_K_M")],
            isLlamaInstalled: { true }
        )
        #expect(state == .noSuitableModel("Holo4-27B isn’t served"))
        #expect(state.opensSetupAtLaunch)
    }

    @Test @MainActor func cancelledRefreshDoesNotOverwriteState() async {
        let server = ModelServer(settings: AppSettings())
        #expect(server.state == .checking)

        let task = Task { @MainActor in
            withUnsafeCurrentTask { $0?.cancel() }
            await server.refresh()
        }
        await task.value
        #expect(server.state == .checking)
    }
}
