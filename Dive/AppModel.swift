import CoreGraphics
import Foundation
import Observation
import os

enum Logging {
    /// Stream with: log stream --predicate 'subsystem == "com.erusev.Dive"' --level debug
    static let subsystem = "com.erusev.Dive"
}

/// What the agent is doing; drives the menu-bar icon and the overlay.
enum AgentState {
    case idle, listening, thinking, acting

    var title: String {
        switch self {
        case .idle: "Idle"
        case .listening: "Listening"
        case .thinking: "Thinking"
        case .acting: "Acting"
        }
    }

    /// The SF Symbol shown in the menu bar for this state; `nil` when idle, where the Dive logo shows instead.
    var symbol: String? {
        switch self {
        case .idle: nil
        case .listening: "waveform"
        case .thinking: "ellipsis.circle"
        case .acting: "cursorarrow.rays"
        }
    }
}

/// App-wide state, shared by the menu, the windows and the overlay.
@MainActor @Observable
final class AppModel {
    let settings: AppSettings
    let permissions = Permissions()
    let server: ModelServer
    var agentState = AgentState.idle

    // The current run, if any.
    private(set) var narration: String?
    private(set) var step = 0
    private var runTask: Task<AgentOutcome, Never>?
    var isRunning: Bool { runTask != nil }

    // Follow-ups: a new task within 5 minutes of the last one continues its conversation, as long as the
    // prompt stays well inside llama.app's 32k context. "New Conversation" in the menu starts over.
    private static let conversationTimeout: TimeInterval = 5 * 60
    private static let conversationTokenLimit = 20_000
    private var conversation: Agent?
    private var conversationModel: String?
    private var lastRunEnded: Date?
    var hasConversation: Bool { conversation != nil }
    private var activeAgent: Agent? { isRunning ? conversation : nil }

    // What the overlay shows besides the live run.
    /// How the last run ended, or a problem to report ("Speech recognition is still loading"), shown for a few seconds.
    private(set) var notice: Notice?
    /// Where clicks land, for the ripple animation.
    private(set) var ripples: [Ripple] = []
    /// Counts the agent's mouse presses; each new one presses Dive's on-screen pointer.
    private(set) var pointerPresses = 0

    struct Notice: Equatable {
        let id = UUID()
        var text: String
        var isError: Bool
        /// How to use Dive, rather than the result of a task: shown with a microphone instead of a check mark.
        var isHint = false
    }

    struct Ripple: Identifiable, Equatable {
        let id = UUID()
        let point: CGPoint  // global screen points
    }

    /// What the overlay should show right now, in display priority order.
    enum OverlayMode {
        case idle
        case listening(transcript: String)
        case working(narration: String?, acting: Bool, inControl: Bool)
        case notice(Notice)

        /// True while the agent is actively driving the screen (not while paused for speech).
        var inControl: Bool {
            if case .working(_, _, true) = self { return true }
            return false
        }

        /// True while Dive is working (shown as a compact pill next to Dive's pointer).
        var isWorking: Bool {
            if case .working = self { return true }
            return false
        }

        /// True while you and Dive are talking (listening or final notice), shown in the bottom pill.
        var isConversation: Bool {
            switch self {
            case .listening, .notice: true
            case .idle, .working: false
            }
        }
    }

    var overlayMode: OverlayMode {
        if isListening { return .listening(transcript: transcript) }
        if isRunning || agentState != .idle {
            return .working(narration: narration, acting: agentState == .acting, inControl: isRunning)
        }
        if let notice { return .notice(notice) }
        return .idle
    }

    // Voice.
    let speech: SpeechToText = AppleSpeechToText()
    private let microphone = MicrophoneSource()
    private(set) var speechReady = false
    var isListening: Bool { agentState == .listening }
    /// The words heard so far while the push-to-talk key is held (for the overlay).
    private(set) var transcript = ""

    private let log = Logger(subsystem: Logging.subsystem, category: "app")

    /// The menu-bar icon: a warning while setup is incomplete, otherwise the agent state.
    /// `nil` means idle and ready: the menu bar shows the Dive logo.
    var menuBarSymbol: String? {
        if agentState == .idle, !permissions.allGranted || !server.isReady { return "exclamationmark.triangle" }
        return agentState.symbol
    }

