import Foundation

/// Where the local model server lives. Defaults to llama.app; overridable with env vars
/// (`DIVE_BASE_URL`, `DIVE_MODEL`) so scripts and the app share one convention.
struct ServerConfig: Sendable {
    static let defaultBaseURL = URL(string: "http://localhost:9931/v1")!

    var baseURL = defaultBaseURL
    var model: String?
    /// True when `DIVE_BASE_URL` is set, so Dive treats it as a custom server and never suggests Llama.app.
    var isCustomServer = false
}

/// One entry of `GET /v1/models`.
struct ServedModel: Equatable, Sendable {
    var id: String
    /// The context size the server runs it with, in tokens. Nil if the server doesn't say (only llama.cpp's
    /// router, which Llama uses, does).
    var contextSize: Int?

    /// Reads `ctx-size` from a llama.cpp model preset: INI text with one `key = value` per line.
    static func contextSize(inPreset preset: String) -> Int? {
        for line in preset.split(separator: "\n") {
            let parts = line.split(separator: "=", maxSplits: 1).map { $0.trimmingCharacters(in: .whitespaces) }
            if parts.count == 2, parts[0] == "ctx-size" { return Int(parts[1]) }
        }
        return nil
    }
}

/// One tool call as returned by the model. `arguments` is the raw JSON string from the server.
struct ToolCall: Sendable {
    var id = ""
    var name: String
    var arguments: String

    /// The arguments decoded as a JSON object (empty if the model sent malformed JSON).
    var argumentsObject: [String: Any] {
        guard let data = arguments.data(using: .utf8),
              let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any]
        else { return [:] }
        return object
    }
}

/// Everything we learn from one streamed chat completion, including timings for the per-step table.
struct CompletionResult: Sendable {
    var content = ""
    var reasoning = ""
    var toolCalls: [ToolCall] = []
    var finishReason: String?

    /// Wall-clock time from sending the request to the first streamed token of any kind
    /// (reasoning, content or tool call). With llama.cpp this is roughly the prefill time.
    var timeToFirstToken: TimeInterval?
    /// Wall-clock time for the whole request.
    var total: TimeInterval = 0

    // Server-reported numbers (llama.cpp `timings` and OpenAI `usage`), when present.
    var promptTokens: Int?
    var cachedPromptTokens: Int?
    var completionTokens: Int?
    var prefillMs: Double?
    var prefillTokens: Int?
    var decodeMs: Double?
    var decodeTokens: Int?
}

enum LLMError: Error, CustomStringConvertible {
    case http(Int, String)

    var description: String {
        switch self {
        case .http(let code, let body): return "HTTP \(code): \(body.prefix(500))"
        }
    }
}

/// Minimal client for an OpenAI-compatible server (llama.app / llama-server).
/// Uses untyped JSON for requests so the Holo tool schema can be written as plain dictionaries.
final class LLMClient: Sendable {
    let config: ServerConfig
    private let session: URLSession

    private static let sharedSession: URLSession = {
        let configuration = URLSessionConfiguration.ephemeral
        // The first request to a model makes llama.app load it, which can take a while.
        configuration.timeoutIntervalForRequest = 600
        configuration.timeoutIntervalForResource = 900
        return URLSession(configuration: configuration)
    }()

    /// Short-timeout session for `/v1/models` health checks so a hung server never stalls Setup or push-to-talk.
    private static let probeSession: URLSession = {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.timeoutIntervalForRequest = 5
        configuration.timeoutIntervalForResource = 5
        return URLSession(configuration: configuration)
    }()

    init(config: ServerConfig) {
        self.config = config
        self.session = Self.sharedSession
    }

    /// `GET /v1/models`: the models the server can serve.
    func listModels() async throws -> [ServedModel] {
        let (data, response) = try await Self.probeSession.data(from: config.baseURL.appending(path: "models"))
        try Self.check(response, data)
        let object = try JSONSerialization.jsonObject(with: data) as? [String: Any]
        let entries = object?["data"] as? [[String: Any]] ?? []
        return entries.compactMap { entry in
            guard let id = entry["id"] as? String else { return nil }
            let preset = (entry["status"] as? [String: Any])?["preset"] as? String
            return ServedModel(id: id, contextSize: preset.flatMap(ServedModel.contextSize(inPreset:)))
        }
    }

