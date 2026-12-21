import Foundation

/// Writes one run to `~/Library/Application Support/Dive/runs/<timestamp>/`:
///
/// - `task.txt` -- the task and model
/// - `step-NN.png` -- the screenshot the model saw
/// - `step-NN.json` -- the full request (screenshots replaced by their file names), the full response
///   (message, reasoning, tool calls, server timings), the executed actions and the step's timings
/// - `summary.txt` -- the per-step timing table and the outcome
@MainActor
public final class RunLog {
    public let folder: URL

    public static var runsRoot: URL {
        URL.applicationSupportDirectory.appending(path: "Dive/runs", directoryHint: .isDirectory)
    }

    /// Creates a new timestamped run folder and returns a `RunLog` writing into it.
    public static func create(suffix: String? = nil) throws -> RunLog {
        let formatter = DateFormatter()
        formatter.dateFormat = "yyyyMMdd-HHmmss"
        var name = formatter.string(from: Date())
        if let suffix { name += "-" + suffix }
        let url = runsRoot.appending(path: name, directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return RunLog(folder: url)
    }

    public init(folder: URL) {
        self.folder = folder
    }

    public func write(task: String, model: String) {
        save("task: \(task)\nmodel: \(model)\n", as: "task.txt")
    }

    public static func screenshotFileName(step: Int) -> String {
        String(format: "step-%02d.png", step)
    }

    public func saveScreenshot(_ pngData: Data, step: Int) {
        try? pngData.write(to: folder.appending(path: Self.screenshotFileName(step: step)))
    }

    public func saveStep(_ step: Int, request: [String: Any], response: CompletionResult,
                         actions: [[String: Any]], timing: StepTimings) {
        let record: [String: Any] = [
            "step": step,
            "request": request,
            "response": [
                "content": response.content,
                "reasoning": response.reasoning,
                "tool_calls": response.toolCalls.map { ["id": $0.id, "name": $0.name, "arguments": $0.arguments] },
                "finish_reason": response.finishReason ?? NSNull(),
                "prompt_tokens": response.promptTokens ?? NSNull(),
                "cached_prompt_tokens": response.cachedPromptTokens ?? NSNull(),
                "completion_tokens": response.completionTokens ?? NSNull(),
                "time_to_first_token_s": response.timeToFirstToken ?? NSNull(),
                "total_s": response.total,
            ] as [String: Any],
            "actions": actions,
            "timings_s": [
                "capture": timing.capture, "prefill": timing.prefill, "prefill_tokens": timing.prefillTokens,
                "cached_tokens": timing.cachedTokens, "decode": timing.decode, "decode_tokens": timing.decodeTokens,
                "model": timing.model, "execution": timing.execution,
            ] as [String: Any],
        ]
        guard let data = try? JSONSerialization.data(withJSONObject: record, options: [.prettyPrinted, .sortedKeys]) else { return }
        try? data.write(to: folder.appending(path: String(format: "step-%02d.json", step)))
    }

    public func write(summary: String, outcome: AgentOutcome) {
        save(summary + "\n\n" + outcome.summary + "\n", as: "summary.txt")
    }

    private func save(_ text: String, as name: String) {
        try? text.write(to: folder.appending(path: name), atomically: true, encoding: .utf8)
    }
}