    init() {
        settings = AppSettings()
        server = ModelServer(settings: settings)
    }

    func start() {
        permissions.startPolling()
        server.startPolling()
        speech.onPartial = { [weak self] text in self?.transcript = text }
        Task {
            do {
                try await speech.prepare()
                speechReady = true
            } catch {
                log.error("Speech recognition unavailable: \(String(describing: error), privacy: .public)")
                print("Speech recognition unavailable: \(error)")
            }
        }
    }

    /// Forgets earlier tasks: the next one starts a fresh conversation.
    func newConversation() {
        conversation = nil
    }

    /// Runs `text` as a task and returns how it ended. Prints progress to stdout (seen with `--task`).
    func run(task text: String) async -> AgentOutcome {
        // A new task replaces a running one; wait for it to wind down before reusing its conversation.
        let previous = runTask
        stop()
        _ = await previous?.value
        notice = nil
        await server.refresh()
        guard case .ready(let modelID) = server.state else {
            agentState = .idle
            let outcome = AgentOutcome.failed(server.state.problem)
            show(outcome)
            return outcome
        }
        let runLog = try? RunLog.create()
        let continues = conversation != nil && conversationModel == modelID
            && Date().timeIntervalSince(lastRunEnded ?? .distantPast) < Self.conversationTimeout
            && (conversation?.promptTokens ?? 0) < Self.conversationTokenLimit
        let agent: Agent
        if continues, let existing = conversation {
            agent = existing
        } else {
            let config = AgentConfig(model: modelID, maxSteps: settings.maxSteps)
            let executor = ActionExecutor()
            executor.onButton = { [weak self] down in
                Task { @MainActor in
                    // A click shows the system pointer again: hide it at once, not at the next frame.
                    SystemPointer.hide()
                    if down { self?.pointerPresses += 1 }
                }
            }
            agent = Agent(client: server.client,
                          executor: executor, config: config,
                          onEvent: { [weak self] event in self?.handle(event) })
        }
        conversation = agent
        conversationModel = modelID
        step = 0
        narration = nil
        print("Task: \(text)\(continues ? " (follow-up)" : "")\nModel: \(modelID)\nRun folder: \(runLog?.folder.path ?? "-")")
        log.info("Task started: \(text, privacy: .public)")

        let task = Task { await agent.run(task: text, log: runLog) }
        runTask = task
        let outcome = await task.value
        if runTask == task {
            runTask = nil
            agentState = .idle
            narration = nil
        }
        lastRunEnded = Date()
        server.noteModelUse()
        show(outcome)
        print("\n" + StepTimings.summaryTable(agent.timings) + "\n\n" + outcome.summary)
        log.info("Task ended: \(outcome.summary, privacy: .public)")
        return outcome
    }

    /// Shows how a run ended, in plain words, for a few seconds.
    private func show(_ outcome: AgentOutcome) {
        switch outcome {
        case .answered(let text): showNotice(text, isError: false)
        case .maxSteps: showNotice("Gave up: used all \(settings.maxSteps) steps", isError: true)
        case .aborted: showNotice("Stopped", isError: false)
        case .failed(let message): showNotice(message, isError: true)
        }
    }

    /// Everything is granted and the model is loaded or loadable: a press of the push-to-talk key will work.
    var isReadyToUse: Bool { permissions.allGranted && server.isReady }

    /// Tells a new user how to use Dive, in the pill where it will listen. Pressing the key replaces it.
    func showPushToTalkHint() {
        guard !isRunning, !isListening else { return }
        showNotice("Dive is ready. Hold \(settings.pushToTalkKey.title), say what you want done, and let go.",
                   isHint: true, seconds: 12)
    }

    func showNotice(_ text: String, isError: Bool = false, isHint: Bool = false, seconds: Double? = nil) {
        let notice = Notice(text: text, isError: isError, isHint: isHint)
        self.notice = notice
        Task {
            try? await Task.sleep(for: .seconds(seconds ?? (isError ? 8 : 6)))
            if self.notice == notice { self.notice = nil }
        }
    }

    // MARK: - Voice

