import CoreGraphics
import Foundation

/// How a run ended.
public enum AgentOutcome: Sendable {
    case answered(String)
    case maxSteps
    case aborted
    case failed(String)

    public var succeeded: Bool {
        if case .answered = self { return true }
        return false
    }

    public var summary: String {
        switch self {
        case .answered(let text): "Done: \(text)"
        case .maxSteps: "Stopped: step limit reached"
        case .aborted: "Stopped by the user"
        case .failed(let message): "Failed: \(message)"
        }
    }
}

/// What the agent is doing right now, for the menu-bar icon, the overlay and the console.
public enum AgentEvent: Sendable {
    case capturing(step: Int)
    case thinking(step: Int)
    /// The model's optional message (Holo narrates its plan in `content`).
    case message(String)
    /// Facts added to the observation for the model (see `ScreenHints`).
    case hints([String])
    /// About to perform this call, with its resolved human-readable narration.
    case acting(step: Int, narration: String, call: ToolCall)
    case acted(call: ToolCall, result: ActionResult)
}

/// Durations of one step, in seconds. Prefill and decode come from llama.cpp's own timings.
public struct StepTimings: Sendable {
    /// The step number (an interrupted step has no timings, so this can skip).
    public var step = 0
    public var capture: Double = 0
    public var prefill: Double = 0
    public var prefillTokens: Int = 0
    public var cachedTokens: Int = 0
    public var decode: Double = 0
    public var decodeTokens: Int = 0
    /// Wall-clock time of the whole model request (prefill + decode + overhead).
    public var model: Double = 0
    public var execution: Double = 0
    public var actions: [String] = []
}

public struct AgentConfig: Sendable {
    public var model: String
    public var maxSteps: Int
    /// Screenshot width sent to the model. On a 2056x1329 pt Retina display, 1280 px shrinks small
    /// UI text (~5.5 px) and puts tiny controls (e.g. Calendar date-picker cells) below one 32x32
    /// vision token; 1600 px (~1.65k tokens, +~0.7 s prefill with batched eviction) makes both
    /// legible and lifts date-picker clicks from 0/5 to 4/5.
    public var screenshotWidth = 1600
    /// H Company: keep at most the last 3 screenshots; more degrades accuracy.
    /// When a 4th arrives, all but the newest are dropped at once (see `evictOldScreenshots`).
    public var maxImages = 3
    public var temperature = 0.8
    /// Holo's reasoning before each action. Off roughly halves a step (about 2 s instead of 4 s on
    /// `Holo4-35B-A3B`): most of a step is the model writing, and the reasoning is most of what it writes.
    public var thinking = true
    /// Pause after acting, so the UI can finish reacting before the next screenshot.
    public var settleDelay = 0.4
    /// Also list the frontmost app's controls in each observation and offer `ax_press` / `ax_set_value`,
    /// so the model can act on controls by name (see `AXTools` and `AXListing`).
    public var accessibility = true

    public init(model: String, maxSteps: Int) {
        self.model = model
        self.maxSteps = maxSteps
    }
}

/// The agent loop: screenshot -> model -> actions -> repeat, until the model calls `answer`,
/// the step limit is hit, or the surrounding Task is cancelled (Esc, the hotkey, or a new command).
///
/// The message history follows H Company's Holo conventions: system prompt, task, then for each step a
/// `<observation>` user message with the screenshot, the assistant's tool calls (without its reasoning),
/// and one `tool` message per call. Older screenshots become `[screenshot evicted]`, keeping their wrapper.
/// The system prompt and tool list never change during a run, so llama.cpp reuses its prompt cache.
@MainActor
public final class Agent {
    private let client: LLMClient
    private let executor: ActionExecutor
    private let config: AgentConfig
    private var log: RunLog?
    private let onEvent: (AgentEvent) -> Void

