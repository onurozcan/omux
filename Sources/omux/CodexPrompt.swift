import Foundation

/// The conversation and turn a new Codex session carries on from.
struct CodexFork: Equatable {
    let thread: String
    let turn: String
}

/// A message as Codex's app-server takes it.
enum CodexPrompt {
    /// The text as written, and the pictures it names as pictures: as a path alone Codex would
    /// have to open each one itself. A path is on this Mac, so `local` says whether Codex is too.
    static func input(_ text: String, local: Bool = true) -> [[String: Any]] {
        let pictures = local ? TranscriptParser.imageFiles(in: text).filter { formats.contains(($0 as NSString).pathExtension.lowercased()) } : []
        return [["type": "text", "text": text]] + pictures.prefix(10).map { ["type": "localImage", "path": $0] }
    }

    /// The ones Codex reads; the path in the text stands for any other.
    private static let formats: Set<String> = ["png", "jpg", "jpeg", "gif", "webp"]

    /// What only Codex's own screen can take: its other slash commands, and shell lines.
    static func needsTerminal(_ text: String) -> Bool { TranscriptParser.isCommand(text) || text.hasPrefix("!") }

    /// The commands omux gives Codex directly.
    enum Command: Equatable {
        case compact, review(String?)

        init?(_ text: String) {
            let words = text.split(maxSplits: 1, whereSeparator: \.isWhitespace)
            let rest = words.count > 1 ? String(words[1]).trimmingCharacters(in: .whitespacesAndNewlines) : ""
            switch words.first {
            case "/compact" where rest.isEmpty: self = .compact
            case "/review": self = .review(rest.isEmpty ? nil : rest)
            default: return nil
            }
        }
    }

    static func reviewTarget(_ instructions: String?) -> [String: Any] {
        instructions.map { ["type": "custom", "instructions": $0] } ?? ["type": "uncommittedChanges"]
    }
}
