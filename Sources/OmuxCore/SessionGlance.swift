import Foundation

/// A session at one look, for Home: what was asked of it last, what its agent said or is at, and
/// what that changed. Small enough to keep for every session, however long its conversation is.
public struct SessionGlance: Codable, Equatable, Sendable {
    /// The last message to the agent, and when it was sent.
    public var asked: String?
    public var askedAt: Date?
    /// The gist of what it said last since then.
    public var said: String?
    /// What it is doing: its last step without a result.
    public var doing: String?
    /// Where it stands in its own list of steps.
    public var step: Int?
    public var steps: Int?
    /// Lines its edits since that message put in and took out, and in how many files.
    public var added = 0
    public var removed = 0
    public var files = 0
    /// When the last of all this was written.
    public var at: Date?

    public init() {}

    /// "Editing index.ts, step 2 of 5".
    public var progress: String? {
        let place = step.flatMap { step in steps.map { "step \(step) of \($0)" } }
        guard let doing else { return place.map { $0.prefix(1).uppercased() + $0.dropFirst() } }
        return place.map { doing + ", " + $0 } ?? doing
    }
}

// MARK: - From a conversation

extension SessionGlance {
    /// Goes through a conversation in its order and keeps the latest turn.
    public struct Builder {
        public private(set) var glance = SessionGlance()
        /// Steps that have begun, in their order.
        private var open: [(id: String, words: String?, edit: Edit?)] = []
        private var paths: Set<String> = []
        /// A command of the user's own that may start a turn, as a skill does.
        private var command: String?
        /// Codex's turn, which can take in more messages while it runs.
        private var turn: String?

        struct Edit { let path: String; let added: Int; let removed: Int }

        /// Goes on from what was known.
        public init(_ glance: SessionGlance = .init()) { self.glance = glance }

        public mutating func asked(_ text: String, at time: Date?) {
            glance = SessionGlance()
            glance.asked = SessionGlance.line(text)
            glance.askedAt = time
            glance.at = time
            open = []; paths = []; command = nil
        }

        /// A message the agent took in the middle of its work: the turn goes on.
        mutating func added(_ text: String, at time: Date?) {
            glance.asked = SessionGlance.line(text)
            glance.askedAt = time
            wrote(at: time)
        }

        mutating func said(_ text: String, at time: Date?) {
            begin(at: time)
            if let gist = SessionGlance.gist(text) { glance.said = gist }
            wrote(at: time)
        }

        mutating func began(_ row: ToolRow, at time: Date?) {
            begin(at: time)
            open.removeAll { $0.id == row.id }
            open.append((row.id, SessionGlance.words(for: row), SessionGlance.edit(row).map { Edit(path: $0.path, added: $0.added, removed: $0.removed) }))
            glance.doing = open.last?.words
            wrote(at: time)
        }

        /// A file written anew counts as what changed in it.
        mutating func rewrote(_ id: String, _ patch: String) {
            guard let index = open.firstIndex(where: { $0.id == id }), let edit = open[index].edit else { return }
            let lines = SessionGlance.lines(in: patch)
            open[index].edit = Edit(path: edit.path, added: lines.added, removed: lines.removed)
        }

        mutating func ended(_ id: String, failed: Bool, at time: Date?) {
            guard let index = open.firstIndex(where: { $0.id == id }) else { return }
            let step = open.remove(at: index)
            if !failed, let edit = step.edit {
                glance.added += edit.added
                glance.removed += edit.removed
                paths.insert(edit.path)
                glance.files = paths.count
            }
            glance.doing = open.last?.words
            wrote(at: time)
        }

        mutating func planned(_ todos: [Todo], at time: Date?) {
            begin(at: time)
            let done = todos.count { $0.status == "completed" }
            // A list that is done says nothing about where it stands.
            let going = !todos.isEmpty && done < todos.count
            glance.steps = going ? todos.count : nil
            glance.step = going ? done + 1 : nil
            wrote(at: time)
        }