    private var messages: [Message] = []
    /// The task for the current run, plus any mid-run voice updates, repeated at the end of each
    /// observation so the target isn't buried behind the screenshot and accessibility listing.
    private var currentTask = ""
    private var taskUpdates: [String] = []
    /// Spoken or typed updates that arrived mid-run; added before the next observation.
    private var pendingUpdates: [String] = []
    /// The previous step's screenshot, shrunk, to tell the model when its action changed nothing.
    private var lastThumbnail: ScreenHints.Thumbnail?
    /// The accessibility listing in the latest observation, which the model's refs point into.
    private var listing: AXListing?
    public private(set) var timings: [StepTimings] = []
    /// Prompt size of the latest request, to decide when a conversation is too long to continue.
    public private(set) var promptTokens = 0

    private var isInterrupted = false
    private var stepTask: Task<StepEnd, Never>?
    private var resumeContinuation: CheckedContinuation<Void, Never>?

    public init(client: LLMClient, executor: ActionExecutor, config: AgentConfig,
                onEvent: @escaping (AgentEvent) -> Void) {
        self.client = client
        self.executor = executor
        self.config = config
        self.onEvent = onEvent
    }

    /// Stops the in-flight step at once (model request or actions) and holds the run until
    /// `resume(with:)`. Used when the user starts speaking during a run.
    public func interrupt() {
        isInterrupted = true
        stepTask?.cancel()
    }

    /// Continues an interrupted run; `update`, if any, is added as "User update: …".
    public func resume(with update: String?) {
        if let update, !update.isEmpty { pendingUpdates.append(update) }
        isInterrupted = false
        resumeContinuation?.resume()
        resumeContinuation = nil
    }

    /// Runs a task. On an agent that has run before, the task is a follow-up: earlier messages and
    /// tool results stay in the conversation as text (their screenshots are evicted), so follow-ups
    /// like "do it again" refer to what happened before.
    public func run(task: String, log: RunLog? = nil) async -> AgentOutcome {
        self.log = log
        timings = []
        currentTask = task
        taskUpdates = []
        pendingUpdates = []
        isInterrupted = false
        lastThumbnail = nil
        log?.write(task: task, model: config.model)
        if messages.isEmpty {
            messages = [.system(SystemPrompt.make(accessibility: config.accessibility))]
        } else {
            evictOldScreenshots(keeping: 0)  // the screen has changed since; old screenshots would mislead
        }
        messages.append(.user(task))
        let outcome = await loop()
        log?.write(summary: Self.summaryTable(timings), outcome: outcome)
        return outcome
    }

    private enum StepEnd {
        case next
        case answered(String)
        case failed(String)
    }

    private enum StepError: Error {
        case cancelled
        case failed(String)
    }

    private func loop() async -> AgentOutcome {
        for step in 1...max(config.maxSteps, 1) {
            if isInterrupted { await waitForResume() }
            if Task.isCancelled { return .aborted }

            for update in pendingUpdates {
                messages.append(.user("User update: \(update)"))
                taskUpdates.append(update)
            }
            pendingUpdates.removeAll()

            // Each step runs in its own task, so an interruption can cancel just the step, not the run.
            let task = Task { await self.performStep(step) }
            stepTask = task
            let end = await withTaskCancellationHandler { await task.value } onCancel: { task.cancel() }
            stepTask = nil

            if Task.isCancelled { return .aborted }
            if isInterrupted { continue }  // the user is speaking; the next step waits for their update
            switch end {
            case .answered(let text): return .answered(text)
            case .failed(let message): return .failed(message)
            case .next: try? await Task.sleep(for: .seconds(config.settleDelay))
            }
        }
        return .maxSteps
    }

    /// Suspends until `resume(with:)`, or until the run is cancelled.
    private func waitForResume() async {
        await withTaskCancellationHandler {
            await withCheckedContinuation { continuation in
                if isInterrupted { resumeContinuation = continuation } else { continuation.resume() }
            }
        } onCancel: {
            Task { @MainActor in
                self.resumeContinuation?.resume()
                self.resumeContinuation = nil
            }
        }
    }

