import Foundation

/// What an agent did from one of the user's messages on: what going back to before it undoes, and
/// what it can't.
public struct SinceMessage: Sendable {
    /// The changes the agent and its subagents made to files, oldest first.
    public var edits: [FileEdit] = []
    /// The commands it ran, oldest first, but the ones that only look, build or test: what a command
    /// did isn't on record.
    public var commands: [String] = []
    /// Where the conversation goes on from: the record or turn before the message. Nil for its first.
    public var before: String?
    /// When the message was sent, as the record has it.
    public var time = ""

    public init() {}

    /// Whether a command leaves the project's files alone, as far as its words tell.
    public static func onlyLooks(_ command: String) -> Bool {
        // What goes into a file is a change, wherever it comes from.
        var text = command
        for harmless in ["2>&1", ">&2", "2>/dev/null", ">/dev/null", "> /dev/null", "&>/dev/null"] { text = text.replacingOccurrences(of: harmless, with: " ") }
        guard !text.contains(">") else { return false }
        for step in text.components(separatedBy: CharacterSet(charactersIn: "|&;\n")) {
            let words = step.split(whereSeparator: { $0 == " " || $0 == "\t" || $0 == "(" || $0 == ")" }).map(String.init).drop { $0.contains("=") && !$0.hasPrefix("-") }
            guard let first = words.first.map({ ($0 as NSString).lastPathComponent }) else { continue }
            let rest = Array(words.dropFirst()), next = rest.first { !$0.hasPrefix("-") } ?? ""
            switch first {
            case "find": if rest.contains(where: { ["-delete", "-exec", "-execdir", "-ok"].contains($0) }) { return false }
            case "sed", "perl": if rest.contains(where: { $0.hasPrefix("-") && !$0.hasPrefix("--") && $0.contains("i") || $0.hasPrefix("--in-place") }) { return false }
            case "git": if !["status", "diff", "log", "show", "blame", "grep", "ls-files", "rev-parse", "remote", "describe", "shortlog", "cat-file"].contains(next) { return false }
            case "npm", "pnpm", "yarn", "bun", "npx", "bunx", "cargo", "go", "swift", "deno", "dotnet", "gradle", "mvn", "uv", "poetry":
                let name = next == "run" || next == "exec" ? rest.drop { $0 != next }.dropFirst().first { !$0.hasPrefix("-") } ?? "" : next
                if !["test", "build", "lint", "check", "clippy", "vet", "typecheck", "tsc", "vitest", "jest", "eslint", "pytest", "ls", "list", "version"].contains(where: name.hasPrefix) { return false }
            default: if !looks.contains(first) { return false }
            }
        }
        return true
    }

    private static let looks: Set<String> = [
        "ls", "cat", "head", "tail", "grep", "egrep", "rg", "ag", "wc", "pwd", "cd", "echo", "printf", "which", "type", "file", "stat", "du", "df", "tree", "diff", "cmp", "sort", "uniq",
        "cut", "tr", "jq", "awk", "ps", "pgrep", "lsof", "env", "date", "true", "false", "test", "[", "sleep", "whoami", "uname", "less", "more", "nl", "basename", "dirname", "realpath", "xargs",
        "make", "tsc", "pytest", "jest", "vitest", "eslint", "xcodebuild", "node", "time", "timeout", "wait", "then", "fi", "if", "else", "for", "do", "done", "while",
    ]
}

/// Claude Code's side of going back. In a terminal it has no way to go on from the middle of a
/// conversation, so the session goes on in a copy that ends before the message. The conversation
/// itself is only read.
public enum ClaudeGoBack {
    public enum Failure: LocalizedError {
        case gone
        public var errorDescription: String? { "This message isn’t in Claude Code’s record any more." }
    }

