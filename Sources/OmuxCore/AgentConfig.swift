import Foundation

/// What Claude Code or Codex has set up, read from their files: for the transcript view's
/// overviews of MCP servers, plugins, skills, agents, hooks and permissions, which the terminal
/// otherwise shows in dialogs. Changes go through the agents' own command lines, or, for
/// permission rules, the settings files Claude Code reads.
public enum AgentConfig {
    public struct Row: Equatable, Encodable, Sendable {
        public var name: String
        public var detail: String
        public var note: String
        /// The dot in front of the row: "on", "off", "ask" for what needs the user, "bad" for what
        /// fails, "busy" while something is done to it, or "".
        public var state: String = ""
        /// What can be done to it, what helps now first: login, retry, reconnect, enable, disable, logout, remove, uninstall…
        public var actions: [String] = []
        /// What the action needs: a scope, a plugin id with scope, or a settings file.
        public var arg: String = ""
        /// How it is, in words: "Needs sign-in".
        public var status: String = ""
        /// What to know about that, behind it.
        public var advice: String = ""

        public init(name: String, detail: String, note: String, state: String = "", actions: [String] = [], arg: String = "") {
            self.name = name; self.detail = detail; self.note = Self.place(note); self.state = state; self.actions = actions; self.arg = arg
        }

        /// A server omux shares, added while the session ran.
        public mutating func joinsAfterRestart() {
            (state, status, advice, actions) = ("ask", "Joins after a restart", "This session started before the server was added.", ["restart"])
        }

        /// Where it is set up. The agents have a word of their own for each place.
        static func place(_ scope: String) -> String {
            switch scope {
            case "user": "All projects"
            case "project", "repo": "This project"
            case "user local": "All projects (local)"
            case "project local", "project (local)": "This project (local)"
            case "system": "Built in"
            case "admin", "mdm", "cloudRequirements", "cloudManagedConfig", "legacyManagedConfigFile", "legacyManagedConfigMdm": "Managed"
            case "sessionFlags": "This session"
            default: scope
            }
        }
    }

    public struct Overview: Equatable, Encodable, Sendable {
        public var title: String
        public var summary: String
        public var rows: [Row]
        /// The Claude Code command that manages this, for the button.
        public var command: String
        /// Which add form the page offers: "mcp", "codex-mcp" or "permission".
        public var form: String?
        /// Which overview this is, so an action can rebuild it.
        public var kind: String = ""
        /// What to say when there are no rows, instead of "Nothing set up."
        public var empty: String?
        /// One extra button in the header, and the action it posts.
        public var actionID: String?
        public var actionLabel: String?
        /// The agent is being asked how these are.
        public var checking = false
        /// The add form is open from the start.
        public var opensForm = false

        public init(title: String, summary: String, rows: [Row], command: String, form: String? = nil, kind: String = "", empty: String? = nil,
                    actionID: String? = nil, actionLabel: String? = nil) {
            self.title = title; self.summary = summary; self.rows = rows; self.command = command; self.form = form; self.kind = kind
            self.empty = empty; self.actionID = actionID; self.actionLabel = actionLabel
        }
    }

    /// Claude Code's user-scope MCP servers, as configured: name and its config object.
    public static func claudeUserServers() -> [(name: String, server: [String: Any])] {
        let servers = json("\(home)/.claude.json")?["mcpServers"] as? [String: Any] ?? [:]
        return servers.sorted { $0.key < $1.key }.compactMap { name, value in (value as? [String: Any]).map { (name, $0) } }
    }

    private static var home: String { NSHomeDirectory() }

    static func json(_ path: String) -> [String: Any]? {
        guard let data = FileManager.default.contents(atPath: path) else { return nil }
        return try? JSONSerialization.jsonObject(with: data) as? [String: Any]
    }

    public static let commands: Set<String> = ["mcp", "plugins", "plugin", "skills", "agents", "hooks", "permissions", "commands", "status", "version", "account"]

    public static func hasOverview(for command: String) -> Bool { commands.contains(command) }

    public static func overview(for command: String, project: String, provider: SessionProvider = .claude) -> Overview? {
        if provider == .gemini { return geminiOverview(for: command, project: project) }
        if provider == .codex { return codexOverview(for: command, project: project) }
        var overview: Overview?
        switch command {
        case "mcp": overview = mcp(project: project)
        case "plugins", "plugin": overview = plugins(project: project)
        case "skills": overview = skills(project: project)
        case "agents": overview = agents(project: project)
        case "hooks": overview = hooks(project: project)
        case "permissions": overview = permissions(project: project)
        case "commands": overview = commands(project: project)
        case "status", "version", "account": overview = status()
        default: return nil
        }
        overview?.kind = command == "plugin" ? "plugins" : command
        return overview
    }

    // MARK: Claude Code's own defaults

    public struct ClaudeDefaults {
        public var model: String?
        /// The effort set in the environment, which goes before any choice.
        public var forcedEffort: String?
        /// A default effort for all models, when there is one.
        public var effort: String?
        /// Per-model effort, as /effort saves it.
        public var effortByModel: [String: String]

