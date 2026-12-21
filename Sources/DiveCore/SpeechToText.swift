import AVFAudio
import Foundation
import Speech

/// Speech-to-text behind a small protocol, so another engine (WhisperKit, Parakeet) can replace Apple's.
///
/// One utterance at a time: `start()` returns a feeder that audio sources (microphone, file) push buffers
/// into, in any format; `finish()` returns the final transcript.
@MainActor
public protocol SpeechToText: AnyObject {
    /// Called with the whole transcript so far (final + still-changing words) whenever it changes.
    var onPartial: ((String) -> Void)? { get set }
    /// Loads the model (and, the first time, has macOS install it). Call once, early.
    func prepare() async throws
    func start() throws -> AudioFeeder
    func finish() async -> String
    func cancel() async
}

/// Thread-safe entry point for audio: the microphone tap calls `feed` on an audio thread.
/// Converts each buffer to the format the recognizer wants, then hands it on.
public final class AudioFeeder: @unchecked Sendable {
    private let lock = NSLock()
    private let targetFormat: AVAudioFormat
    private let sink: @Sendable (AVAudioPCMBuffer) -> Void
    private var converter: AVAudioConverter?
    private var isOpen = true

    init(targetFormat: AVAudioFormat, sink: @escaping @Sendable (AVAudioPCMBuffer) -> Void) {
        self.targetFormat = targetFormat
        self.sink = sink
    }

    public func feed(_ buffer: AVAudioPCMBuffer) {
        lock.lock()
        defer { lock.unlock() }
        guard isOpen, let converted = convert(buffer) else { return }
        sink(converted)
    }

    func close() {
        lock.lock()
        isOpen = false
        lock.unlock()
    }

    /// Resamples / reformats with AVAudioConverter, keeping its state across buffers.
    private func convert(_ buffer: AVAudioPCMBuffer) -> AVAudioPCMBuffer? {
        if buffer.format == targetFormat { return buffer }
        if converter == nil || converter?.inputFormat != buffer.format {
            converter = AVAudioConverter(from: buffer.format, to: targetFormat)
        }
        guard let converter else { return nil }
        let ratio = targetFormat.sampleRate / buffer.format.sampleRate
        let capacity = AVAudioFrameCount(Double(buffer.frameLength) * ratio + 32)
        guard let output = AVAudioPCMBuffer(pcmFormat: targetFormat, frameCapacity: capacity) else { return nil }
        var consumed = false
        var error: NSError?
        converter.convert(to: output, error: &error) { _, status in
            if consumed {
                status.pointee = .noDataNow
                return nil
            }
            consumed = true
            status.pointee = .haveData
            return buffer
        }
        return error == nil && output.frameLength > 0 ? output : nil
    }
}

/// Apple's on-device recognizer (SpeechAnalyzer + SpeechTranscriber, macOS 26+).
@MainActor
public final class AppleSpeechToText: SpeechToText {
    public var onPartial: ((String) -> Void)?

    private let locale: Locale
    private var analyzerFormat: AVAudioFormat?
    private var analyzer: SpeechAnalyzer?
    private var input: AsyncStream<AnalyzerInput>.Continuation?
    private var feeder: AudioFeeder?
    private var analysisTask: Task<Void, Never>?
    private var resultsTask: Task<Void, Never>?
    private var finalText = ""
    private var volatileText = ""

    public init(locale: Locale = Locale(identifier: "en-US")) {
        self.locale = locale
    }

    private func makeTranscriber() -> SpeechTranscriber {
        // Progressive: words appear while you speak (for the overlay), then settle.
        SpeechTranscriber(locale: locale, preset: .progressiveTranscription)
    }

    public func prepare() async throws {
        let transcriber = makeTranscriber()
        // Installs the on-device model for this locale if macOS doesn't have it yet (a one-time download by macOS).
        if let request = try await AssetInventory.assetInstallationRequest(supporting: [transcriber]) {
            try await request.downloadAndInstall()
        }
        analyzerFormat = await SpeechAnalyzer.bestAvailableAudioFormat(compatibleWith: [transcriber])
    }