    /// Sends a streamed chat completion and collects the result.
    /// `body` must not include `model` or `stream`; they are filled in here.
    func complete(model: String, body: [String: Any]) async throws -> CompletionResult {
        var body = body
        body["model"] = model
        body["stream"] = true
        body["stream_options"] = ["include_usage": true]

        var request = URLRequest(url: config.baseURL.appending(path: "chat/completions"))
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        // Sorted keys: Swift dictionaries have no stable order, and the tool schemas are rendered into the
        // prompt as JSON. Without this, each request's prompt differed near the start and llama.cpp
        // could not reuse its prompt cache (every step re-read the whole prompt).
        request.httpBody = try JSONSerialization.data(withJSONObject: body, options: [.sortedKeys])

        let start = Date()
        let (bytes, response) = try await session.bytes(for: request)
        if let http = response as? HTTPURLResponse, http.statusCode != 200 {
            var text = ""
            for try await line in bytes.lines { text += line }
            throw LLMError.http(http.statusCode, text)
        }

        var result = CompletionResult()
        // Tool calls stream in pieces keyed by `index`; arguments arrive as string fragments.
        var calls: [Int: ToolCall] = [:]

        for try await line in bytes.lines {
            guard line.hasPrefix("data: ") else { continue }
            let payload = line.dropFirst(6)
            if payload == "[DONE]" { break }
            guard let chunk = try? JSONSerialization.jsonObject(with: Data(payload.utf8)) as? [String: Any] else { continue }

            if let choice = (chunk["choices"] as? [[String: Any]])?.first {
                if let reason = choice["finish_reason"] as? String { result.finishReason = reason }
                if let delta = choice["delta"] as? [String: Any] {
                    var gotToken = false
                    // llama.cpp streams thinking as `reasoning_content`; some servers use `reasoning`.
                    if let text = (delta["reasoning_content"] ?? delta["reasoning"]) as? String, !text.isEmpty {
                        result.reasoning += text
                        gotToken = true
                    }
                    if let text = delta["content"] as? String, !text.isEmpty {
                        result.content += text
                        gotToken = true
                    }
                    for fragment in delta["tool_calls"] as? [[String: Any]] ?? [] {
                        let index = fragment["index"] as? Int ?? 0
                        var call = calls[index] ?? ToolCall(id: "", name: "", arguments: "")
                        if let id = fragment["id"] as? String { call.id = id }
                        if let function = fragment["function"] as? [String: Any] {
                            if let name = function["name"] as? String { call.name += name }
                            if let args = function["arguments"] as? String { call.arguments += args }
                        }
                        calls[index] = call
                        gotToken = true
                    }
                    if gotToken, result.timeToFirstToken == nil {
                        result.timeToFirstToken = Date().timeIntervalSince(start)
                    }
                }
            }
            if let usage = chunk["usage"] as? [String: Any] {
                result.promptTokens = usage["prompt_tokens"] as? Int
                result.completionTokens = usage["completion_tokens"] as? Int
                result.cachedPromptTokens = (usage["prompt_tokens_details"] as? [String: Any])?["cached_tokens"] as? Int
            }
            if let timings = chunk["timings"] as? [String: Any] {
                result.prefillMs = timings["prompt_ms"] as? Double
                result.prefillTokens = timings["prompt_n"] as? Int
                result.decodeMs = timings["predicted_ms"] as? Double
                result.decodeTokens = timings["predicted_n"] as? Int
                // llama.cpp reports the prompt tokens it reused from its cache here.
                if result.cachedPromptTokens == nil { result.cachedPromptTokens = timings["cache_n"] as? Int }
            }
        }

        result.total = Date().timeIntervalSince(start)
        result.toolCalls = calls.keys.sorted().compactMap { calls[$0] }
        return result
    }

    private static func check(_ response: URLResponse, _ data: Data) throws {
        if let http = response as? HTTPURLResponse, http.statusCode != 200 {
            throw LLMError.http(http.statusCode, String(decoding: data, as: UTF8.self))
        }
    }
}

/// Picks which served model to use from `GET /v1/models`.
enum ModelResolver {
    /// Tried in order when no model is configured. Only Holo4 models: the prompt and tools are made for them.
    static let preferredPatterns = ["Holo4-35B-A3B", "Holo4"]

    /// The model to use from `ids`, or nil if none fits.
    /// `requested` (from `DIVE_MODEL`) matches an id exactly, else as a case-insensitive substring.
    static func pick(requested: String?, from ids: [String]) -> String? {
        if let requested, !requested.isEmpty {
            if ids.contains(requested) { return requested }
            return ids.first { $0.localizedCaseInsensitiveContains(requested) }
        }
        for pattern in preferredPatterns {
            if let id = ids.first(where: { $0.localizedCaseInsensitiveContains(pattern) }) { return id }
        }
        return nil
    }
}
