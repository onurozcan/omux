import Foundation
import OmuxCLIProtocol
import OmuxCore
import Combine

/// Only definitions and explicit grants live in omux. Authentication refers to a
/// variable in the user's environment. Never include the resolved token in a file.
struct SharedMCPServer: Codable, Identifiable, Equatable {
    enum Transport: String, Codable { case stdio, http }
    var id = UUID()
    var name = ""
    var transport = Transport.stdio
    var target = ""
    var arguments: [String] = []
    var tokenVariable = ""
    var enabled = true
    var needsReview: Bool?
    var agents: Set<SessionProvider> = []
    var projects: Set<UUID> = []
    var allProjects = false
    // Only omux's own bundled tool server gets these, never saved or
    // imported via SharedMCP.json, command arguments or Claude's launch file.
    var sessionEnvironment: [String: String]?
    private enum CodingKeys: String, CodingKey {
        case id, name, transport, target, arguments, tokenVariable, enabled, needsReview, agents, projects, allProjects
    }

    static let providers: [SessionProvider] = [.claude, .codex, .gemini]
    /// How the bundled command is started as the server of omux's own tools.
    static let toolArguments = ["mcp", "session"]
    var offersSessionTools: Bool { sessionEnvironment != nil && arguments == Self.toolArguments }
    var identifier: String { "omux-" + name }
    /// All a session's list says about where it is.
    var kind: String { transport == .http ? "HTTP" : "stdio" }