    public func start() throws -> AudioFeeder {
        guard let analyzerFormat else { throw SpeechError.notPrepared }
        finalText = ""
        volatileText = ""

        let transcriber = makeTranscriber()
        // Keep the model loaded between utterances, so pressing the key starts listening at once.
        let analyzer = SpeechAnalyzer(modules: [transcriber],
                                      options: .init(priority: .userInitiated, modelRetention: .processLifetime))
        let (stream, continuation) = AsyncStream<AnalyzerInput>.makeStream()
        self.analyzer = analyzer
        self.input = continuation

        resultsTask = Task { [weak self] in
            do {
                for try await result in transcriber.results {
                    let text = String(result.text.characters)
                    guard let self else { return }
                    if result.isFinal {
                        self.finalText += text
                        self.volatileText = ""
                    } else {
                        self.volatileText = text
                    }
                    self.onPartial?(self.transcript)
                }
            } catch {}
        }
        analysisTask = Task {
            try? await analyzer.start(inputSequence: stream)
        }

        let feeder = AudioFeeder(targetFormat: analyzerFormat, sink: Self.sink(continuation))
        self.feeder = feeder
        return feeder
    }

    /// Built outside the main actor on purpose: the microphone calls it on an audio thread, and a closure
    /// created inside a @MainActor method would inherit main-actor isolation and trap there.
    private nonisolated static func sink(_ continuation: AsyncStream<AnalyzerInput>.Continuation)
        -> @Sendable (AVAudioPCMBuffer) -> Void {
        { buffer in continuation.yield(AnalyzerInput(buffer: buffer)) }
    }

    public func finish() async -> String {
        feeder?.close()
        input?.finish()
        await analysisTask?.value
        try? await analyzer?.finalizeAndFinishThroughEndOfInput()
        await resultsTask?.value
        reset()
        return transcript.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    public func cancel() async {
        feeder?.close()
        input?.finish()
        await analyzer?.cancelAndFinishNow()
        resultsTask?.cancel()
        reset()
    }

    private var transcript: String { finalText + volatileText }

    private func reset() {
        analyzer = nil
        input = nil
        feeder = nil
        analysisTask = nil
        resultsTask = nil
    }
}

public enum SpeechError: Error, CustomStringConvertible {
    case notPrepared
    case microphone(String)

    public var description: String {
        switch self {
        case .notPrepared: "speech recognition is not ready yet"
        case .microphone(let message): "microphone: \(message)"
        }
    }
}

/// Live audio from the default input device.
@MainActor
public final class MicrophoneSource {
    private let engine = AVAudioEngine()

    public init() {}

    public func start(feeding feeder: AudioFeeder) throws {
        let input = engine.inputNode
        let format = input.outputFormat(forBus: 0)
        guard format.sampleRate > 0 else { throw SpeechError.microphone("no input device") }
        input.installTap(onBus: 0, bufferSize: 4096, format: format, block: Self.tap(feeding: feeder))
        engine.prepare()
        do {
            try engine.start()
        } catch {
            input.removeTap(onBus: 0)
            throw SpeechError.microphone(error.localizedDescription)
        }
    }

    /// The tap runs on an audio thread; see `AppleSpeechToText.sink` for why this is built outside the main actor.
    private nonisolated static func tap(feeding feeder: AudioFeeder) -> AVAudioNodeTapBlock {
        { buffer, _ in feeder.feed(buffer) }
    }

    public func stop() {
        engine.stop()
        engine.inputNode.removeTap(onBus: 0)
    }
}

/// An audio file pushed through the same feeder as the microphone (`--utterance`), as if spoken.
/// It's fed in real time, one chunk per chunk's duration, so the transcript on screen fills in at the
/// pace of the recording -- a scripted take then lines up with the voice laid over it afterwards.
public enum FileSource {
    public static func feed(_ url: URL, into feeder: AudioFeeder) async throws {
        let file = try AVAudioFile(forReading: url)
        let chunk: AVAudioFrameCount = 4096
        while file.framePosition < file.length {
            guard let buffer = AVAudioPCMBuffer(pcmFormat: file.processingFormat, frameCapacity: chunk) else { break }
            try file.read(into: buffer, frameCount: chunk)
            if buffer.frameLength == 0 { break }
            feeder.feed(buffer)
            try await Task.sleep(for: .seconds(Double(buffer.frameLength) / file.processingFormat.sampleRate))
        }
    }
}