    /// One screenshot -> model -> actions round. Stops early when cancelled (abort or interruption);
    /// the history stays well-formed either way: every tool call gets a result.
    private func performStep(_ step: Int) async -> StepEnd {
        var timing = StepTimings(step: step)
        do {
            let screenshot = try await observe(step: step, timing: &timing)
            let (request, response) = try await think(step: step, timing: &timing)
            let (records, answer) = await act(step: step, response: response, geometry: screenshot.geometry, timing: &timing)
            timings.append(timing)
            log?.saveStep(step, request: request, response: response, actions: records, timing: timing)
            if let answer, !Task.isCancelled { return .answered(answer) }
            // A step without a tool call is not a stop: keep looping (H Company's guidance).
            return .next
        } catch StepError.cancelled {
            return .next
        } catch StepError.failed(let message) {
            return .failed(message)
        } catch {
            return .failed(error.localizedDescription)
        }
    }

    private func observe(step: Int, timing: inout StepTimings) async throws -> Screenshot {
        if PermissionPrompt.isShowing() { throw StepError.failed(PermissionPrompt.message) }
        onEvent(.capturing(step: step))
        // Before the screenshot, as it can take a moment: the screenshot and the listing should show the same screen.
        if config.accessibility { await WebContent.enable() }
        let start = Date()
        let screenshot: Screenshot
        do {
            screenshot = try await ScreenCapture.captureMainDisplay(width: config.screenshotWidth)
        } catch {
            throw Task.isCancelled ? StepError.cancelled : StepError.failed("screen capture: \(error)")
        }
        timing.capture = Date().timeIntervalSince(start)
        if Task.isCancelled { throw StepError.cancelled }

        let png = screenshot.pngData()
        let imageURL = "data:image/png;base64," + png.base64EncodedString()
        log?.saveScreenshot(png, step: step)

        var hints: [String] = []
        let thumbnail = ScreenHints.thumbnail(screenshot.image)
        if let previous = lastThumbnail, let thumbnail, ScreenHints.isUnchanged(previous, thumbnail) {
            hints.append("The screen did not change after your last action.")
        }
        lastThumbnail = thumbnail
        if let focus = ScreenHints.focusDescription() {
            hints.append("Keyboard focus: \(focus).")
        }
        if !hints.isEmpty { onEvent(.hints(hints)) }

        listing = config.accessibility ? AXListing.capture() : nil
        messages.append(.observation(Observation(
            imageURL: imageURL,
            imageFileName: RunLog.screenshotFileName(step: step),
            hints: hints,
            listing: listing?.text,
            taskReminder: Self.taskReminder(task: currentTask, updates: taskUpdates)
        )))
        evictOldScreenshots()
        return screenshot
    }

    private nonisolated static func requestBody(messages: [Message], config: AgentConfig, forLog: Bool) -> [String: Any] {
        [
            "messages": messages.map { $0.json(forLog: forLog) },
            "tools": HoloTools.all(accessibility: config.accessibility),
            "tool_choice": "required",
            "temperature": config.temperature,
            "max_tokens": 4096,
            "chat_template_kwargs": ["enable_thinking": config.thinking],
        ]
    }

    private func think(step: Int, timing: inout StepTimings) async throws -> ([String: Any], CompletionResult) {
        onEvent(.thinking(step: step))
        let body = Self.requestBody(messages: messages, config: config, forLog: false)
        let logBody = log != nil ? Self.requestBody(messages: messages, config: config, forLog: true) : [:]
        let result: CompletionResult
        do {
            result = try await client.complete(model: config.model, body: body)
        } catch {
            throw Task.isCancelled ? StepError.cancelled : StepError.failed("model request: \(error)")
        }
        if Task.isCancelled { throw StepError.cancelled }

        promptTokens = result.promptTokens ?? 0
        timing.model = result.total
        timing.prefill = (result.prefillMs ?? 0) / 1000
        timing.prefillTokens = result.prefillTokens ?? 0
        timing.cachedTokens = result.cachedPromptTokens ?? 0
        timing.decode = (result.decodeMs ?? 0) / 1000
        timing.decodeTokens = result.decodeTokens ?? 0
        return (logBody, result)
    }