        /// The level saved for a model. The newer ones don't heed the one for all.
        public func savedEffort(for model: String?) -> String? {
            model.flatMap { effortByModel[$0] } ?? (AgentConfig.defaultEffort(of: model) == "medium" ? nil : effort)
        }
    }

    /// The effort a Claude model starts with when nobody chose one. "medium" for the newer models,
    /// and for a name without a version, which means the newest.
    public static func defaultEffort(of model: String?) -> String {
        guard let found = model?.firstMatch(of: #/(fable|opus|sonnet|haiku)-([0-9]{1,2})(?:-([0-9]{1,2}))?(?![0-9])/#) else { return "medium" }
        let version = (Int(found.2) ?? 0, found.3.flatMap { Int($0) } ?? 0)
        if version >= (found.1 == "fable" ? (5, 2) : (5, 5)) { return "medium" }
        return found.1 == "opus" && version == (4, 7) ? "xhigh" : "high"
    }

    private static var defaultsCache: (at: Date, value: ClaudeDefaults)?

    /// The model and effort Claude Code starts with when omux passes none: from its settings file,
    /// read at most every half minute since the chips ask on every redraw.
    public static func claudeDefaults() -> ClaudeDefaults {
        if let cached = defaultsCache, Date().timeIntervalSince(cached.at) < 30 { return cached.value }
        let settings = json("\(home)/.claude/settings.json") ?? [:]
        var byModel: [String: String] = [:]
        for (model, value) in settings["modelSettings"] as? [String: Any] ?? [:] {
            if let effort = (value as? [String: Any])?["effortLevel"] as? String { byModel[model] = effort }
        }
        let value = ClaudeDefaults(model: settings["model"] as? String,
                                   forcedEffort: ProcessInfo.processInfo.environment["CLAUDE_CODE_EFFORT_LEVEL"],
                                   effort: settings["effortLevel"] as? String, effortByModel: byModel)
        defaultsCache = (Date(), value)
        return value
    }

    // MARK: Status

    /// Claude Code's installed version and the account it's signed in as, from its own files.
    public static func status() -> Overview {
        var rows: [Row] = []
        let versions = (try? FileManager.default.contentsOfDirectory(atPath: "\(home)/.local/share/claude/versions")) ?? []
        let newest = versions.filter { $0.first?.isNumber == true }.sorted { $0.compare($1, options: .numeric) == .orderedAscending }.last
        rows.append(Row(name: "Claude Code", detail: newest ?? "version unknown", note: "installed", state: "on"))
        if let account = json("\(home)/.claude.json")?["oauthAccount"] as? [String: Any] {
            rows.append(Row(name: "account", detail: account["emailAddress"] as? String ?? "", note: account["fullName"] as? String ?? "", state: "on"))
            let plan = [account["planDisplayName"] as? String, account["organizationType"] as? String].compactMap { $0 }.joined(separator: " · ")
            rows.append(Row(name: "plan", detail: plan, note: account["organizationRateLimitTier"] as? String ?? "", state: "on"))
            if let org = account["organizationName"] as? String { rows.append(Row(name: "organization", detail: org, note: account["organizationRole"] as? String ?? "", state: "on")) }
        } else {
            rows.append(Row(name: "account", detail: "not signed in", note: "", state: "off"))
        }
        return Overview(title: "Claude Code", summary: "Version and account, from Claude Code's files. /status in the terminal shows the live session.",
                        rows: rows, command: "/status", kind: "status")
    }

    // MARK: Codex

    /// Offline fallback for a project without a connected Codex app-server.
    public static func codexOverview(for command: String, project: String, codexHome: String? = nil) -> Overview? {
        let codex = codexHome ?? ProcessInfo.processInfo.environment["CODEX_HOME"] ?? "\(home)/.codex"
        switch command {
        case "mcp":
            var servers = [String: Row]()
            for (file, scope) in [("\(codex)/config.toml", "user"), ("\(project)/.codex/config.toml", "project")] {
                for (name, table) in tomlTables(prefix: "mcp_servers.", in: file) {
                    guard table["url"] != nil || table["command"] != nil else { continue }
                    // Codex CLI edits user configuration. Never remove a user server hidden
                    // by an identically named project entry, or show credentials from args.
                    let http = table["url"] != nil
                    let actions = scope == "user" ? ["remove"] : []
                    // How it is, only Codex can say.
                    servers[name] = Row(name: name, detail: safe((http ? table["url"] : table["command"]) ?? ""), note: scope,
                                        state: table["enabled"] == "false" ? "off" : "", actions: actions, arg: scope)
                    if table["enabled"] == "false" { servers[name]?.status = "Off" }
                }
            }
            let rows = servers.keys.sorted().compactMap { servers[$0] }
            let claudeCount = claudeUserServers().count
            var overview = Overview(title: "MCP servers", summary: rows.isEmpty ? "Codex has none configured." : "\(rows.filter { $0.state != "off" }.count) enabled of \(rows.count) configured. Project settings depend on trust. New servers are added to your user configuration.",
                                    rows: rows, command: "/mcp", form: "codex-mcp", kind: "mcp")
            overview.empty = "Codex keeps its own list of MCP servers in ~/.codex/config.toml, separate from Claude Code's" + (claudeCount > 0 ? ", so Claude Code's \(claudeCount) aren't here until they're added to Codex." : ".")
            if claudeCount > 0 {
                overview.actionID = "mcp-import"
                overview.actionLabel = "Copy Claude Code's servers"
            }
            return overview
        case "skills":
            var rows: [Row] = []
            var seen = Set<String>()
            func add(_ root: String, _ source: String, prefix: String = "") {
                guard let names = try? FileManager.default.contentsOfDirectory(atPath: root) else { return }
                for name in names.sorted() {
                    let file = "\(root)/\(name)/SKILL.md"
                    guard FileManager.default.fileExists(atPath: file) else { continue }
                    let label = prefix + (frontmatter(file, key: "name") ?? name)
                    guard seen.insert(label).inserted else { continue }
                    rows.append(Row(name: label, detail: frontmatter(file, key: "description") ?? "", note: source, state: "on"))
                }
            }
            add("\(project)/.agents/skills", "project")
            add("\(project)/.codex/skills", "project")
            add("\((codex as NSString).deletingLastPathComponent)/.agents/skills", "user")
            add("\(codex)/skills", "user")
            add("\(codex)/skills/.system", "system")
            for plugin in codexPlugins(root: codex, project: project) where plugin.enabled && !plugin.path.isEmpty {
                add(plugin.path + "/skills", "plugin " + plugin.name, prefix: plugin.name + ":")
            }
            return Overview(title: "Skills", summary: "\(rows.count) skills found locally. Use $ to mention a skill.", rows: rows, command: "/skills", kind: "skills")
        case "hooks":
            let rows = [("\(codex)/hooks.json", "user"), ("\(project)/.codex/hooks.json", "project")].flatMap { hooks(in: json($0.0) ?? [:], source: $0.1) }
            return Overview(title: "Hooks", summary: hookCount(rows), rows: rows, command: "/hooks", kind: "hooks")
        case "permissions":
            let config = tomlTopLevel(in: "\(codex)/config.toml")
            var rows: [Row] = []
            rows.append(Row(name: "approval policy", detail: config["approval_policy"] ?? "default", note: "config.toml", state: "on"))
            rows.append(Row(name: "sandbox", detail: config["sandbox_mode"] ?? "default", note: "config.toml", state: "on"))
            for (path, table) in tomlTables(prefix: "projects.", in: "\(codex)/config.toml") where path == project {
                rows.append(Row(name: "project trust", detail: table["trust_level"] ?? "", note: "config.toml", state: "on"))
            }
            return Overview(title: "Approvals and sandbox", summary: "Use the permission control in the composer to change this session’s approval policy and sandbox.",
                            rows: rows, command: "/permissions", kind: "permissions")
        case "commands":
            var rows: [Row] = []
            if let names = try? FileManager.default.contentsOfDirectory(atPath: "\(codex)/prompts") {
                for name in names.sorted() where name.hasSuffix(".md") {
                    rows.append(Row(name: "/prompts:" + name.dropLast(3), detail: frontmatter("\(codex)/prompts/\(name)", key: "description") ?? "", note: "user", state: "on"))
                }
            }
            return Overview(title: "Custom prompts", summary: "\(rows.count) in ~/.codex/prompts.", rows: rows, command: "/prompts", kind: "commands")
        case "plugins", "plugin":
            let rows = codexPlugins(root: codex, project: project).map {
                Row(name: $0.name, detail: $0.marketplace, note: $0.scope, state: $0.enabled ? "on" : "off")
            }
            return Overview(title: "Plugins", summary: "\(rows.count) configured locally. Open /plugins in Codex to manage installations.",
                            rows: rows, command: "/plugins", kind: "plugins")
        case "agents":
            var rows: [Row] = []
            for (path, scope) in [("\(project)/.codex/agents", "project"), ("\(codex)/agents", "user")] {
                for file in ((try? FileManager.default.contentsOfDirectory(atPath: path)) ?? []).sorted() where file.hasSuffix(".toml") {
                    let config = tomlTopLevel(in: path + "/" + file)
                    rows.append(Row(name: config["name"] ?? String(file.dropLast(5)), detail: config["description"] ?? "", note: scope, state: "on"))
                }
            }
            return Overview(title: "Agents", summary: "Custom agent definitions for this project.", rows: rows, command: "/agent", kind: "agents")
        default:
            return nil
        }
    }

    /// The servers in the answer of `codex mcp list --json`, which can begin with a warning.
    public static func codexServers(in output: String) -> [[String: Any]]? {
        let lines = output.split(separator: "\n", omittingEmptySubsequences: false)
        guard let start = lines.firstIndex(where: { ["[", "[]"].contains($0.trimmingCharacters(in: .whitespaces)) || $0.hasPrefix("[{") }) else { return nil }
        return try? JSONSerialization.jsonObject(with: Data(lines[start...].joined(separator: "\n").utf8)) as? [[String: Any]]
    }

    private static func codexPlugins(root: String, project: String) -> [Plugin] {
        var plugins = [String: Plugin]()
        for (file, scope) in [(root + "/config.toml", "user"), (project + "/.codex/config.toml", "project")] {
            for (id, table) in tomlTables(prefix: "plugins.", in: file) {
                let parts = id.split(separator: "@").map(String.init)
                guard parts.count == 2, parts.allSatisfy({ validName($0) && $0 != "." && $0 != ".." }) else { continue }
                let folder = "\(root)/plugins/cache/\(parts[1])/\(parts[0])"
                let versions = (try? FileManager.default.contentsOfDirectory(atPath: folder)) ?? []
                let version = versions.filter { !$0.hasPrefix(".") }.max { $0.localizedStandardCompare($1) == .orderedAscending }
                plugins[id] = Plugin(name: parts[0], marketplace: parts[1], version: version ?? "", scope: scope,
                                     path: version.map { folder + "/" + $0 } ?? "", enabled: table["enabled"] != "false")
            }
        }
        return plugins.keys.sorted().compactMap { plugins[$0] }
    }

    /// Tables `[<prefix><name>]` in a TOML file, each as flat string values. Enough for Codex's config:
    /// quoted strings, numbers, booleans and arrays of strings; nothing nested.
    private static func tomlTables(prefix: String, in path: String) -> [(String, [String: String])] {
        guard let data = FileManager.default.contents(atPath: path), let text = String(data: data, encoding: .utf8) else { return [] }
        var result: [(String, [String: String])] = []
        var current: (String, [String: String])?
        for raw in text.split(separator: "\n", omittingEmptySubsequences: false) {
            let line = raw.trimmingCharacters(in: .whitespaces)
            if line.hasPrefix("[") {
                if let current { result.append(current) }
                let header = line.trimmingCharacters(in: CharacterSet(charactersIn: "[]"))
                if header.hasPrefix(prefix) {
                    var name = String(header.dropFirst(prefix.count))
                    if name.hasPrefix("\"") && name.hasSuffix("\"") && name.count >= 2 { name = String(name.dropFirst().dropLast()) }
                    current = (name, [:])
                } else {
                    current = nil
                }
                continue
            }
            guard current != nil, let equals = line.firstIndex(of: "=") else { continue }
            let key = line[..<equals].trimmingCharacters(in: .whitespaces)
            current?.1[key] = tomlValue(String(line[line.index(after: equals)...]))
        }
        if let current { result.append(current) }
        return result
    }

    /// Keys before the first table header.
    private static func tomlTopLevel(in path: String) -> [String: String] {
        guard let data = FileManager.default.contents(atPath: path), let text = String(data: data, encoding: .utf8) else { return [:] }
        var values: [String: String] = [:]
        for raw in text.split(separator: "\n") {
            let line = raw.trimmingCharacters(in: .whitespaces)
            if line.hasPrefix("[") { break }
            guard let equals = line.firstIndex(of: "="), !line.hasPrefix("#") else { continue }
            values[line[..<equals].trimmingCharacters(in: .whitespaces)] = tomlValue(String(line[line.index(after: equals)...]))
        }
        return values
    }

    private static func tomlValue(_ raw: String) -> String {
        var value = raw.trimmingCharacters(in: .whitespaces)
        if let hash = value.range(of: " #") { value = String(value[..<hash.lowerBound]).trimmingCharacters(in: .whitespaces) }
        if value.hasPrefix("[") && value.hasSuffix("]") {
            return value.dropFirst().dropLast().split(separator: ",").map { tomlValue(String($0)) }.joined(separator: " ")
        }
        if value.hasPrefix("\"") && value.hasSuffix("\"") && value.count >= 2 { return String(value.dropFirst().dropLast()) }
        return value
    }

    // MARK: Actions, through the agent's own command line

    /// `claude <arguments>` or `codex <arguments>`, run with the login shell's PATH. Returns success and the output.
    /// Runs the agent's CLI. `pty` gives it a terminal, for commands that refuse to run without
    /// one, such as `claude mcp login`, which opens the browser and waits for the callback.
    public static func run(_ arguments: [String], tool: String = "claude", timeout: TimeInterval = 180, pty: Bool = false, project: String? = nil) async -> (ok: Bool, output: String) {
        await withCheckedContinuation { continuation in
            DispatchQueue.global(qos: .userInitiated).async {
                guard let process = process(arguments, tool: tool, pty: pty, project: project) else { continuation.resume(returning: (false, "Unknown provider")); return }
                let result = ChildProcess.run(process, timeout: timeout, mergingErrors: true)
                // Errors are merged into the output; what is left says why it never ran or timed out.
                let text = String(decoding: result.out + result.err, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
                continuation.resume(returning: (result.status == 0, text))
            }
        }
    }

    private static func process(_ arguments: [String], tool: String, pty: Bool, project: String?, path: String? = nil) -> Process? {
        guard ["claude", "codex", "gemini"].contains(tool) else { return nil }
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/bin/zsh")
        if let project { process.currentDirectoryURL = URL(fileURLWithPath: project, isDirectory: true) }
        process.arguments = ["-lc", pty ? "exec /usr/bin/script -q /dev/null \(tool) \"$@\"" : "exec \(tool) \"$@\"", tool] + arguments
        var environment = ProcessInfo.processInfo.environment
        environment["CI"] = "1"
        environment["PATH"] = path ?? ShellPath.current
        process.environment = environment
        process.standardInput = FileHandle.nullDevice
        return process
    }

    /// Runs a command that takes as long as the user does, like a sign-in in the browser, in a
    /// terminal of its own. `said` gets all it has printed so far each time there is more, `done`
    /// how it ended; both on a queue of their own. nil when it can't start.
    public static func start(_ arguments: [String], tool: String, project: String?, path: String? = nil, said: @escaping @Sendable (String) -> Void,
                             done: @escaping @Sendable (Bool, String) -> Void) -> Process? {
        guard let process = process(arguments, tool: tool, pty: true, project: project, path: path) else { return nil }
        let pipe = Pipe(), queue = DispatchQueue(label: "omux.agent-command")
        var output = Data()
        process.standardOutput = pipe
        process.standardError = pipe
        func read(_ more: Data) { output.append(more); said(plain(String(decoding: output, as: UTF8.self))) }
        pipe.fileHandleForReading.readabilityHandler = { handle in
            let more = handle.availableData
            if more.isEmpty { handle.readabilityHandler = nil } else { queue.async { read(more) } }
        }
        process.terminationHandler = { process in
            // What it said last is still on its way.
            queue.asyncAfter(deadline: .now() + 0.2) {
                pipe.fileHandleForReading.readabilityHandler = nil
                done(process.terminationStatus == 0, plain(String(decoding: output, as: UTF8.self)))
            }
        }
        do { try process.run() } catch { return nil }
        return process
    }

    /// What a command wrote on its terminal, without colours. A link stays as its address.
    static func plain(_ text: String) -> String {
        text.replacingOccurrences(of: "\u{1b}\\]8;[^;]*;[^\u{07}\u{1b}]*(\u{07}|\u{1b}\\\\)", with: "", options: .regularExpression)
            .replacingOccurrences(of: "\u{1b}(\\[[0-9;?]*[ -/]*[@-~]|\\][^\u{07}\u{1b}]*(\u{07}|\u{1b}\\\\)|[@-_])", with: "", options: .regularExpression)
            .replacingOccurrences(of: "\\^D|\u{04}|\u{08}|\r", with: "", options: .regularExpression)
    }

    /// The page a sign-in waits at, out of what the command printed: a whole line of its own.
    public static func signInPage(in output: String) -> URL? {
        output.split(separator: "\n", omittingEmptySubsequences: false).dropLast().lazy.map { $0.trimmingCharacters(in: .whitespaces) }
            .first { $0.hasPrefix("http://") || $0.hasPrefix("https://") }.flatMap { $0.contains(" ") ? nil : URL(string: $0) }
    }

    /// Why a sign-in didn't work, from the command's last words.
    public static func signInProblem(in output: String, server: String) -> String {
        let lines = output.split(separator: "\n").map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
        guard var why = lines.last else { return "It stopped without a reason." }
        if let found = why.range(of: "Couldn't complete authentication for \"\(server)\": ") { why = String(why[found.upperBound...]) }
        why = why.replacingOccurrences(of: "SDK auth failed: ", with: "")
        if why.contains("ECONNREFUSED") { why = "Nothing answers at the server’s address." }
        if why.contains("access_denied") { why = "Access wasn’t allowed on the sign-in page." }
        return why.count > 220 ? String(why.prefix(220)) + "…" : why
    }

    public static func validName(_ name: String) -> Bool {
        name.range(of: #"^[\p{L}\p{Nd}_][\p{L}\p{M}\p{Nd}_.-]{0,63}\z"#, options: .regularExpression) != nil
    }

    /// Parse a single command into literal arguments. Handle quoting and escaping
    /// without invoking a shell, expanding variables or evaluating substitutions.
    public static func mcpCommand(_ text: String) -> [String]? {
        var words = [String](), word = ""
        var quote: Unicode.Scalar?
        var escaped = false, started = false
        for c in text.unicodeScalars {
            guard c == "\t" || (!CharacterSet.controlCharacters.contains(c) && !CharacterSet.newlines.contains(c)) else { return nil }
            if escaped {
                if quote == "\"", c != "\"", c != "\\", c != "$", c != "`" { word.append("\\") }
                word.unicodeScalars.append(c)
                escaped = false
            } else if c == "\\", quote != "'" {
                escaped = true
                started = true
            } else if let delimiter = quote {
                if c == delimiter { quote = nil } else { word.unicodeScalars.append(c) }
            } else if c == "'" || c == "\"" {
                quote = c
                started = true
            } else if c == " " || c == "\t" {
                if started { words.append(word); word = ""; started = false }
            } else {
                word.unicodeScalars.append(c)
                started = true
            }
        }
        guard quote == nil, !escaped else { return nil }
        if started { words.append(word) }
        // Confirm only literal arguments. Claude can expand variable references
        // in MCP definitions after the CLI has stored them.
        guard let executable = words.first, !executable.isEmpty, executable.unicodeScalars.first != "-",
              !words.contains(where: { $0.range(of: "${", options: .literal) != nil }) else { return nil }
        return words
    }

    /// The native confirmation uses the same argument boundaries as the CLI.
    public static func mcpCommandPreview(_ words: [String]) -> String {
        words.map { word in
            word.range(of: #"^[a-zA-Z0-9_./:@%+=,-]+\z"#, options: .regularExpression) != nil ? word : Git.quote(word)
        }.joined(separator: " ")
    }

    /// Adds or removes a permission rule in a settings file, keeping everything else in it.
    public static func editPermission(kind: String, rule: String, file: String, add: Bool) -> String? {
        guard ["allow", "deny", "ask"].contains(kind), !rule.isEmpty, rule.count <= 500, !rule.contains("\n") else { return "Invalid rule" }
        var settings: [String: Any] = [:]
        if FileManager.default.fileExists(atPath: file) {
            // A file that exists but doesn't parse is left alone rather than replaced.
            guard let parsed = json(file) else { return "\((file as NSString).lastPathComponent) isn't valid JSON, so it wasn't changed" }
            settings = parsed
        }
        var permissions = settings["permissions"] as? [String: Any] ?? [:]
        var rules = permissions[kind] as? [String] ?? []
        if add { if !rules.contains(rule) { rules.append(rule) } } else { rules.removeAll { $0 == rule } }
        permissions[kind] = rules
        settings["permissions"] = permissions
        do {
            let data = try JSONSerialization.data(withJSONObject: settings, options: [.prettyPrinted, .sortedKeys])
            try FileManager.default.createDirectory(atPath: (file as NSString).deletingLastPathComponent, withIntermediateDirectories: true)
            try data.write(to: URL(fileURLWithPath: file), options: .atomic)
            return nil
        } catch {
            return error.localizedDescription
        }
    }

    /// Whether a path is one of the settings files the permissions overview reads.
    public static func isSettingsFile(_ path: String, project: String) -> Bool {
        settingsFiles(project: project).contains { $0.path == path }
    }

    public static func settingsFile(scope: String, project: String) -> String {
        switch scope {
        case "project": return "\(project)/.claude/settings.json"
        case "local": return "\(project)/.claude/settings.local.json"
        default: return "\(home)/.claude/settings.json"
        }
    }

    // MARK: Plugins

    public struct Plugin {
        public var name: String
        public var marketplace: String
        public var version: String
        public var scope: String
        public var path: String
        public var enabled: Bool
    }

    public static func installedPlugins(project: String, registry path: String? = nil) -> [Plugin] {
        let file = path ?? "\(home)/.claude/plugins/installed_plugins.json"
        let registry = json(file)?["plugins"] as? [String: Any] ?? [:]
        let user = ((file as NSString).deletingLastPathComponent as NSString).deletingLastPathComponent
        let folder = ((project as NSString).expandingTildeInPath as NSString).standardizingPath
        var enabled = [String: Bool]()
        for path in ["\(user)/settings.json", "\(folder)/.claude/settings.json", "\(folder)/.claude/settings.local.json"] {
            let values = json(path)?["enabledPlugins"] as? [String: Any] ?? [:]
            enabled.merge(values.compactMapValues { $0 as? Bool }) { _, new in new }
        }
        var result: [Plugin] = []
        for (key, value) in registry.sorted(by: { $0.key < $1.key }) {
            let entries = (value as? [[String: Any]]) ?? (value as? [String: Any]).map { [$0] } ?? []
            for entry in entries {
                let scope = entry["scope"] as? String ?? "user"
                if scope == "project" || scope == "local" {
                    guard let owner = entry["projectPath"] as? String, folder == owner || folder.hasPrefix(owner + "/") else { continue }
                }
                let parts = key.split(separator: "@", maxSplits: 1).map(String.init)
                result.append(Plugin(name: parts.first ?? key, marketplace: parts.count > 1 ? parts[1] : "",
                                     version: entry["version"] as? String ?? "", scope: scope,
                                     path: entry["installPath"] as? String ?? "", enabled: enabled[key] ?? true))
            }
        }
        return result
    }

    public static func plugins(project: String) -> Overview {
        let list = installedPlugins(project: project)
        let rows = list.map { plugin in
            Row(name: plugin.name, detail: plugin.marketplace, note: [plugin.version, plugin.scope].filter { !$0.isEmpty }.joined(separator: " · "),
                state: plugin.enabled ? "on" : "off",
                actions: [plugin.enabled ? "disable" : "enable", "uninstall"],
                arg: "\(plugin.name)@\(plugin.marketplace)|\(plugin.scope)")
        }
        return Overview(title: "Plugins", summary: "\(list.filter(\.enabled).count) enabled of \(list.count) installed.", rows: rows, command: "/plugins")
    }

    // MARK: Skills, agents, commands

    /// A value from the lines at the top of a skill, an agent or a command, on one line or written
    /// over several.
    static func frontmatter(_ path: String, key: String) -> String? {
        guard let data = FileManager.default.contents(atPath: path) else { return nil }
        let lines = String(decoding: data.prefix(64 * 1024), as: UTF8.self).split(omittingEmptySubsequences: false, whereSeparator: \.isNewline)
        guard lines.first?.hasPrefix("---") == true else { return nil }
        var value: [String]?
        for line in lines.dropFirst() {
            if line.hasPrefix("---") { break }
            if value != nil {
                // It goes on for as long as the lines are set in.
                guard line.isEmpty || line.first?.isWhitespace == true else { break }
                value?.append(line.trimmingCharacters(in: .whitespaces))
            } else if line.hasPrefix(key + ":") {
                value = [line.dropFirst(key.count + 1).trimmingCharacters(in: .whitespaces)]
            }
        }
        guard var parts = value else { return nil }
        // "description: >-" and "|": the text begins on the next line.
        if parts[0].wholeMatch(of: #/[>|][+-]?\d*/#) != nil { parts.removeFirst() }
        var text = parts.filter { !$0.isEmpty }.joined(separator: " ")
        for quote in ["\"", "'"] where text.count >= 2 && text.hasPrefix(quote) && text.hasSuffix(quote) {
            text = String(text.dropFirst().dropLast()).replacingOccurrences(of: quote == "'" ? "''" : "\\\"", with: quote)
            break
        }
        return text.count > 160 ? String(text.prefix(160)) + "…" : text
    }

    public static func skills(project: String) -> Overview {
        var rows: [Row] = []
        // Switched in /skills, by name.
        var switched: [String: String] = [:]
        for file in settingsFiles(project: project) {
            switched.merge((json(file.path)?["skillOverrides"] as? [String: Any] ?? [:]).compactMapValues { $0 as? String }) { _, new in new }
        }
        func add(root: String, source: String, prefix: String = "") {
            guard let names = try? FileManager.default.contentsOfDirectory(atPath: root) else { return }
            for name in names.sorted() {
                let file = "\(root)/\(name)/SKILL.md"
                guard FileManager.default.fileExists(atPath: file) else { continue }
                var row = Row(name: prefix + name, detail: frontmatter(file, key: "description") ?? "", note: source, state: "on")
                if switched[row.name] == "off" {
                    row.state = "off"
                    row.status = "Off"
                } else if frontmatter(file, key: "user-invocable") == "false" {
                    row.status = "Only the agent uses it"
                } else if switched[row.name] == "user-invocable-only" || frontmatter(file, key: "disable-model-invocation") == "true" {
                    row.status = "Only you start it"
                }
                rows.append(row)
            }
        }
        add(root: "\(home)/.claude/skills", source: "user")
        add(root: "\(project)/.claude/skills", source: "project")
        for plugin in installedPlugins(project: project) where plugin.enabled && !plugin.path.isEmpty {
            add(root: "\(plugin.path)/skills", source: "plugin " + plugin.name, prefix: plugin.name + ":")
        }
        return Overview(title: "Skills", summary: "\(rows.filter { $0.state == "on" }.count) available. Start one with /name.", rows: rows, command: "/skills")
    }

    public static func agents(project: String) -> Overview {
        var rows: [Row] = []
        func add(root: String, source: String, prefix: String = "") {
            guard let names = try? FileManager.default.contentsOfDirectory(atPath: root) else { return }
            for name in names.sorted() where name.hasSuffix(".md") {
                let file = "\(root)/\(name)"
                rows.append(Row(name: prefix + (frontmatter(file, key: "name") ?? String(name.dropLast(3))),
                                detail: frontmatter(file, key: "description") ?? "", note: source, state: "on"))
            }
        }
        add(root: "\(home)/.claude/agents", source: "user")
        add(root: "\(project)/.claude/agents", source: "project")
        for plugin in installedPlugins(project: project) where plugin.enabled && !plugin.path.isEmpty {
            add(root: "\(plugin.path)/agents", source: "plugin " + plugin.name, prefix: plugin.name + ":")
        }
        return Overview(title: "Agents", summary: rows.isEmpty ? "No custom agents. Built-in ones such as general-purpose and Explore are always available." : "\(rows.count) custom, plus the built-in ones.",
                        rows: rows, command: "")
    }

    public static func commands(project: String) -> Overview {
        var rows: [Row] = []
        func add(root: String, source: String, prefix: String = "") {
            guard let enumerator = FileManager.default.enumerator(atPath: root) else { return }
            for case let path as String in enumerator where path.hasSuffix(".md") {
                let name = String(path.dropLast(3)).replacingOccurrences(of: "/", with: ":")
                rows.append(Row(name: "/" + prefix + name, detail: frontmatter("\(root)/\(path)", key: "description") ?? "", note: source, state: "on"))
            }
        }
        add(root: "\(home)/.claude/commands", source: "user")
        add(root: "\(project)/.claude/commands", source: "project")
        for plugin in installedPlugins(project: project) where plugin.enabled && !plugin.path.isEmpty {
            add(root: "\(plugin.path)/commands", source: "plugin " + plugin.name, prefix: plugin.name + ":")
        }
        return Overview(title: "Custom commands", summary: "\(rows.count) defined.", rows: rows.sorted { $0.name < $1.name }, command: "/help")
    }

    // MARK: Hooks and permissions

    private static func settingsFiles(project: String) -> [(path: String, source: String)] {
        [("\(home)/.claude/settings.json", "user"), ("\(home)/.claude/settings.local.json", "user local"),
         ("\(project)/.claude/settings.json", "project"), ("\(project)/.claude/settings.local.json", "project local")]
    }

    public static func hooks(project: String) -> Overview {
        let files = settingsFiles(project: project).map { (json($0.path) ?? [:], $0.source) }
        let off = files.last { $0.0["disableAllHooks"] != nil }?.0["disableAllHooks"] as? Bool == true
        var rows = files.flatMap { hooks(in: $0.0, source: $0.1) }
        for plugin in installedPlugins(project: project) where plugin.enabled && !plugin.path.isEmpty {
            rows += hooks(in: json("\(plugin.path)/hooks/hooks.json") ?? [:], source: "plugin " + plugin.name)
            // Written into the plugin's own file, or in another one it names.
            switch json("\(plugin.path)/.claude-plugin/plugin.json")?["hooks"] {
            case let hooks as [String: Any]: rows += self.hooks(in: hooks["hooks"] == nil ? ["hooks": hooks] : hooks, source: "plugin " + plugin.name)
            case let file as String where !file.hasSuffix("hooks/hooks.json"):
                rows += self.hooks(in: json((plugin.path as NSString).appendingPathComponent(file)) ?? [:], source: "plugin " + plugin.name)
            default: break
            }
        }
        if off { for index in rows.indices { rows[index].state = "off" } }
        return Overview(title: "Hooks", summary: off ? "Switched off in the settings (disableAllHooks)." : hookCount(rows), rows: rows, command: "/hooks")
    }

    public static func hookCount(_ rows: [Row]) -> String {
        guard !rows.isEmpty else { return "" }
        let events = Set(rows.map { $0.name.split(separator: " ").first ?? "" }).count
        return "\(rows.count) hook\(rows.count == 1 ? "" : "s") on \(events) event\(events == 1 ? "" : "s")"
    }

    /// The hooks of a settings file, each with what it runs, asks or calls.
    static func hooks(in settings: [String: Any], source: String) -> [Row] {
        (settings["hooks"] as? [String: Any] ?? [:]).sorted { $0.key < $1.key }.flatMap { event, groups in
            (groups as? [[String: Any]] ?? []).flatMap { group in
                let matcher = group["matcher"] as? String ?? ""
                return (group["hooks"] as? [[String: Any]] ?? []).map { hook -> Row in
                    let words: String
                    switch hook["type"] as? String {
                    case "prompt": words = "Asks: " + (hook["prompt"] as? String ?? "")
                    case "agent": words = "Agent: " + (hook["prompt"] as? String ?? "")
                    case "http": words = "Calls " + safe(hook["url"] as? String ?? "")
                    case "mcp_tool": words = "Uses \(hook["tool"] as? String ?? "a tool") from \(hook["server"] as? String ?? "a server")"
                    default: words = safe(([hook["command"] as? String ?? hook["type"] as? String ?? ""] + (hook["args"] as? [String] ?? [])).joined(separator: " "))
                    }
                    let line = words.replacingOccurrences(of: "\n", with: " ")
                    return Row(name: event + (matcher.isEmpty || matcher == "*" ? "" : " · " + matcher), detail: line.count > 140 ? String(line.prefix(140)) + "…" : line,
                               note: source, state: "on")
                }
            }
        }
    }

    /// How Claude Code asks in a project, by its own settings: "auto", "acceptEdits"… The last file counts.
    public static func defaultMode(project: String) -> String? {
        settingsFiles(project: project).compactMap { (json($0.path)?["permissions"] as? [String: Any])?["defaultMode"] as? String }.last
    }

    public static func permissions(project: String) -> Overview {
        var rows: [Row] = []
        var mode: String?
        for file in settingsFiles(project: project) {
            guard let permissions = json(file.path)?["permissions"] as? [String: Any] else { continue }
            if let m = permissions["defaultMode"] as? String { mode = m }
            for (kind, state) in [("allow", "on"), ("deny", "bad"), ("ask", "ask")] {
                for rule in permissions[kind] as? [String] ?? [] {
                    rows.append(Row(name: kind, detail: rule, note: file.source, state: state, actions: ["remove"], arg: file.path))
                }
            }
        }
        let config = json("\(home)/.claude.json") ?? [:]
        let projectConfig = (config["projects"] as? [String: Any])?[project] as? [String: Any] ?? [:]
        for rule in projectConfig["allowedTools"] as? [String] ?? [] {
            rows.append(Row(name: "allow", detail: rule, note: "project (local)", state: "on"))
        }
        let allow = rows.filter { $0.name == "allow" }.count
        let deny = rows.filter { $0.name == "deny" }.count
        return Overview(title: "Permissions", summary: "\(allow) allowed, \(deny) denied" + (mode.map { ", default mode \($0)" } ?? "") + ". Rules match tool names and patterns.",
                        rows: rows, command: "/permissions", form: "permission")
    }
}
