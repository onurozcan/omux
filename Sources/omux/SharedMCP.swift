import Foundation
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
    var agents: Set<SessionProvider> = []
    var projects: Set<UUID> = []
    var allProjects = false

    static let providers: [SessionProvider] = [.claude, .codex, .gemini]
    var identifier: String { "omux-" + name }

    var problem: String? {
        guard name.range(of: #"^[a-zA-Z0-9][a-zA-Z0-9_-]{0,42}\z"#, options: .regularExpression) != nil else {
            return "Use a short server name with letters, numbers, dashes or underscores."
        }
        guard !target.isEmpty, !target.contains("\0"), !target.contains(where: \.isNewline) else {
            return transport == .stdio ? "Enter an executable name or path." : "Enter the server URL."
        }
        if transport == .http {
            guard let url = URLComponents(string: target), let host = url.host?.lowercased(), !host.isEmpty,
                  url.scheme == "https" || (url.scheme == "http" && ["localhost", "127.0.0.1", "[::1]"].contains(host)),
                  url.user == nil, url.password == nil, url.query == nil, url.fragment == nil else {
                return "Use HTTPS or a local HTTP server. Keep credentials and query parameters out of the URL."
            }
            guard tokenVariable.isEmpty || tokenVariable.range(of: #"^[A-Za-z_][A-Za-z0-9_]*\z"#, options: .regularExpression) != nil else {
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
        enabled && !group.isRemote && Self.providers.contains(provider) && agents.contains(provider)
            && (allProjects || projects.contains(group.id)) && problem == nil
    }

    var claude: [String: Any] {
        if transport == .stdio { return ["type": "stdio", "command": target, "args": arguments] }
        var value: [String: Any] = ["type": "http", "url": target]
        if !tokenVariable.isEmpty { value["headers"] = ["Authorization": "Bearer ${\(tokenVariable)}"] }
        return value
    }

    var codex: [String: Any] {
        if transport == .stdio { return ["command": target, "args": arguments] }
        var value: [String: Any] = ["url": target]
        if !tokenVariable.isEmpty { value["bearer_token_env_var"] = tokenVariable }
        return value
    }

    func gemini(environment: [String: String]) throws -> [String: Any] {
        if transport == .stdio {
            return ["name": identifier, "command": target, "args": arguments, "env": [[String: String]]()]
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
    static let shared = SharedMCP(directory: Persistence.directory)
    private let directory: URL
    private var file: URL { directory.appendingPathComponent("SharedMCP.json") }
    @Published private(set) var servers: [SharedMCPServer] = []
    @Published private(set) var issue: String?

    init(directory: URL) {
        self.directory = directory
        guard FileManager.default.fileExists(atPath: file.path) else { return }
        do {
            let entries = try JSONDecoder().decode([SharedMCPServer].self, from: Data(contentsOf: file))
            guard Set(entries.map(\.id)).count == entries.count,
                  Set(entries.map { $0.name.lowercased() }).count == entries.count else { throw CocoaError(.fileReadCorruptFile) }
            servers = entries
        } catch { issue = "Could not read SharedMCP.json. The original file has been preserved." }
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

    func remove(_ id: UUID) throws { try persist(servers.filter { $0.id != id }) }

    private func persist(_ updated: [SharedMCPServer]) throws {
        if let issue { throw SharedMCPError(issue) }
        try write(JSONEncoder().encode(updated), to: file)
        servers = updated
    }

    private func write(_ data: Data, to url: URL) throws {
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        try data.write(to: url, options: .atomic)
        try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: url.path)
    }

    func granted(to provider: SessionProvider, in group: TabGroup) -> [SharedMCPServer] {
        servers.filter { $0.allows(provider, group: group) }
    }

    private func path(_ tab: UUID) -> URL { directory.appendingPathComponent("MCP-\(tab.uuidString).json") }

    /// A single file argument avoids putting server commands in the terminal
    /// scrollback. Never edit the provider's own settings or project files.
    func claudeArgument(tab: UUID, group: TabGroup) throws -> String? {
        let entries = granted(to: .claude, in: group)
        guard !entries.isEmpty else { clearLaunchFile(tab); return nil }
        let servers = Dictionary(uniqueKeysWithValues: entries.map { ($0.identifier, $0.claude) })
        let url = path(tab)
        try write(JSONSerialization.data(withJSONObject: ["mcpServers": servers]), to: url)
        return "--mcp-config " + Git.quote(url.path)
    }

    func clearLaunchFile(_ tab: UUID) { try? FileManager.default.removeItem(at: path(tab)) }
}