    private func act(step: Int, response: CompletionResult, geometry: ScreenGeometry,
                     timing: inout StepTimings) async -> ([[String: Any]], String?) {
        // Give every call an id; the tool results must point back to them.
        let calls = response.toolCalls.enumerated().map { index, call in
            var call = call
            if call.id.isEmpty { call.id = "call_\(step)_\(index)" }
            return call
        }
        let message = response.content.trimmingCharacters(in: .whitespacesAndNewlines)
        if !message.isEmpty { onEvent(.message(message)) }

        // Only the parsed output goes back into the history, never the reasoning.
        messages.append(.assistant(content: message, toolCalls: calls))

        // If one call fails, the rest are skipped (as the system prompt states).
        var records: [[String: Any]] = []
        let executionStart = Date()
        var failed = false
        var answer: String?
        for call in calls {
            timing.actions.append(call.name)
            if call.name == "answer", answer == nil {
                answer = call.argumentsObject["content"] as? String ?? ""
                messages.append(.tool(callID: call.id, content: "The answer was shown to the user."))
                records.append(["name": call.name, "arguments": call.arguments])
                continue
            }
            let actionResult: ActionResult
            if answer != nil {
                actionResult = ActionResult(ok: false, message: "not run: the task already ended with an answer", point: nil, didClick: false)
            } else if Task.isCancelled {
                actionResult = ActionResult(ok: false, message: "not run: interrupted by the user", point: nil, didClick: false)
            } else if failed {
                actionResult = ActionResult(ok: false, message: "skipped: an earlier call in this step failed", point: nil, didClick: false)
            } else if PermissionPrompt.isShowing() {
                // It came up after the screenshot. The rest of the step is skipped, and the next one ends the run.
                actionResult = ActionResult(ok: false, message: "not run: macOS is asking for permission", point: nil, didClick: false)
                failed = true
            } else {
                let axLabel = (call.argumentsObject["ref"] as? String).flatMap { listing?.label(forRef: $0) }
                onEvent(.acting(step: step, narration: call.narration(axLabel: axLabel), call: call))
                actionResult = HoloTools.accessibilityTools.contains(call.name)
                    ? await AXTools.execute(call, on: listing, executor: executor)
                    : await executor.execute(call, geometry: geometry)
                onEvent(.acted(call: call, result: actionResult))
                failed = !actionResult.ok
            }
            messages.append(.tool(callID: call.id, content: actionResult.message))
            var record: [String: Any] = ["name": call.name, "arguments": call.arguments, "result": actionResult.message]
            if let p = actionResult.point { record["screen_point"] = [p.x, p.y] }
            records.append(record)
        }
        timing.execution = Date().timeIntervalSince(executionStart)
        return (records, answer)
    }

    // MARK: - Message history

    struct Observation: Sendable {
        var imageURL: String
        var imageFileName: String
        var hints: [String] = []
        var listing: String?
        var taskReminder: String
        var evicted = false

        nonisolated func parts(forLog: Bool) -> [[String: Any]] {
            var parts: [[String: Any]] = [["type": "text", "text": "<observation>\n"]]
            if evicted {
                parts.append(["type": "text", "text": "[screenshot evicted]"])
            } else {
                parts.append(["type": "image_url", "image_url": ["url": forLog ? imageFileName : imageURL]])
            }
            parts.append(["type": "text", "text": "\n</observation>"])
            if !hints.isEmpty {
                parts.append(["type": "text", "text": "\n" + hints.joined(separator: "\n")])
            }
            if let listing {
                parts.append(["type": "text", "text": evicted ? "\n[accessibility listing evicted]" : "\n<accessibility>\n" + listing])
            }
            if !evicted {
                parts.append(["type": "text", "text": "\n" + taskReminder])
            }
            return parts
        }
    }

