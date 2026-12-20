import Foundation

/// What Codex's app-server says about a thread while a transcript follows it.
public enum CodexTranscriptEvent {
    case item(id: String, type: String, completed: Bool), turn(completed: Bool), delta(item: String, text: String)
}

/// One child can be reported by both a collaboration tool and an activity item.
/// A completed tool call may have just started a child that is still running.
public struct CodexAgentActivity {
    public let id: String
    public let name: String?
    public let state: String?

    public static func events(in item: [String: Any]) -> [Self] {
        switch item["type"] as? String {
        case "subAgentActivity":
            guard let id = item["agentThreadId"] as? String, !id.isEmpty else { return [] }
            let state: String?
            switch item["kind"] as? String {
            case "started": state = "running"
            case "completed": state = "completed"
            case "interrupted": state = "interrupted"
            default: state = nil
            }
            let name = (item["agentPath"] as? String)?.split(separator: "/").last.map(String.init)
            return [Self(id: id, name: name, state: state)]
        case "collabAgentToolCall":
            let states = item["agentsStates"] as? [String: [String: Any]] ?? [:]
            let targets = item["receiverThreadIds"] as? [String] ?? []
            var seen = Set<String>()
            return (targets + states.keys.sorted()).compactMap { id in
                guard !id.isEmpty, seen.insert(id).inserted else { return nil }
                return Self(id: id, name: item["prompt"] as? String, state: states[id]?["status"] as? String)
            }
        default: return []
        }
    }
}

/// Where a transcript gets a Codex thread from: the app's connection to Codex's app-server.
@MainActor
public protocol CodexThreads: AnyObject {
    /// Events of the session's thread go to `handler`; nil stops them.
    func listen(_ tabID: UUID, _ handler: ((CodexTranscriptEvent) -> Void)?)
    /// The session's own app-server is up. Without it `transcriptItems` reads what the thread
    /// last saved, which nothing in omux adds to until the session starts.
    func isConnected(_ tabID: UUID) -> Bool
    /// The thread's items, oldest first, as the app-server returns them.
    func transcriptItems(threadID: String, tabID: UUID) async throws -> [[String: Any]]
}
