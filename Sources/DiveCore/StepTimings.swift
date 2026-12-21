import Foundation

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