    /// What happened from the message with the record `record` on. Nil when the file doesn't have it.
    public static func since(_ record: String, in file: URL) throws -> SinceMessage? {
        let own = Array("\"uuid\":\"\(record)\"".utf8)
        var since: SinceMessage?, found = Found()
        guard let last = try lineStart(of: own, in: file) else { return nil }
        // Another record that quotes it can stand below it: then from the top.
        for start in [last, 0] where since == nil {
            try eachLine(of: file, from: start) { line in
                if since != nil { found.take(line) } else if contains(line, own), let message = object(line), message["uuid"] as? String == record {
                    since = SinceMessage()
                    since?.before = message["parentUuid"] as? String
                    since?.time = message["timestamp"] as? String ?? ""
                }
                return true
            }
        }
        guard var since else { return nil }
        for agent in agents(of: file) {
            try? eachLine(of: agent) { line in found.take(line, since: since.time); return true }
        }
        // In the order it happened, the agent's own and its subagents'.
        since.edits = found.edits.enumerated().sorted { ($0.element.time, $0.offset) < ($1.element.time, $1.offset) }.map(\.element.edit)
        since.commands = found.commands.enumerated().sorted { ($0.element.time, $0.offset) < ($1.element.time, $1.offset) }
            .filter { !found.refused.contains($0.element.id) && !SinceMessage.onlyLooks($0.element.text) }.map(\.element.text)
        return since
    }

    private struct Found {
        var edits: [(time: String, edit: FileEdit)] = []
        var commands: [(time: String, id: String, text: String)] = []
        var refused: Set<String> = []

        mutating func take(_ line: UnsafeRawBufferPointer, since: String = "") {
            let edited = contains(line, Self.result) && (contains(line, Self.patch) || contains(line, Self.notebook))
            let ran = !edited && contains(line, Self.shell), refusal = !edited && !ran && contains(line, Self.failed)
            guard edited || ran || refusal, let record = object(line) else { return }
            let time = record["timestamp"] as? String ?? ""
            guard time >= since else { return }
            if edited {
                if let edit = FileEdit.claude(record) { edits.append((time, edit)) }
                return
            }
            for part in (record["message"] as? [String: Any])?["content"] as? [[String: Any]] ?? [] {
                if part["type"] as? String == "tool_use", part["name"] as? String == "Bash", let id = part["id"] as? String,
                   let command = (part["input"] as? [String: Any])?["command"] as? String {
                    commands.append((time, id, command))
                } else if part["is_error"] as? Bool == true, let id = part["tool_use_id"] as? String {
                    let text = part["content"] as? String ?? (part["content"] as? [[String: Any]])?.compactMap { $0["text"] as? String }.joined() ?? ""
                    // Turned down, so it never ran.
                    if text.hasPrefix("The user doesn't want") || text.hasPrefix("Permission ") || text.contains("was denied") { refused.insert(id) }
                }
            }
        }

        private static let result = Array("\"toolUseResult\"".utf8), patch = Array("\"structuredPatch\"".utf8), notebook = Array("\"notebook_path\"".utf8)
        private static let shell = Array("\"name\":\"Bash\"".utf8), failed = Array("\"is_error\":true".utf8)
    }

    /// The records of the session's subagents.
    private static func agents(of file: URL) -> [URL] {
        let folder = file.deletingPathExtension().appendingPathComponent("subagents")
        let all = FileManager.default.enumerator(at: folder, includingPropertiesForKeys: nil)?.compactMap { $0 as? URL } ?? []
        return all.filter { $0.pathExtension == "jsonl" }.sorted { $0.path < $1.path }
    }

    /// Copies the conversation in `file`, up to and with the record `last`, to one with the ID
    /// `session` beside it, and returns its file. Nil, and no copy, when nobody has said anything up
    /// to there: then a new conversation does. What came after `time` stays out of its folders too.
    public static func copy(_ file: URL, through last: String?, before time: String, as session: String) throws -> URL? {
        guard let last else { return nil }
        let folder = file.deletingLastPathComponent(), old = Array(file.deletingPathExtension().lastPathComponent.utf8), new = Array(session.utf8)
        let end = Array("\"uuid\":\"\(last)\"".utf8), files = FileManager.default
        let part = folder.appendingPathComponent(".\(session).part"), copy = folder.appendingPathComponent("\(session).jsonl")
        guard files.createFile(atPath: part.path, contents: nil, attributes: [.posixPermissions: 0o600]) else { throw CocoaError(.fileWriteUnknown) }
        var made = [part], isDone = false
        defer { if !isDone { for url in made { try? files.removeItem(at: url) } } }
        let out = try FileHandle(forWritingTo: part)
        var held = Data(), said = false, complete = false
        try eachLine(of: file) { line in
            // The ID is in most of the records, and in the paths of what they kept in the folder.
            var from = 0
            while let at = find(old, in: line, from: from) {
                held.append(contentsOf: line[from..<at]); held.append(contentsOf: new)
                from = at + old.count
            }
            held.append(contentsOf: line[from...]); held.append(10)
            if held.count > 1 << 20 { try out.write(contentsOf: held); held = Data() }
            if !said { said = speaks(line) }
            if contains(line, end), object(line)?["uuid"] as? String == last { complete = true }
            return !complete
        }
        try out.write(contentsOf: held)
        try out.close()
        guard complete else { throw Failure.gone }
        guard said else { return nil }
        // Its folder has the subagents' records and results that were too long for it; the other what
        // the files were, for Claude Code's own /rewind.
        let config = folder.deletingLastPathComponent().deletingLastPathComponent()
        let name = file.deletingPathExtension().lastPathComponent
        for (from, to) in [(folder.appendingPathComponent(name), folder.appendingPathComponent(session)),
                           (config.appendingPathComponent("file-history/\(name)"), config.appendingPathComponent("file-history/\(session)"))] where files.fileExists(atPath: from.path) {
            made.append(to)
            try files.copyItem(at: from, to: to)
        }
        for agent in agents(of: copy) {
            var started = ""
            try? eachLine(of: agent) { line in started = object(line)?["timestamp"] as? String ?? ""; return started.isEmpty }
            guard !started.isEmpty, started >= time else { continue }
            try? files.removeItem(at: agent)
            try? files.removeItem(at: agent.deletingPathExtension().appendingPathExtension("meta.json"))
        }
        try files.moveItem(at: part, to: copy)
        isDone = true
        return copy
    }

