import AppKit
import DiveCore

/// Running Dive from a script, with flags. Launch it through `open` (as `scripts/run_task.sh` does), so macOS
/// checks Dive's own permissions, not the terminal's.
@MainActor
enum CommandLineMode {
    /// Handles `--status` and `--ax-listing`, which print something and quit without starting the rest of the app.
    /// Returns false when neither was given.
    static func runInspection(model: AppModel) -> Bool {
        // `--status`: print permission and server status, then quit. Run it through `open` so macOS
        // checks Dive's own permissions, not the terminal's:
        //   open -W -n --stdout status.txt Dive.app --args --status   (--stdout needs a file path)
        if CommandLine.arguments.contains("--status") {
            model.permissions.refresh()
            Task {
                await model.server.refresh()
                printStatus(of: model)
                exit(model.permissions.allGranted && model.server.isReady ? 0 : 1)
            }
            return true
        }

        // `--ax-listing [bundle id | pid]`: print the accessibility listing the model gets for an app
        // (default: the frontmost one). Prints in-process timing and counts to stderr.
        if CommandLine.arguments.contains("--ax-listing") {
            let target = argument(after: "--ax-listing")
            let app: NSRunningApplication?
            if let target {
                app = pid_t(target).flatMap { NSRunningApplication(processIdentifier: $0) }
                    ?? NSRunningApplication.runningApplications(withBundleIdentifier: target).first
                if app == nil {
                    fputs("no running app matching \(target)\n", stderr)
                    exit(1)
                }
            } else {
                app = nil
            }
            Task {
                func ms(_ duration: Duration) -> Double {
                    Double(duration.components.seconds) * 1000 + Double(duration.components.attoseconds) / 1e15
                }
                let enableStart = ContinuousClock.now
                await WebContent.enable(in: app)
                let enableMs = ms(enableStart.duration(to: .now))
                let listStart = ContinuousClock.now
                let listing = AXListing.capture(of: app)
                let listMs = ms(listStart.duration(to: .now))
                print(listing?.text ?? "(nothing to list)")
                fflush(stdout)
                fputs(String(format: "ax-listing: %d lines, %d refs, cut=%@, enable=%.1fms, list=%.1fms\n",
                             listing?.lines.count ?? 0, listing?.refCount ?? 0,
                             listing?.isCut == true ? "true" : "false", enableMs, listMs), stderr)
                fflush(stderr)
                exit(0)
            }
            return true
        }

        return false
    }

    /// Handles `--utterance` and `--task`, which run one task in the started app.
    /// Returns false when neither was given.
    static func runTask(model: AppModel) -> Bool {
        // `--utterance file.wav`: speak a recorded instruction through the real recognizer, then run it.
        if let path = argument(after: "--utterance") {
            quitOtherInstances()
            Task {
                await model.waitForSpeech()
                finish(await model.speak(file: URL(fileURLWithPath: path)))
            }
            return true
        }

        // `--task "text"`: run a task without speaking. With `--exit-on-done`, quit when it ends:
        // exit code 0 when the model answered, 1 otherwise (step limit, abort, error).
        // `--exit-code-file <path>` also writes the code there, for scripts that launch us through `open`.
        if let text = argument(after: "--task") {
            quitOtherInstances()
            Task { finish(await model.run(task: text)) }
            return true
        }

        return false
    }

    /// End of a scripted run: report the result, and quit with `--exit-on-done`
    /// (exit code 0 when the model answered, 1 otherwise; also written to `--exit-code-file`).
    private static func finish(_ outcome: AgentOutcome?) {
        let code: Int32 = outcome?.succeeded == true ? 0 : 1
        if let path = argument(after: "--exit-code-file") {
            try? "\(code)\n".write(toFile: path, atomically: true, encoding: .utf8)
        }
        fflush(stdout)
        if CommandLine.arguments.contains("--exit-on-done") {
            // Leave the outcome on screen for a moment, so a recorded take ends on it.
            Task {
                try? await Task.sleep(for: .seconds(3))
                exit(code)
            }
        }
    }

    /// The value after `flag` on the command line, if any.
    private static func argument(after flag: String) -> String? {
        let arguments = CommandLine.arguments
        guard let index = arguments.firstIndex(of: flag), index + 1 < arguments.count else { return nil }
        return arguments[index + 1]
    }

    /// A take started from a script should be the only Dive on screen (one menu-bar icon, one overlay).
    private static func quitOtherInstances() {
        let me = ProcessInfo.processInfo.processIdentifier
        for app in NSRunningApplication.runningApplications(withBundleIdentifier: Bundle.main.bundleIdentifier ?? "")
        where app.processIdentifier != me {
            app.terminate()
        }
    }

    private static func printStatus(of model: AppModel) {
        for kind in Permissions.Kind.allCases {
            print("\(kind.title): \(model.permissions.isGranted(kind) ? "granted" : "not granted")")
        }
        print("Server: \(model.server.state.statusLine)")
        fflush(stdout)
    }
}