    private static func validTokenVariable(_ key: String) -> Bool {
        !key.hasPrefix("OMUX_") && key.range(of: #"^[A-Za-z_][A-Za-z0-9_]*\z"#, options: .regularExpression) != nil
    }

    var problem: String? {
        guard name.range(of: #"^[a-zA-Z0-9][a-zA-Z0-9_-]{0,42}\z"#, options: .regularExpression) != nil else {
            return "Use a short server name with letters, numbers, dashes or underscores."
        }
        guard !target.isEmpty, !target.contains("\0"), !target.contains(where: \.isNewline) else {
            return transport == .stdio ? "Enter an executable name or path." : "Enter the server URL."
        }
        guard !([target] + arguments).contains(where: { $0.range(of: "${", options: .literal) != nil }) else {
            return "Use literal commands, arguments and URLs. Set the bearer token variable separately."
        }
        if transport == .http {
            if tokenVariable.hasPrefix("OMUX_") { return "Omux session variables are private to this Mac." }
            guard let url = URLComponents(string: target), let host = url.host?.lowercased(), !host.isEmpty,
                  url.scheme == "https" || (url.scheme == "http" && ["localhost", "127.0.0.1", "[::1]"].contains(host)),
                  url.user == nil, url.password == nil, url.query == nil, url.fragment == nil else {
                return "Use HTTPS or a local HTTP server. Keep credentials and query parameters out of the URL."
            }
            guard tokenVariable.isEmpty || Self.validTokenVariable(tokenVariable) else {
                return "Enter the name of a bearer token environment variable."
            }
        } else {
            guard !target.hasPrefix("-"), (target.hasPrefix("/") || !target.contains(where: \.isWhitespace)),
                  !target.contains("/") || target.hasPrefix("/"), !arguments.contains(where: { $0.contains("\0") }) else {
                return "Enter the executable alone. Put each argument on a separate line."
            }
        }
        guard !agents.isDisjoint(with: Self.providers) else { return "Select at least one agent." }
        guard allProjects || !projects.isEmpty else { return "Select a local project or allow all local projects." }
        return nil
    }

    func allows(_ provider: SessionProvider, group: TabGroup) -> Bool {
        enabled && needsReview != true && !group.isRemote && Self.providers.contains(provider) && agents.contains(provider)
            && (allProjects || projects.contains(group.id)) && problem == nil
    }

    var claude: [String: Any] {
        if transport == .stdio {
            var value: [String: Any] = ["type": "stdio", "command": target, "args": arguments]
            // Claude inherits the tab environment into stdio children. Only our
            // bundled tool server should inherit the values for the CLI socket.
            if sessionEnvironment == nil {
                value["env"] = ["OMUX_TOKEN": "", "OMUX_SOCKET": "", "OMUX_TAB_ID": ""]
            }
            return value
        }
        var value: [String: Any] = ["type": "http", "url": target]
        if !tokenVariable.isEmpty { value["headers"] = ["Authorization": "Bearer ${\(tokenVariable)}"] }
        return value
    }

    /// Claude runs in the interactive login shell. Check exported names there,
    /// after startup files have run, without copying a secret into the command.
    static func guardClaudeTokens(_ command: String, servers: [Self]) -> String {
        let keys = Set(servers.filter { $0.transport == .http }.map(\.tokenVariable)).subtracting([""])
        guard !keys.isEmpty else { return command }
        guard keys.allSatisfy(validTokenVariable) else {
            return "echo 'omux: Fix the bearer token variable in MCP settings before starting Claude.' >&2"
        }
        let checks = keys.sorted().map { key in
            #"case "${\#(key):-}" in ""|*[[:cntrl:]]*) echo "omux: Export a valid \#(key) or disable its shared MCP server before starting Claude." >&2; exit 1;; esac"#
        }
        return "/bin/sh -c " + Git.quote(checks.joined(separator: "; ")) + " && " + command
    }

    var codex: [String: Any] {
        if let sessionEnvironment {
            return ["command": target, "args": arguments, "env_vars": sessionEnvironment.keys.sorted()]
        }
        if transport == .stdio { return ["command": target, "args": arguments] }
        var value: [String: Any] = ["url": target]
        if !tokenVariable.isEmpty { value["bearer_token_env_var"] = tokenVariable }
        return value
    }

    func gemini(environment: [String: String]) throws -> [String: Any] {
        if transport == .stdio {
            let variables = (sessionEnvironment ?? [:]).map { ["name": $0.key, "value": $0.value] }
            return ["name": identifier, "command": target, "args": arguments, "env": variables]
        }
        var headers = [[String: String]]()
        if !tokenVariable.isEmpty {
            guard let token = environment[tokenVariable], !token.isEmpty, !token.contains(where: \.isNewline) else {
                throw SharedMCPError("Set \(tokenVariable) for the shared server \(name) or turn off its Gemini access in Settings.")
            }
            headers.append(["name": "Authorization", "value": "Bearer " + token])
        }
        return ["name": identifier, "type": "http", "url": target, "headers": headers]
    }

    /// Gemini expects header values over ACP. Read missing variables from the
    /// login shell with positional arguments, just as the other CLIs see them.
    static func geminiServers(_ servers: [Self], environment: [String: String]? = nil) async throws -> [[String: Any]] {
        guard !servers.isEmpty else { return [] }
        var env = environment ?? ProcessInfo.processInfo.environment
        let missing = Set(servers.filter { $0.transport == .http }.map(\.tokenVariable)).filter { !$0.isEmpty && env[$0] == nil }
        if environment == nil, !missing.isEmpty {
            let values = await Task.detached(priority: .userInitiated) {
                var values = [String: String]()
                for key in missing {
                    let process = Process()
                    process.executableURL = URL(fileURLWithPath: "/bin/zsh")
                    process.arguments = ["-lc", "exec /usr/bin/printenv \"$1\"", "omux", key]
                    process.standardInput = FileHandle.nullDevice
                    let result = ChildProcess.run(process, timeout: 4)
                    guard result.status == 0 else { continue }
                    values[key] = String(decoding: result.out, as: UTF8.self).trimmingCharacters(in: .newlines)
                }
                return values
            }.value
            env.merge(values) { $1 }
        }
        return try servers.map { try $0.gemini(environment: env) }
    }

    static func codexConfig(_ servers: [Self], effort: String?) -> [String: Any] {
        var config: [String: Any] = [:]
        if let effort { config["model_reasoning_effort"] = effort }
        for server in servers { config["mcp_servers." + server.identifier] = server.codex }
        return config
    }
}

struct SharedMCPError: LocalizedError {
    let message: String
    init(_ message: String) { self.message = message }
    var errorDescription: String? { message }
}

@MainActor
final class SharedMCP: ObservableObject {
    // The workspace itself can predate private settings directories. Keep it
    // untouched and only read the old file as a source of disabled drafts.
    static let shared = SharedMCP(directory: Persistence.directory.appendingPathComponent("MCP", isDirectory: true),
                                  legacyDirectory: Persistence.directory)
    private let directory: URL
    private let storage: AuthenticatedSettingsFile
    private var archiveOnRecovery = false
    private(set) var drafts: [SharedMCPServer]?
    @Published private(set) var servers: [SharedMCPServer] = []
    @Published private(set) var issue: String?
    /// What each session of Claude Code got when it started, by name.
    private(set) var given: [UUID: Set<String>] = [:]

    init(directory: URL, legacyDirectory: URL? = nil, key: SettingsSigningKey = .keychain) {
        self.directory = directory
        storage = AuthenticatedSettingsFile(directory.appendingPathComponent("SharedMCP.json"), key: key)
        do {
            if let data = try storage.read() {
                servers = try Self.entries(data)
            } else if let legacyDirectory {
                let old = PrivateSettingsFile(url: legacyDirectory.appendingPathComponent("SharedMCP.json"))
                // An unsafe legacy file can be left in place. The new catalog
                // lives in a different folder and starts empty in that case.
                do {
                    if let data = try old.read(legacy: true) { prepareReview(data) }
                } catch { prepareReview(nil) }
            }
        } catch SettingsFileError.changed {
            archiveOnRecovery = true
            prepareReview(try? storage.unverifiedDrafts())
        } catch {
            issue = "Shared servers disabled. \(error.localizedDescription) Original settings preserved."
        }
        clearStaleLaunchFiles()
    }