        private mutating func begin(at time: Date?) {
            guard let command else { return }
            asked(command, at: time)
        }

        private mutating func wrote(at time: Date?) {
            if let time { glance.at = max(time, glance.at ?? time) }
        }

        /// A record of Claude Code's file.
        public mutating func take(_ record: [String: Any]) {
            // A subagent's own work in between.
            guard record["isSidechain"] as? Bool != true else { return }
            for event in TranscriptParser.events(of: record) {
                switch event {
                case .user(let text, let images, let time):
                    asked(text.isEmpty && !images.isEmpty ? "Image" : text, at: time)
                case .absorbed(let text, let time): added(text, at: time)
                case .command(let name, let args): command = "/" + name + (args.isEmpty ? "" : " " + args)
                // It answered by itself, without a turn.
                case .commandOutput: command = nil
                case .assistant(let text, let time, _): said(text, at: time)
                case .tool(let row, let time): began(row, at: time)
                case .rewrote(let id, let patch): rewrote(id, patch)
                case .result(let id, _, let failed, _, let time): ended(id, failed: failed, at: time)
                case .todos(let todos, let time): planned(todos, at: time)
                default: break
                }
            }
        }

        /// One of the events of Codex's app-server. False for one that says nothing about the turn.
        public mutating func take(codex method: String, _ params: [String: Any], at time: Date) -> Bool {
            switch method {
            case "turn/plan/updated":
                guard case let .plan(todos) = CodexTranscriptEvent.plan(params["plan"] as? [[String: Any]] ?? []) else { return false }
                planned(todos, at: time)
            case "item/started", "item/completed":
                guard var item = params["item"] as? [String: Any], let id = item["id"] as? String else { return false }
                let over = method == "item/completed"
                switch item["type"] as? String {
                case "userMessage":
                    guard !over else { return false }
                    let text = (item["content"] as? [[String: Any]] ?? []).compactMap { $0["text"] as? String }.joined(separator: "\n")
                    let now = params["turnId"] as? String
                    if let turn, turn == now { added(text, at: time) } else { asked(text.isEmpty ? "Image" : text, at: time) }
                    turn = now
                case "agentMessage":
                    guard over, let text = item["text"] as? String else { return false }
                    said(text, at: time)
                default:
                    if !over { item["status"] = "inProgress" }
                    let rows = SessionTranscript.codexRows(item, id: id, output: nil)
                    guard !rows.isEmpty else { return false }
                    for row in rows {
                        began(row, at: time)
                        if over { ended(row.id, failed: row.isError, at: time) }
                    }
                }
            default: return false
            }
            return true
        }
    }

    /// The latest turn of a conversation that is in memory, whichever agent's it is.
    public init(blocks: [ChatBlock]) {
        // One that waits in the agent's queue hasn't begun a turn.
        let start = blocks.lastIndex { $0.kind == .user && !$0.inQueue && $0.pending != .removed }
        var builder = Builder()
        for block in blocks[(start ?? blocks.startIndex)...] where !block.inQueue && block.pending != .removed {
            switch block.kind {
            case .user: builder.asked(block.text.isEmpty && !block.images.isEmpty ? "Image" : block.text, at: block.time)
            case .assistant: builder.said(block.text, at: block.time)
            case .todos: builder.planned(block.todos, at: block.time)
            case .tools:
                for row in block.tools {
                    builder.began(row, at: block.time)
                    if !row.running { builder.ended(row.id, failed: row.isError, at: block.time) }
                }
            default: break
            }
        }
        self = builder.glance
    }
}

// MARK: - Following a file

/// Reads the end of one Claude Code conversation, back to its last message, and from then on only
/// what is written behind that. Used from one place at a time, off the main thread.
public final class GlanceReader {
    public let url: URL
    private var builder = SessionGlance.Builder()
    private var offset: UInt64 = 0
    private var remainder = Data()
    private var begun = false
    /// How far back it looks for the last message. A single step can be longer than the first of these.
    private let reach: [UInt64]