    /// Takes a copy away again, if nobody has said anything in it since it was `size` bytes long.
    public static func forget(_ copy: URL, size: UInt64) {
        let name = copy.deletingPathExtension().lastPathComponent, folder = copy.deletingLastPathComponent()
        guard UUID(uuidString: name) != nil, copy.pathExtension == "jsonl" else { return }
        var said = false
        try? eachLine(of: copy, from: size) { said = speaks($0); return !said }
        guard !said else { return }
        let config = folder.deletingLastPathComponent().deletingLastPathComponent()
        for url in [copy, folder.appendingPathComponent(name), config.appendingPathComponent("file-history/\(name)")] { try? FileManager.default.removeItem(at: url) }
    }

    /// Whether a record is a message, of the agent's or the user's own.
    private static func speaks(_ line: UnsafeRawBufferPointer) -> Bool {
        guard contains(line, assistant) || contains(line, user), let record = object(line), record["isMeta"] as? Bool != true else { return false }
        if record["type"] as? String == "assistant" { return true }
        guard record["type"] as? String == "user", let content = (record["message"] as? [String: Any])?["content"] else { return false }
        let text = content as? String ?? (content as? [[String: Any]])?.compactMap { $0["text"] as? String }.first ?? "picture"
        // "/model" and what it answered are the user's by their type too.
        return !text.hasPrefix("<command-") && !text.hasPrefix("<local-command-")
    }
    private static let assistant = Array("\"type\":\"assistant\"".utf8), user = Array("\"type\":\"user\"".utf8)

    // MARK: Reading

    private static func object(_ line: UnsafeRawBufferPointer) -> [String: Any]? {
        (try? JSONSerialization.jsonObject(with: Data(line))) as? [String: Any]
    }

    private static func contains(_ line: UnsafeRawBufferPointer, _ text: [UInt8]) -> Bool { find(text, in: line, from: 0) != nil }

    /// Many times as fast as `memmem` where pictures and long results are most of a line, and there
    /// on every Linux.
    static func find(_ text: [UInt8], in line: UnsafeRawBufferPointer, from: Int) -> Int? {
        guard let base = line.baseAddress, let first = text.first else { return nil }
        var at = from
        let last = line.count - text.count
        while at <= last, let hit = memchr(base + at, Int32(first), last - at + 1) {
            if memcmp(hit, text, text.count) == 0 { return UnsafeRawPointer(hit) - base }
            at = UnsafeRawPointer(hit) - base + 1
        }
        return nil
    }