    enum Message: Sendable {
        case system(String)
        case user(String)
        case observation(Observation)
        case assistant(content: String, toolCalls: [ToolCall])
        case tool(callID: String, content: String)

        nonisolated func json(forLog: Bool) -> [String: Any] {
            switch self {
            case .system(let text):
                return ["role": "system", "content": text]
            case .user(let text):
                return ["role": "user", "content": text]
            case .observation(let observation):
                return ["role": "user", "content": observation.parts(forLog: forLog)]
            case .assistant(let content, let calls):
                var dict: [String: Any] = ["role": "assistant", "content": content]
                if !calls.isEmpty {
                    dict["tool_calls"] = calls.map { call in
                        ["id": call.id, "type": "function",
                         "function": ["name": call.name, "arguments": call.arguments]] as [String: Any]
                    }
                }
                return dict
            case .tool(let callID, let content):
                return ["role": "tool", "tool_call_id": callID, "content": content]
            }
        }
    }

    /// Replaces old screenshots with a text placeholder, keeping the `<observation>` wrapper so the
    /// model still sees that a step happened there.
    ///
    /// Screenshots are dropped in batches, not one per step: once there are more than `maxImages`,
    /// only the newest is kept. Changing an earlier message breaks llama.cpp's prompt cache from about
    /// that point, so dropping in batches breaks the cache every 3rd step instead of every step.
    /// `keep` overrides this (0 drops all, for a follow-up task).
    private func evictOldScreenshots(keeping keep: Int? = nil) {
        Self.evictOldScreenshots(in: &messages, maxImages: config.maxImages, keeping: keep)
    }

    static func evictOldScreenshots(in messages: inout [Message], maxImages limit: Int, keeping keep: Int? = nil) {
        let imageCount = messages.reduce(0) { count, message in
            if case .observation(let obs) = message, !obs.evicted { return count + 1 }
            return count
        }
        let maxImages: Int
        if let keep {
            maxImages = keep
        } else if imageCount > limit {
            maxImages = 1
        } else {
            return
        }
        var seen = 0
        for index in messages.indices.reversed() {
            guard case .observation(var obs) = messages[index], !obs.evicted else { continue }
            seen += 1
            if seen > maxImages {
                obs.evicted = true
                obs.imageURL = ""
                if obs.listing != nil { obs.listing = "" }
                messages[index] = .observation(obs)
            }
        }
    }

    /// Placed at the end of every observation so the target sits immediately before the model's
    /// reasoning rather than behind ~2-3k tokens of screenshot and accessibility listing.
    static func taskReminder(task: String, updates: [String]) -> String {
        (["Task: \(task)"] + updates.map { "User update: \($0)" }).joined(separator: "\n")
    }

    /// The per-step table printed at the end of a run.
    public static func summaryTable(_ timings: [StepTimings]) -> String {
        func s(_ value: Double) -> String { String(format: "%6.2f", value) }
        var lines = ["step  capture  prefill (tok, cached)    decode (tok)   model   exec   total  actions"]
        var total = 0.0
        for t in timings {
            let stepTotal = t.capture + t.model + t.execution
            total += stepTotal
            lines.append(String(format: "%4d  %@   %@ (%5d, %5d)  %@ (%4d)  %@ %@  %@  %@",
                                t.step, s(t.capture), s(t.prefill), t.prefillTokens, t.cachedTokens,
                                s(t.decode), t.decodeTokens, s(t.model), s(t.execution), s(stepTotal),
                                t.actions.joined(separator: ", ")))
        }
        if !timings.isEmpty {
            let n = Double(timings.count)
            let mean = { (f: (StepTimings) -> Double) in timings.map(f).reduce(0, +) / n }
            lines.append(String(format: "mean  %@   %@                 %@         %@ %@  %@   (%d steps, %.1fs)",
                                s(mean(\.capture)), s(mean(\.prefill)), s(mean(\.decode)), s(mean(\.model)),
                                s(mean(\.execution)), s(total / n), timings.count, total))
        }
        return lines.joined(separator: "\n")
    }
}
