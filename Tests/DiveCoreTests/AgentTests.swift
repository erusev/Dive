import Testing
@testable import DiveCore

@MainActor
struct AgentTests {
    @Test func taskReminderIncludesMidRunUpdates() {
        #expect(
            Agent.taskReminder(task: "Click Open for Invoice 45.", updates: [])
                == "Task: Click Open for Invoice 45."
        )
        #expect(
            Agent.taskReminder(task: "Click Open for Invoice 45.", updates: ["Actually Invoice 52."])
                == "Task: Click Open for Invoice 45.\nUser update: Actually Invoice 52."
        )
    }

    private func observation(image: String, task: String) -> [String: Any] {
        ["role": "user", "content": [
            ["type": "text", "text": "<observation>\n"],
            ["type": "image_url", "image_url": ["url": image]],
            ["type": "text", "text": "\n</observation>"],
            ["type": "text", "text": "\n" + Agent.listingTag + "window \"Test\""],
            ["type": "text", "text": "\n" + Agent.taskReminder(task: task, updates: [])],
        ] as [[String: Any]]]
    }

    private func texts(in message: [String: Any]) -> [String] {
        (message["content"] as? [[String: Any]] ?? []).compactMap { $0["text"] as? String }
    }

    @Test func evictionDropsOldRemindersAndKeepsCurrentOne() {
        var messages: [[String: Any]] = [
            ["role": "user", "content": "Open Invoice 45."],
            observation(image: "step1", task: "Open Invoice 45."),
            observation(image: "step2", task: "Open Invoice 45."),
            observation(image: "step3", task: "Open Invoice 45."),
            observation(image: "step4", task: "Open Invoice 45."),
        ]
        Agent.evictOldScreenshots(in: &messages, maxImages: 3)

        // Steps 1-3 are evicted (screenshot, listing, and duplicate reminder dropped); step 4 stays intact.
        for idx in 1...3 {
            let parts = texts(in: messages[idx])
            #expect(parts.contains("[screenshot evicted]"))
            #expect(parts.contains("\n[accessibility listing evicted]"))
            #expect(!parts.contains { $0.hasPrefix("\n" + Agent.taskTag) })
        }
        #expect(texts(in: messages[4]).contains("\nTask: Open Invoice 45."))
    }

    @Test func followUpEvictionDropsPriorTaskReminders() {
        var messages: [[String: Any]] = [
            ["role": "user", "content": "Open Invoice 45."],
            observation(image: "step1", task: "Open Invoice 45."),
        ]
        Agent.evictOldScreenshots(in: &messages, maxImages: 3, keeping: 0)
        let parts = texts(in: messages[1])
        #expect(parts.contains("[screenshot evicted]"))
        #expect(!parts.contains { $0.hasPrefix("\n" + Agent.taskTag) })
    }
}
