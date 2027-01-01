import Foundation

/// What Codex's app-server says about a thread while a transcript follows it.
public enum CodexTranscriptEvent {
    case item(id: String, type: String, completed: Bool), turn(completed: Bool)
    /// The app-server is gone, and with it all that ran.
    case ended
    /// A piece of the reply being written, or of the plan in it.
    case delta(item: String, text: String, plan: Bool = false)
    /// A command, edit or tool call as it starts and as it ends. The thread lists it only once
    /// it's over, so until then this is all there is of it.
    case activity([String: Any])
    /// What a running command printed since the last one.
    case output(item: String, text: String)
    /// The task list of the running turn, whole each time it changes.
    case plan([Todo])
    /// How full the model's context is, and what it holds.
    case usage(context: Int, window: Int?)

    /// A command goes on when its turn is over, also when it was stopped, until it ends by itself.
    public static func outlivesTurn(_ step: [String: Any]) -> Bool {
        step["type"] as? String == "commandExecution" && step["status"] as? String == "inProgress"
    }

    /// The task list of turn/plan/updated.
    public static func plan(_ steps: [[String: Any]]) -> Self {
        .plan(steps.compactMap { step in
            guard let text = step["step"] as? String, !text.isEmpty else { return nil }
            return Todo(text: text, status: step["status"] as? String == "inProgress" ? "in_progress" : step["status"] as? String ?? "pending")
        })
    }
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

/// One file of an edit Codex makes or asks to make.
public struct CodexFileChange: Hashable {
    /// "add", "delete" or "update".
    public let kind: String
    /// Where the file is afterwards, and where it was when it moves.
    public let path: String
    public let from: String?
    public let patch: String

    public init(_ change: [String: Any]) {
        let place = change["path"] as? String ?? "", raw = change["kind"] as? [String: Any] ?? [:]
        let to = raw["move_path"] as? String
        kind = raw["type"] as? String ?? "update"
        path = to ?? place
        from = to == nil ? nil : place
        // Windows line ends go: "\r\n" is one character to Swift, and no split at "\n" finds it.
        var lines = (change["diff"] as? String ?? "").replacingOccurrences(of: "\r+\n", with: "\n", options: .regularExpression).components(separatedBy: "\n")
        // Codex says below the diff where the file went.
        if to != nil, let note = lines.lastIndex(where: { $0.hasPrefix("Moved to: ") }) {
            lines.removeSubrange(note...)
            while lines.last == "" { lines.removeLast() }
        } else if lines.last == "" { lines.removeLast() }
        // A new or deleted file comes as it is, only a change as a diff.
        let mark = kind == "add" ? "+" : kind == "delete" ? "-" : ""
        patch = lines.map { mark + $0 }.joined(separator: "\n")
    }

    /// "Write a.md", "Move a.md to b.md". `place` is how a path reads.
    public func words(_ place: (String) -> String) -> String {
        if let from { return "Move \(place(from)) to \(place(path))" }
        return (["add": "Write ", "delete": "Delete "][kind] ?? "Edit ") + place(path)
    }

    /// The passages it takes out and puts in, with the lines around them.
    public var passages: (old: String, new: String) {
        // An accent that stands alone would be one character with the mark before it.
        let lines = patch.split(separator: "\n", omittingEmptySubsequences: false).map(\.unicodeScalars)
        func side(_ mark: Unicode.Scalar) -> String {
            lines.filter { $0.first == mark || $0.first == " " }.map { String($0.dropFirst()) }.joined(separator: "\n")
        }
        return (side("-"), side("+"))
    }

    /// Whether its lines read the same before and after it, as when only their ends change.
    public var looksTheSame: Bool {
        let shown = passages
        return !patch.isEmpty && shown.old == shown.new
    }

    /// Whether its words and its lines tell all of it. A change without any text to it doesn't.
    public var saysAll: Bool { kind == "delete" || patch.isEmpty && from != nil || !patch.isEmpty && !looksTheSame }
}

/// Some of a thread's items, oldest first, as the app-server returns them, and where the ones
/// before them are, if there are any.
public struct CodexPage {
    public var items: [[String: Any]]
    public var older: String?
    public init(items: [[String: Any]], older: String? = nil) { self.items = items; self.older = older }

    /// The same from whole turns, newest first. In one that is over only the turn has the times, and
    /// a message has a number for an ID: another than while it ran, and after going back another
    /// message's.
    public init(turns: [[String: Any]], older: String?) {
        self.older = older
        items = turns.reversed().flatMap { turn in
            let id = turn["id"] as? String ?? ""
            // What isn't over is there too, half. The events tell of it.
            var items = (turn["items"] as? [[String: Any]] ?? []).filter { !($0["startedAtMs"] is NSNumber) || $0["completedAtMs"] is NSNumber }
            var prompts = 0
            for index in items.indices {
                items[index]["turnId"] = id
                items[index]["rootTurnId"] = turn["rootTurnId"]
                if items[index]["type"] as? String == "userMessage" {
                    prompts += 1
                    items[index]["id"] = "\(id)/prompt-\(prompts)"
                } else if let number = items[index]["id"] as? String, number.hasPrefix("item-") {
                    items[index]["id"] = "\(id)/\(number)"
                }
            }
            for (index, time, key) in [(items.indices.first, "startedAt", "startedAtMs"), (items.indices.last, "completedAt", "completedAtMs")] {
                guard let index, let seconds = turn[time] as? Double, !(items[index][key] is NSNumber) else { continue }
                items[index][key] = seconds * 1000
            }
            return items
        }
    }

    /// With the steps an automatic reviewer refused, where they were in time: Codex lists only
    /// some of them, and none with the reason. Only the `newest` page has room after its last item.
    public func adding(refused steps: [[String: Any]], newest: Bool) -> CodexPage {
        func began(_ item: [String: Any]) -> Double { item["startedAtMs"] as? Double ?? .infinity }
        var page = self
        for step in steps {
            if let listed = page.items.firstIndex(where: { $0["id"] as? String == step["id"] as? String }) {
                page.items[listed]["refusal"] = step["refusal"]
            } else if let last = page.items.lastIndex(where: { began($0) <= began(step) }), newest || last < page.items.count - 1 {
                page.items.insert(step, at: last + 1)
            }
        }
        return page
    }
}

/// Where a transcript gets a Codex thread from: the app's connection to Codex's app-server.
@MainActor
public protocol CodexThreads: AnyObject {
    /// Events of the session's thread go to `handler`; nil stops them.
    func listen(_ tabID: UUID, _ handler: ((CodexTranscriptEvent) -> Void)?)
    /// The session's own app-server is up. Without it `transcriptPage` reads what the thread
    /// last saved, which nothing in omux adds to until the session starts.
    func isConnected(_ tabID: UUID) -> Bool
    /// The session's Codex runs on this Mac, so a path it names is a file here.
    func isLocal(_ tabID: UUID) -> Bool
    /// The thread's newest items, or the ones before a page's `older`.
    func transcriptPage(threadID: String, tabID: UUID, before older: String?) async throws -> CodexPage
}