    public init(_ url: URL, reach: [UInt64] = [256 << 10, 1 << 20, 4 << 20]) {
        self.url = url
        self.reach = reach
    }

    public func read() -> SessionGlance? {
        guard let size = (try? FileManager.default.attributesOfItem(atPath: url.path))?[.size] as? UInt64, size > 0 else { return nil }
        // Written anew: what was read is of a file that is gone.
        if begun, size < offset { begun = false }
        if begun {
            for record in Transcript.newObjects(url, offset: &offset, remainder: &remainder) { builder.take(record) }
        } else {
            for reach in reach {
                builder = .init()
                offset = size > reach ? size - reach : 0
                remainder = Data()
                let cut = offset > 0
                var records = Transcript.newObjects(url, offset: &offset, remainder: &remainder)
                if records.isEmpty, cut { continue }
                // Its first line begins somewhere in the middle, and isn't a record then.
                if cut { records = records.filter { $0["type"] != nil } }
                for record in records { builder.take(record) }
                if builder.glance.asked != nil || !cut { break }
            }
            begun = true
        }
        return builder.glance
    }
}

// MARK: - Words

extension SessionGlance {
    private static let most = 280

    /// A message as one line.
    static func line(_ text: String) -> String? {
        let words = text.split(whereSeparator: \.isWhitespace).joined(separator: " ")
        return words.isEmpty ? nil : cut(words, most)
    }

    private static func cut(_ text: String, _ most: Int) -> String {
        guard text.count > most else { return text }
        let start = text.prefix(most)
        return start[..<(start.lastIndex(of: " ") ?? start.endIndex)].trimmingCharacters(in: CharacterSet(charactersIn: " ,.;:")) + "…"
    }

