import Foundation

/// Where the local model server lives. Defaults to llama.app; overridable with env vars
/// (`DIVE_BASE_URL`, `DIVE_MODEL`) so scripts and the app share one convention.
public struct ServerConfig: Sendable {
    public var baseURL: URL
    public var model: String?

    public static let defaultBaseURL = URL(string: "http://localhost:9931/v1")!

    public init(baseURL: URL = ServerConfig.defaultBaseURL, model: String? = nil) {
        self.baseURL = baseURL
        self.model = model
    }

    public static func fromEnvironment() -> ServerConfig {
        let env = ProcessInfo.processInfo.environment
        var config = ServerConfig()
        if let raw = env["DIVE_BASE_URL"], let url = URL(string: raw) { config.baseURL = url }
        if let model = env["DIVE_MODEL"], !model.isEmpty { config.model = model }
        return config
    }
}

/// One tool call as returned by the model. `arguments` is the raw JSON string from the server.
public struct ToolCall: Sendable {
    public var id: String
    public var name: String
    public var arguments: String

    public init(id: String = "", name: String, arguments: String) {
        self.id = id
        self.name = name
        self.arguments = arguments
    }

    /// The arguments decoded as a JSON object (empty if the model sent malformed JSON).
    public var argumentsObject: [String: Any] {
        guard let data = arguments.data(using: .utf8),
              let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any]
        else { return [:] }
        return object
    }
}

/// Everything we learn from one streamed chat completion, including timings for the per-step table.
public struct CompletionResult: Sendable {
    public var content = ""
    public var reasoning = ""
    public var toolCalls: [ToolCall] = []
    public var finishReason: String?

    /// Wall-clock time from sending the request to the first streamed token of any kind
    /// (reasoning, content or tool call). With llama.cpp this is roughly the prefill time.
    public var timeToFirstToken: TimeInterval?
    /// Wall-clock time for the whole request.
    public var total: TimeInterval = 0

    // Server-reported numbers (llama.cpp `timings` and OpenAI `usage`), when present.
    public var promptTokens: Int?
    public var cachedPromptTokens: Int?
    public var completionTokens: Int?
    public var prefillMs: Double?
    public var prefillTokens: Int?
    public var decodeMs: Double?
    public var decodeTokens: Int?
}

public enum LLMError: Error, CustomStringConvertible {
    case http(Int, String)
    case noModels

    public var description: String {
        switch self {
        case .http(let code, let body): return "HTTP \(code): \(body.prefix(500))"
        case .noModels: return "the server lists no models"
        }
    }
}

/// Minimal client for an OpenAI-compatible server (llama.app / llama-server).
/// Uses untyped JSON for requests so the Holo tool schema can be written as plain dictionaries.
public final class LLMClient: Sendable {
    public let config: ServerConfig
    private let session: URLSession

    public init(config: ServerConfig) {
        self.config = config
        let configuration = URLSessionConfiguration.ephemeral
        // The first request to a model makes llama.app load it, which can take a while.
        configuration.timeoutIntervalForRequest = 600
        configuration.timeoutIntervalForResource = 900
        self.session = URLSession(configuration: configuration)
    }

    /// `GET /v1/models`: the ids the server can serve.
    public func listModels() async throws -> [String] {
        let (data, response) = try await session.data(from: config.baseURL.appending(path: "models"))
        try Self.check(response, data)
        let object = try JSONSerialization.jsonObject(with: data) as? [String: Any]
        let entries = object?["data"] as? [[String: Any]] ?? []
        return entries.compactMap { $0["id"] as? String }
    }

    /// Sends a streamed chat completion and collects the result.
    /// `body` must not include `model` or `stream`; they are filled in here.
    public func complete(model: String, body: [String: Any]) async throws -> CompletionResult {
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
public enum ModelResolver {
    /// Tried in order when no model is configured. Only Holo4 models: the prompt and tools are made for them.
    public static let preferredPatterns = ["Holo4-35B-A3B", "Holo4-27B", "Holo4"]

    /// The model to use from `ids`, or nil if none fits.
    /// `requested` (from settings or `DIVE_MODEL`) matches an id exactly, else as a case-insensitive substring.
    public static func pick(requested: String?, from ids: [String]) -> String? {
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
