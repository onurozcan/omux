import Foundation

public enum SessionProvider: String, Codable, CaseIterable, Identifiable {
    case claude, codex, gemini, shell, custom

    public var isAgent: Bool { self == .claude || self == .codex || self == .gemini }

    public var id: String { rawValue }
    public var label: String {
        switch self {
        case .claude: return "Claude Code"
        case .codex: return "Codex"
        case .gemini: return "Gemini"
        case .shell: return "Plain shell"
        case .custom: return "Custom command"
        }
    }

    public var command: String {
        switch self {
        case .claude: return "claude"
        case .codex: return "codex"
        case .gemini: return "gemini"
        case .shell, .custom: return ""
        }
    }

    /// Whether omux may start this agent on its own in `directory`. An agent started in the
    /// home folder takes all of it as its project and reads Downloads, Documents, Pictures and
    /// Music, so macOS asks the user, in omux's name, for access to each of them.
    public func startsAutomatically(in directory: String, home: String = NSHomeDirectory()) -> Bool {
        guard isAgent else { return true }
        func normalized(_ path: String) -> String { ((path as NSString).expandingTildeInPath as NSString).standardizingPath }
        return normalized(directory) != normalized(home)
    }

    /// Only standard Codex and Gemini commands opt into managed sessions.
    /// Wrappers and additional arguments remain ordinary commands.
    public static func infer(command: String?) -> SessionProvider {
        let raw = (command ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        if raw.isEmpty { return .shell }
        if raw == "gemini" { return .gemini }
        if raw == "codex" { return .codex }
        if raw == "claude" || raw.hasPrefix("claude ") { return .claude }
        return .custom
    }

    public static func claudeCommand(_ raw: String, sessionID: UUID, conversationExists: Bool, continueLatest: Bool = false) -> String {
        let parts = raw.split(separator: " ", maxSplits: 1).map(String.init)
        guard parts.first == "claude" else { return raw }
        let rest = parts.count > 1 ? parts[1] : ""
        let words = rest.split(whereSeparator: \.isWhitespace).map(String.init)
        let flags: Set<String> = ["--resume", "-r", "--continue", "-c", "--session-id"]
        if words.contains(where: { flags.contains($0) || $0.hasPrefix("--resume=") || $0.hasPrefix("--session-id=") }) { return raw }
        let session = sessionID.uuidString.lowercased()
        let flag = conversationExists ? "--resume \(session)" : (continueLatest ? "--continue" : "--session-id \(session)")
        return ["claude", flag, rest].filter { !$0.isEmpty }.joined(separator: " ")
    }

    /// Starts Claude Code with every permission prompt skipped, unless the command already
    /// chooses a permission mode itself. Other programs are left alone.
    public static func withBypassPermissions(_ command: String) -> String {
        guard command.split(whereSeparator: \.isWhitespace).first == "claude" else { return command }
        return permissionMode(in: command) != nil ? command : command + " --permission-mode bypassPermissions"
    }

    /// The permission mode a Claude Code command chooses itself.
    public static func permissionMode(in command: String) -> String? {
        let words = command.split(whereSeparator: \.isWhitespace).map(String.init), flag = "--permission-mode"
        guard words.first == "claude" else { return nil }
        if words.contains("--dangerously-skip-permissions") { return "bypassPermissions" }
        if let word = words.first(where: { $0.hasPrefix(flag + "=") }) { return String(word.dropFirst(flag.count + 1)) }
        return words.firstIndex(of: flag).map { words.indices.contains($0 + 1) ? words[$0 + 1] : "" }
    }
}