    private static func entries(_ data: Data) throws -> [SharedMCPServer] {
        let entries = try JSONDecoder().decode([SharedMCPServer].self, from: data)
        guard Set(entries.map(\.id)).count == entries.count,
              Set(entries.map { $0.name.lowercased() }).count == entries.count else { throw CocoaError(.fileReadCorruptFile) }
        return entries
    }

    private func prepareReview(_ data: Data?) {
        let entries = data.flatMap { try? Self.entries($0) } ?? []
        drafts = entries.map { original in
            var entry = original
            entry.enabled = false
            entry.needsReview = true
            return entry
        }
        issue = "omux couldn’t verify SharedMCP.json. All shared servers are off. The original file will be kept."
    }

    func recoverDisabled() throws {
        guard let drafts else { return }
        if archiveOnRecovery {
            try storage.archive()
            archiveOnRecovery = false
        }
        try storage.write(JSONEncoder().encode(drafts))
        servers = drafts
        self.drafts = nil
        issue = nil
    }

    func conflict(_ entry: SharedMCPServer) -> String? {
        if servers.contains(where: { $0.id != entry.id && $0.name.lowercased() == entry.name.lowercased() }) {
            return "A shared server already uses this name."
        }
        return entry.problem
    }

    func save(_ entry: SharedMCPServer) throws {
        if let warning = conflict(entry) { throw SharedMCPError(warning) }
        var updated = servers.filter { $0.id != entry.id }
        updated.append(entry)
        try persist(updated.sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending })
    }

    func remove(_ id: UUID) throws {
        let gone = servers.first { $0.id == id }
        try persist(servers.filter { $0.id != id })
        gone.map(AgentDesk.unregister)
    }

    private func persist(_ updated: [SharedMCPServer]) throws {
        if let issue { throw SharedMCPError(issue) }
        try storage.write(JSONEncoder().encode(updated))
        servers = updated
    }

    func granted(to provider: SessionProvider, in group: TabGroup) -> [SharedMCPServer] {
        servers.filter { $0.allows(provider, group: group) }
    }

    private func path(_ tab: UUID) -> URL {
        directory.appendingPathComponent("MCP-\(getpid())-\(tab.uuidString).json")
    }

    // A second instance can use the same workspace. Only remove our launch
    // format for a process known to have exited, never a live session's file.
    private func clearStaleLaunchFiles() {
        let names = (try? FileManager.default.contentsOfDirectory(atPath: directory.path)) ?? []
        for name in names where name.hasPrefix("MCP-") && name.hasSuffix(".json") {
            let fields = name.dropFirst(4).dropLast(5).split(separator: "-", maxSplits: 1)
            guard fields.count == 2, let pid = pid_t(fields[0]), pid > 0,
                  UUID(uuidString: String(fields[1])) != nil,
                  kill(pid, 0) != 0, errno == ESRCH else { continue }
            try? PrivateSettingsFile(url: directory.appendingPathComponent(name)).remove()
        }
    }

    /// A single file argument avoids putting server commands in the terminal
    /// scrollback. Never edit the provider's own settings or project files.
    func claudeArgument(tab: UUID, group: TabGroup, servers: [SharedMCPServer]? = nil) throws -> String? {
        let entries = servers ?? granted(to: .claude, in: group)
        given[tab] = Set(entries.map(\.identifier))
        guard !entries.isEmpty else { clearLaunchFile(tab); return nil }
        let servers = Dictionary(uniqueKeysWithValues: entries.map { ($0.identifier, $0.claude) })
        let url = path(tab)
        try PrivateSettingsFile(url: url).write { try JSONSerialization.data(withJSONObject: ["mcpServers": servers]) }
        // The tools that only look, or only change what omux shows, run without a question. The
        // form with "=" takes one value, so nothing after it is read as another tool.
        let free = entries.filter(\.offersSessionTools).flatMap { server in
            SessionTool.allCases.filter(\.runsFreely).map { "mcp__\(server.identifier)__\($0.rawValue)" }
        }
        return "--mcp-config " + Git.quote(url.path) + (free.isEmpty ? "" : " --allowedTools=" + Git.quote(free.joined(separator: ",")))
    }

    /// Shared after the session had started: it gets the server when it starts again.
    func isLate(_ server: String, in tab: UUID) -> Bool {
        servers.contains { $0.identifier == server } && given[tab]?.contains(server) == false
    }

    func clearLaunchFile(_ tab: UUID) { try? PrivateSettingsFile(url: path(tab)).remove() }
}
