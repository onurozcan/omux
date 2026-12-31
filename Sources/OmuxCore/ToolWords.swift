import Foundation

/// A tool call in the few words a person needs: what it does, what came of it and, when it
/// failed, why. The command and everything it printed are in the opened row.
public enum ToolWords {
    /// How much of a command an opened row shows; the terminal keeps the rest.
    static let mostCommand = 4000

    /// The agent's own words for a command, on one line.
    static func title(_ description: String?) -> String? {
        guard let words = description?.split(whereSeparator: \.isWhitespace).joined(separator: " "), !words.isEmpty else { return nil }
        return words.count > 160 ? String(words.prefix(160)) + "…" : words
    }

    static func command(_ text: String) -> String {
        text.count > mostCommand ? String(text.prefix(mostCommand)) + "\n…" : text
    }

    // MARK: What came of it

    /// "42 lines", "build exit 0", "Exit 1". Never raw data, and never half a sentence of it.
    public static func outcome(of name: String, text: String, error: Bool, images: Int = 0) -> String {
        if error {
            if let code = exitCode(text) { return "Exit \(code)" }
            if isDeclined(text) { return "Declined" }
            if ["Permission for this ", "Permission to use", "Auto mode could not"].contains(where: text.hasPrefix) { return "Not allowed" }
            return "Failed"
        }
        if images > 0 { return "\(images) image\(images == 1 ? "" : "s")" }
        if name == "TaskStop" || name == "KillShell" { return "Stopped" }
        var lines = readable(text)
        // Claude Code numbers the lines of a file, also the empty one after its last line break.
        if name == "Read", lines.count > 1, lines.last?.allSatisfy(\.isNumber) == true { lines.removeLast() }
        if name == "Read", lines.count == 1, lines[0].range(of: #"^\d+(\t|→)"#, options: .regularExpression) != nil { return "1 line" }
        guard let first = lines.first, !(lines.count == 1 && first.hasPrefix("(") && first.hasSuffix("no output)")) else { return "Done" }
        if first.hasPrefix("{") || first.hasPrefix("[{") || first == "[" { return message(inData: text) ?? "Done" }
        guard lines.count == 1 else { return "\(lines.count.formatted(.number.locale(Locale(identifier: "en_US")))) lines" }
        return first.count > 60 ? String(first.prefix(60)) + "…" : first
    }

    /// The line of a failed call's output that says what went wrong. Nil when nothing in it
    /// does: a search that found nothing ends with an error too.
    public static func trouble(in text: String) -> String? {
        // Said to the agent, not to whoever declined it: only their own words are worth a line.
        if isDeclined(text) {
            return text.range(of: "the user said:", options: .caseInsensitive).map { text[$0.upperBound...].trimmingCharacters(in: .whitespacesAndNewlines) }
                .flatMap { $0.isEmpty ? nil : $0.count > 200 ? String($0.prefix(200)) + "…" : $0 }
        }
        // What follows the reason is advice for the agent.
        if text.hasPrefix("Permission for this "), let reason = text.range(of: "Reason: ") {
            let words = text[reason.upperBound...].components(separatedBy: ". If you have other tasks")[0].prefix(200)
            return "Auto mode refused this (\(words.trimmingCharacters(in: CharacterSet(charactersIn: "[] \n"))))"
        }
        if text.hasPrefix("Permission for this command was denied by a built-in Claude Code safety check") {
            let flagged = text.range(of: "What was flagged: ").flatMap { found in
                // Its first sentence. The command quoted in it can have a full stop of its own.
                text[found.upperBound...].split(whereSeparator: \.isWhitespace).joined(separator: " ").prefixMatch(of: #/(?:`[^`]*`|.)+?(?=\. |\.?$)/#)
            }
            return "Claude Code refused this by itself" + (flagged.map { " (\($0.0.prefix(200)))" } ?? "")
        }
        var lines = readable(text)
        if exitCode(text) != nil { lines.removeFirst() }
        if lines.count > 400 { lines = Array(lines.suffix(400)) }
        let telling = lines.filter { $0.range(of: harmless, options: .regularExpression) == nil }
        let line = telling.first { $0.range(of: plain, options: .regularExpression) != nil }
            ?? telling.last { $0.range(of: likely, options: .regularExpression) != nil }
            ?? (lines.count == 1 ? lines[0] : nil)
        return line.map { $0.count > 200 ? String($0.prefix(200)) + "…" : $0 }
    }

    /// By the user: a call of the session itself, or of an agent, which is told in other words.
    private static func isDeclined(_ text: String) -> Bool {
        text.hasPrefix("The user doesn't want to proceed")
            || text.hasPrefix("Permission for this tool use was denied") && text.firstMatch(of: #/The user (?:declined it|said:)/#) != nil
    }

    private static let plain = #"(?i)(\b|[a-z])(error|fatal|exception|panic)( ?\[?[\w.-]*\]?)?:"#
    private static let likely = #"(?i)\b(errors?|fatal|failed|failure|exception|denied|not found|cannot|can['’]t|could ?n[o'’]t|no such|unable|undefined|unexpected|invalid|missing|timed out|refused)\b"#
    private static let harmless = #"(?i)\b(0|no|without) (errors?|failures?|failed)\b"#

    private static func exitCode(_ text: String) -> Int? {
        guard text.hasPrefix("Exit code ") else { return nil }
        return Int(text.dropFirst("Exit code ".count).prefix { $0.isNumber })
    }

    /// The lines with something on them, without terminal colours or the tags tools wrap their errors in.
    private static func readable(_ text: String) -> [String] {
        text.replacingOccurrences(of: #"\x1b\[[0-9;?]*[A-Za-z]|</?tool_use_error>"#, with: "", options: .regularExpression)
            .split(whereSeparator: \.isNewline).lazy
            .map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
    }

    /// Tools for programs answer with data. A short message in it is worth showing, the rest isn't.
    private static func message(inData text: String) -> String? {
        guard text.utf8.count < 200_000, let data = try? JSONSerialization.jsonObject(with: Data(text.utf8)) as? [String: Any],
              let words = ["message", "userMessage"].lazy.compactMap({ data[$0] as? String }).first,
              !words.isEmpty, words.count <= 60, !words.contains("\n") else { return nil }
        return words
    }

    // MARK: Codex

    /// Codex says which files a command reads and what it looks for, so the row can too.
    /// Nil when a part of the command does anything else.
    static func title(codexActions actions: [[String: Any]]) -> String? {
        var parts: [String] = []
        var files: [String] = []
        for action in actions {
            let path = (action["path"] as? String).map { ($0 as NSString).lastPathComponent }.flatMap { $0.isEmpty || $0 == "." ? nil : $0 }
            switch action["type"] as? String {
            case "read":
                guard let name = (action["name"] as? String).flatMap({ $0.isEmpty ? nil : ($0 as NSString).lastPathComponent }) ?? path else { return nil }
                if !files.contains(name) { files.append(name) }
            case "listFiles":
                parts.append("list files" + (path.map { " in " + $0 } ?? ""))
            case "search":
                guard let query = action["query"] as? String, !query.isEmpty else { return nil }
                parts.append("search for “\(query)”" + (path.map { " in " + $0 } ?? ""))
            default:
                return nil
            }
        }
        if !files.isEmpty { parts.insert("read " + listed(files), at: 0) }
        guard !parts.isEmpty else { return nil }
        let words = listed(parts)
        return title(words.prefix(1).uppercased() + words.dropFirst())
    }

    private static func listed(_ items: [String]) -> String {
        switch items.count {
        case 1: return items[0]
        case 2: return items[0] + " and " + items[1]
        default: return items[0] + ", " + items[1] + " and \(items.count - 2) more"
        }
    }
}