    /// Where the last line with `text` begins, looked for from the end: what is gone back to is
    /// mostly near it. Nil when no line has it.
    static func lineStart(of text: [UInt8], in file: URL, piece: UInt64 = 4 << 20) throws -> UInt64? {
        let handle = try FileHandle(forReadingFrom: file)
        defer { try? handle.close() }
        var end = try handle.seekToEnd(), isFound = false
        while end > 0 {
            let start = end > piece ? end - piece : 0
            try handle.seek(toOffset: start)
            // It can lie across two pieces.
            guard let bytes = try handle.read(upToCount: Int(end - start) + (isFound ? 0 : text.count - 1)) else { return nil }
            let line: Int? = bytes.withUnsafeBytes { bytes in
                var limit = bytes.count
                if !isFound {
                    var at = 0, hit: Int?
                    while let next = find(text, in: bytes, from: at) { hit = next; at = next + 1 }
                    guard let hit else { return nil }
                    isFound = true
                    limit = hit
                }
                return bytes[..<limit].lastIndex(of: 10)
            }
            if let line { return start + UInt64(line) + 1 }
            end = start
        }
        return isFound ? 0 : nil
    }

    /// One line after the other for as long as `body` says so: a conversation can be hundreds of
    /// megabytes long.
    private static func eachLine(of file: URL, from start: UInt64 = 0, _ body: (UnsafeRawBufferPointer) throws -> Bool) throws {
        let handle = try FileHandle(forReadingFrom: file)
        defer { try? handle.close() }
        if start > 0 { try handle.seek(toOffset: start) }
        var rest = Data(), goesOn = true
        while goesOn, let chunk = try handle.read(upToCount: 1 << 20), !chunk.isEmpty {
            try chunk.withUnsafeBytes { bytes in
                var from = 0
                while goesOn, from < bytes.count, let end = memchr(bytes.baseAddress! + from, 10, bytes.count - from) {
                    let at = UnsafeRawPointer(end) - bytes.baseAddress!, line = UnsafeRawBufferPointer(rebasing: bytes[from..<at])
                    if rest.isEmpty { goesOn = try body(line) } else {
                        rest.append(contentsOf: line)
                        goesOn = try rest.withUnsafeBytes(body)
                        rest = Data()
                    }
                    from = at + 1
                }
                if goesOn, from < bytes.count { rest.append(contentsOf: bytes[from...]) }
            }
        }
        if goesOn, !rest.isEmpty { _ = try rest.withUnsafeBytes(body) }
    }
}

/// Codex's side: its app-server lists a thread's items and forks it after any of its turns.
public enum CodexGoBack {
    /// What happened from the turn `turn` on, by the thread's `items` and its subagents', oldest first.
    /// Nil when the turn isn't among them.
    public static func since(_ turn: String, items: [[String: Any]], agents: [[[String: Any]]] = []) -> SinceMessage? {
        guard let start = items.firstIndex(where: { $0["turnId"] as? String == turn }) else { return nil }
        var since = SinceMessage()
        since.before = items[..<start].last { $0["turnId"] is String }?["turnId"] as? String
        func time(_ item: [String: Any]) -> Double? { item["completedAtMs"] as? Double ?? item["startedAtMs"] as? Double }
        let began = items[start...].lazy.compactMap { $0["startedAtMs"] as? Double ?? time($0) }.first ?? 0
        // One without a time stands where the one before it does.
        func timed(_ list: some Sequence<[String: Any]>) -> [(time: Double, item: [String: Any])] {
            var last = began
            return list.map { last = max(last, time($0) ?? last); return (last, $0) }
        }
        var all = timed(items[start...])
        for agent in agents { all += timed(agent.filter { (time($0) ?? began) >= began }) }
        for (_, item) in all.enumerated().sorted(by: { ($0.element.time, $0.offset) < ($1.element.time, $1.offset) }).map(\.element) {
            let status = item["status"] as? String
            switch item["type"] as? String {
            case "fileChange" where status == nil || status == "completed":
                since.edits += (item["changes"] as? [[String: Any]] ?? []).compactMap(FileEdit.codex)
            case "commandExecution" where status != "declined":
                let command = SessionTranscript.plainCommand(item["command"] as? String ?? "")
                // Codex says itself when a command only reads.
                let actions = item["commandActions"] as? [[String: Any]] ?? []
                if !actions.isEmpty, actions.allSatisfy({ ["read", "listFiles", "search"].contains($0["type"] as? String ?? "") }) { continue }
                if !command.isEmpty, !SinceMessage.onlyLooks(command) { since.commands.append(command) }
            default: break
            }
        }
        return since
    }

    /// The threads of the subagents these items tell of.
    public static func agents(in items: [[String: Any]]) -> [String] {
        var seen = Set<String>()
        return items.flatMap(CodexAgentActivity.events(in:)).map(\.id).filter { seen.insert($0).inserted }
    }
}