    /// Push-to-talk pressed. During a run this first stops the in-flight step, so the agent stops
    /// acting while you speak.
    func beginListening() {
        guard !isListening else { return }
        guard speechReady else {
            print("Speech recognition is not ready yet")
            log.error("Push-to-talk pressed, but speech recognition is not ready")
            showNotice("Speech recognition is still loading. Try again in a moment.", isError: true)
            return
        }
        server.warmUpModel()
        notice = nil
        activeAgent?.interrupt()
        do {
            let feeder = try speech.start()
            try microphone.start(feeding: feeder)
        } catch {
            print("Cannot listen: \(error)")
            log.error("Cannot listen: \(String(describing: error), privacy: .public)")
            showNotice("Cannot listen: \(error)", isError: true)
            Task { await speech.cancel() }
            activeAgent?.resume(with: nil)
            return
        }
        transcript = ""
        agentState = .listening
        log.info("Listening")
    }

    /// Push-to-talk released: the transcript becomes a new task, or an update to the running one.
    func endListening() {
        guard isListening else { return }
        microphone.stop()
        Task { _ = await handleUtterance(await speech.finish()) }
    }

    /// Another key was pressed with push-to-talk held: it was a shortcut, not speech. Resume as before.
    func cancelListening() {
        guard isListening else { return }
        microphone.stop()
        Task { await speech.cancel() }
        activeAgent?.resume(with: nil)
        agentState = isRunning ? .thinking : .idle
    }

    /// `--utterance`: feeds an audio file through the same recognizer as the microphone, then runs
    /// what was heard as a new task.
    func speak(file url: URL) async -> AgentOutcome? {
        guard speechReady else {
            print("Speech recognition is not ready yet")
            return .failed("speech recognition is not ready")
        }
        do {
            let feeder = try speech.start()
            transcript = ""
            agentState = .listening
            print("Speaking: \(url.lastPathComponent)")
            fflush(stdout)
            try await FileSource.feed(url, into: feeder)
        } catch {
            print("Cannot read \(url.path): \(error)")
        }
        return await handleUtterance(await speech.finish())
    }

    /// Waits until speech recognition is ready (used by `--utterance` right after launch).
    func waitForSpeech() async {
        while !speechReady { try? await Task.sleep(for: .milliseconds(100)) }
    }

    private func handleUtterance(_ text: String) async -> AgentOutcome? {
        log.info("Heard: \(text, privacy: .public)")
        print("Heard: \(text.isEmpty ? "(nothing)" : text)")
        fflush(stdout)
        if isRunning {
            // Holding the key and saying nothing aborts; saying something steers the run.
            if text.isEmpty {
                stop()
                activeAgent?.resume(with: nil)
            } else {
                agentState = .thinking
                activeAgent?.resume(with: text)
            }
            return nil
        }
        if !text.isEmpty {
            agentState = .thinking
            return await run(task: text)
        }
        agentState = .idle
        showNotice("Didn't hear anything", isError: false)
        return nil
    }

    /// Aborts the current run (Esc, the menu, or a new task). The in-flight request or action stops at once.
    func stop() {
        if isListening {
            microphone.stop()
            Task { await speech.cancel() }
        }
        guard let runTask else {
            agentState = .idle
            return
        }
        agentState = .idle
        runTask.cancel()
        print("Aborting…")
    }

    private func handle(_ event: AgentEvent) {
        switch event {
        case .capturing(let step):
            self.step = step
            agentState = .thinking
        case .thinking(let step):
            agentState = .thinking
            print("\n[\(step)] thinking…")
        case .hints(let hints):
            for hint in hints { print("    · \(hint)") }
        case .message(let text):
            print("    \(text.replacingOccurrences(of: "\n", with: " "))")
        case .acting(_, let line, let call):
            agentState = .acting
            narration = line
            print("    → \(line)  \(call.name) \(call.arguments)")
        case .acted(_, let result):
            if result.didClick, let point = result.point {
                let ripple = Ripple(point: point)
                ripples.append(ripple)
                Task {
                    // A little longer than the ripple's 1 s animation, so it is removed after it has faded.
                    try? await Task.sleep(for: .seconds(1.2))
                    self.ripples.removeAll { $0.id == ripple.id }
                }
            }
            if !result.ok || result.message != "ok" { print("    \(result.ok ? "↪" : "✗") \(result.message)") }
        }
        fflush(stdout)
    }
}
