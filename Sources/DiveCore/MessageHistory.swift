import Foundation

/// The conversation sent to the model on every request.
///
/// It follows H Company's Holo conventions: system prompt, task, then for each step a `<observation>` user
/// message with the screenshot, the assistant's tool calls (without its reasoning), and one `tool` message per
/// call. Older screenshots become `[screenshot evicted]`, keeping their wrapper.
struct MessageHistory: Sendable {
    private(set) var messages: [Message] = []

    var isEmpty: Bool { messages.isEmpty }

    mutating func append(_ message: Message) {
        messages.append(message)
    }

    /// The messages in OpenAI chat format. `forLog` names each screenshot's file instead of including its data.
    func json(forLog: Bool) -> [[String: Any]] {
        messages.map { $0.json(forLog: forLog) }
    }

    /// Replaces old screenshots with a text placeholder, keeping the `<observation>` wrapper so the
    /// model still sees that a step happened there.
    ///
    /// Screenshots are dropped in batches, not one per step: once there are more than `limit`,
    /// only the newest is kept. Changing an earlier message breaks llama.cpp's prompt cache from about
    /// that point, so dropping in batches breaks the cache every 3rd step instead of every step.
    mutating func evictOldScreenshots(limit: Int) {
        let imageCount = messages.count { message in
            if case .observation(let observation) = message { return !observation.evicted }
            return false
        }
        if imageCount > limit { evictScreenshots(keeping: 1) }
    }

    /// Replaces all but the newest `keep` screenshots with a text placeholder (0 drops all, for a follow-up task).
    mutating func evictScreenshots(keeping keep: Int) {
        var seen = 0
        for index in messages.indices.reversed() {
            guard case .observation(var observation) = messages[index], !observation.evicted else { continue }
            seen += 1
            if seen > keep {
                observation.evicted = true
                observation.imageURL = ""
                if observation.listing != nil { observation.listing = "" }
                messages[index] = .observation(observation)
            }
        }
    }

    /// Placed at the end of every observation so the target sits immediately before the model's
    /// reasoning rather than behind ~2-3k tokens of screenshot and accessibility listing.
    static func taskReminder(task: String, updates: [String]) -> String {
        (["Task: \(task)"] + updates.map { "User update: \($0)" }).joined(separator: "\n")
    }

    // MARK: - Messages

    /// What the model sees at the start of a step: the screenshot, and text about it.
    struct Observation: Sendable {
        var imageURL: String
        var imageFileName: String
        var hints: [String] = []
        var listing: String?
        /// See `MessageHistory.taskReminder`.
        var taskReminder: String
        /// Set once the screenshot is dropped: only placeholders for it and the listing are sent from then on.
        var evicted = false

        func parts(forLog: Bool) -> [[String: Any]] {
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

        func json(forLog: Bool) -> [String: Any] {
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
}
