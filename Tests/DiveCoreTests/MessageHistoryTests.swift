import Testing
@testable import DiveCore

@MainActor
struct MessageHistoryTests {
    @Test func taskReminderIncludesMidRunUpdates() {
        #expect(
            MessageHistory.taskReminder(task: "Click Open for Invoice 45.", updates: [])
                == "Task: Click Open for Invoice 45."
        )
        #expect(
            MessageHistory.taskReminder(task: "Click Open for Invoice 45.", updates: ["Actually Invoice 52."])
                == "Task: Click Open for Invoice 45.\nUser update: Actually Invoice 52."
        )
    }

    private func observation(step: Int, task: String) -> MessageHistory.Message {
        .observation(MessageHistory.Observation(
            imageURL: "data:image/png;base64,step\(step)",
            imageFileName: RunLog.screenshotFileName(step: step),
            listing: "window \"Test\"",
            taskReminder: MessageHistory.taskReminder(task: task, updates: [])
        ))
    }

    private func texts(in message: MessageHistory.Message, forLog: Bool = false) -> [String] {
        (message.json(forLog: forLog)["content"] as? [[String: Any]] ?? []).compactMap { $0["text"] as? String }
    }

    @Test func evictionDropsOldRemindersAndKeepsCurrentOne() {
        var history = MessageHistory()
        for message: MessageHistory.Message in [
            .user("Open Invoice 45."),
            observation(step: 1, task: "Open Invoice 45."),
            observation(step: 2, task: "Open Invoice 45."),
            observation(step: 3, task: "Open Invoice 45."),
            observation(step: 4, task: "Open Invoice 45."),
        ] { history.append(message) }
        history.evictOldScreenshots(limit: 3)

        // Steps 1-3 are evicted (screenshot, listing, and duplicate reminder dropped); step 4 stays intact.
        for idx in 1...3 {
            let parts = texts(in: history.messages[idx])
            #expect(parts.contains("[screenshot evicted]"))
            #expect(parts.contains("\n[accessibility listing evicted]"))
            #expect(!parts.contains { $0.hasPrefix("\nTask: ") })
        }
        #expect(texts(in: history.messages[4]).contains("\nTask: Open Invoice 45."))
        let logParts = history.messages[4].json(forLog: true)["content"] as? [[String: Any]] ?? []
        let loggedURL = logParts.compactMap { ($0["image_url"] as? [String: Any])?["url"] as? String }.first
        #expect(loggedURL == "step-04.png")
    }

    @Test func followUpEvictionDropsPriorTaskReminders() {
        var history = MessageHistory()
        for message: MessageHistory.Message in [
            .user("Open Invoice 45."),
            observation(step: 1, task: "Open Invoice 45."),
        ] { history.append(message) }
        history.evictScreenshots(keeping: 0)
        let parts = texts(in: history.messages[1])
        #expect(parts.contains("[screenshot evicted]"))
        #expect(!parts.contains { $0.hasPrefix("\nTask: ") })
    }
}