    /// What an answer comes down to: how it begins or, when it ends with a question, that one.
    public static func gist(_ text: String) -> String? {
        var parts: [String] = [], fenced = false, open = false
        for line in text.split(omittingEmptySubsequences: false, whereSeparator: \.isNewline) {
            let line = line.trimmingCharacters(in: .whitespaces)
            if line.hasPrefix("```") || line.hasPrefix("~~~") { fenced.toggle(); open = false; continue }
            // Code, tables, rules and headings aren't what it says.
            if fenced || line.isEmpty || line.hasPrefix("|") || line.hasPrefix("#") || line.wholeMatch(of: #/[-*_=\s]{3,}/#) != nil { open = false; continue }
            let item = line.prefixMatch(of: #/(?:[-*+•]|\d{1,2}[.)])\s+/#)
            let words = plain(item.map { String(line[$0.range.upperBound...]) } ?? line)
            guard !words.isEmpty else { continue }
            if open, item == nil { parts[parts.count - 1] += " " + words } else { parts.append(words) }
            open = true
        }
        guard var gist = parts.first else { return nil }
        if parts.count > 1, let last = parts.last, last.hasSuffix("?") { return cut(last, most) }
        // "Here is what changed:" and then the changes.
        if gist.hasSuffix(":") || gist.count < 24 {
            for part in parts.dropFirst().prefix(3) where gist.count < 160 {
                gist += gist.hasSuffix(":") || gist.last.map { ".!?".contains($0) } == true ? " " + part : ", " + part
            }
        }
        return cut(gist, most)
    }

    /// Text without Markdown's marks.
    static func plain(_ text: String) -> String {
        var text = text
        while text.hasPrefix(">") { text = text.dropFirst().trimmingCharacters(in: .whitespaces) }
        text = text.replacing(#/!?\[([^\]]*)\]\([^)\s]*(?:\s+"[^"]*")?\)/#) { String($0.1) }
        text = text.replacing(#/\*\*(.+?)\*\*/#) { String($0.1) }.replacing(#/__(.+?)__/#) { String($0.1) }
        text = text.replacing(#/(^|[^\w*])\*([^*\s](?:[^*]*[^*\s])?)\*(?![\w*])/#) { $0.1 + $0.2 }
        text = text.replacing(#/`+([^`]+)`+/#) { String($0.1) }
        return String(text.unicodeScalars.filter { $0.properties.generalCategory != .control && $0.properties.generalCategory != .format || $0 == "\u{200d}" })
            .trimmingCharacters(in: .whitespaces)
    }

    /// What a step is, while it runs: "Editing index.ts", "Run the tests".
    static func words(for row: ToolRow) -> String? {
        let about = cut(plain(row.title ?? row.detail), 90)
        func with(_ verb: String, _ otherwise: String) -> String { about.isEmpty ? otherwise : verb + " " + about }
        switch row.name {
        case "Edit", "Write", "MultiEdit", "NotebookEdit", "edit":
            // Gemini puts the change itself in the name of the step.
            if let title = row.title { return cut(plain(title), 90) }
            return row.path.map { "Editing " + ($0 as NSString).lastPathComponent } ?? with("Editing", "Editing a file")
        case "Read", "read": return with("Reading", "Reading a file")
        case "Bash", "execute": return row.title.map { cut(plain($0), 90) } ?? with("Running", "Running a command")
        case "Grep", "Glob", "Search", "search": return with("Searching", "Searching")
        case "WebSearch": return with("Searching the web for", "Searching the web")
        case "WebFetch", "fetch": return with("Reading", "Reading a page")
        case "Agent", "Task": return with("Agent:", "An agent is at work")
        // Asking has its card, and a plan too.
        case "AskUserQuestion", "ExitPlanMode": return nil
        default:
            if let tool = row.name.wholeMatch(of: #/mcp__(.+?)__(.+)/#) {
                return "Using \(tool.2.replacing("_", with: " ")) from \(tool.1.replacing("_", with: " "))"
            }
            return about.isEmpty ? row.name : row.name + ": " + about
        }
    }

    /// How many lines a diff puts in and takes out.
    static func lines(in diff: String) -> (added: Int, removed: Int) {
        var added = 0, removed = 0
        for line in diff.split(whereSeparator: \.isNewline) {
            if line.hasPrefix("+"), !line.hasPrefix("+++ ") { added += 1 }
            if line.hasPrefix("-"), !line.hasPrefix("--- ") { removed += 1 }
        }
        return (added, removed)
    }

    /// The file a step edits, and how many lines that puts in and takes out.
    static func edit(_ row: ToolRow) -> (path: String, added: Int, removed: Int)? {
        guard ["Edit", "Write", "MultiEdit", "NotebookEdit", "edit"].contains(row.name), let path = row.path, !path.isEmpty else { return nil }
        if let diff = row.unified {
            let counted = Self.lines(in: diff)
            return (path, counted.added, counted.removed)
        }
        guard row.old != nil || row.new != nil else { return nil }
        func lines(_ text: String?) -> [Substring] {
            guard let text, !text.isEmpty else { return [] }
            let lines = text.split(omittingEmptySubsequences: false, whereSeparator: \.isNewline)
            return lines.last?.isEmpty == true ? lines.dropLast() : lines
        }
        let before = lines(row.old), after = lines(row.new)
        let head = zip(before, after).prefix { $0 == $1 }.count
        let tail = zip(before.dropFirst(head).reversed(), after.dropFirst(head).reversed()).prefix { $0 == $1 }.count
        let out = before[head..<(before.count - tail)], put = after[head..<(after.count - tail)]
        // Two long passages with little in common take too long to compare line by line.
        guard out.count * put.count <= 160_000 else { return (path, put.count, out.count) }
        let change = Array(put).difference(from: Array(out))
        return (path, change.insertions.count, change.removals.count)
    }
}
