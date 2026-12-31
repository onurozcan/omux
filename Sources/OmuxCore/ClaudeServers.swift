import Foundation
#if canImport(Glibc)
import Glibc
#elseif canImport(Musl)
import Musl
#endif

// MARK: Claude Code's MCP servers

extension AgentConfig {
    /// How an MCP server is, and why when it isn't connected.
    public struct Health: Equatable, Sendable {
        public enum State: Sendable {
            case connected, signIn
            /// It turned down the token in its settings.
            case refused
            case failed
            /// Switched off for this project, or refused when Claude Code asked about it.
            case off
            /// Claude Code asks about it when a session starts.
            case waits
            /// Set up without an address.
            case unset
            /// It works, but not in this session, which started before it did.
            case apart
            case unknown
        }
        public var state: State
        /// Why it couldn't be reached, in a few words.
        public var reason: String
        public var target: String
        /// How many tools the session got from it.
        public var tools: Int?

        public init(_ state: State, reason: String = "", target: String = "", tools: Int? = nil) {
            self.state = state; self.reason = reason; self.target = target; self.tools = tools
        }

        public var words: String {
            switch state {
            case .connected: "Connected" + (tools.map { " · \($0) tool\($0 == 1 ? "" : "s")" } ?? "")
            case .signIn: "Needs sign-in"
            case .refused: "Token refused"
            case .failed: "Not connected" + (reason.isEmpty ? "" : ": " + reason)
            case .off: "Off"
            case .waits: "Waits for your OK"
            case .unset: "No address set"
            case .apart: "Not in this session yet"
            case .unknown: ""
            }
        }

        /// What to do about it, where the buttons don't say.
        public var advice: String {
            switch state {
            case .refused: "The server turns down the token it is set up with. Remove it and add it again with a new one."
            case .waits: "Claude Code asks about the servers in .mcp.json when a session starts."
            case .unset: "It is set up without an address."
            case .off: "Off in this project."
            case .apart: "It works, but this session started without it."
            case .failed: reason
            default: ""
            }
        }

        public var dot: String {
            switch state {
            case .connected: "on"
            case .signIn, .waits, .apart: "ask"
            case .refused, .failed: "bad"
            case .off, .unset: "off"
            case .unknown: ""
            }
        }

        /// What needs the user comes first.
        public var rank: Int {
            switch state {
            case .signIn, .waits, .apart: 0
            case .refused, .failed: 1
            case .connected, .unknown: 2
            case .off, .unset: 3
            }
        }
    }

    /// A server omux gives the session when it starts. Claude Code's own list doesn't know it.
    public struct SharedServer: Sendable {
        public static let arg = "omux-shared"
        public var name: String
        /// "HTTP" or "stdio". Where it is stays in the settings, for every agent.
        public var kind: String
        public var signsIn: Bool
        /// Whether the running session got it when it started; nil when that isn't known.
        public var joined: Bool?
        public var health: Health?
        public init(name: String, kind: String, signsIn: Bool, joined: Bool? = nil, health: Health? = nil) {
            self.name = name; self.kind = kind; self.signsIn = signsIn; self.joined = joined; self.health = health
        }
    }

    /// Claude Code's servers as they are set up. `health` is what `claude mcp list` said, nil before
    /// it was asked; `known` what the session itself knows, by the name of a server's tools.
    /// `running`: Claude Code is up in the session, so it can switch them while it runs.
    public static func mcp(project: String, health: [String: Health]? = nil, known: [String: Health] = [:], running: Bool = false,
                           shared: [SharedServer] = [], home: String? = nil) -> Overview {
        let home = home ?? NSHomeDirectory()
        let config = json("\(home)/.claude.json") ?? [:]
        let here = (config["projects"] as? [String: Any])?[project] as? [String: Any] ?? [:]
        let off = Set(here["disabledMcpServers"] as? [String] ?? [])
        // A project's own servers are asked about once. The answer stands in one of two places; what
        // someone wrote into the settings is not for `claude mcp reset-project-choices` to undo.
        func leftOut(_ settings: [String: Any]?) -> Set<String> { Set(settings?["disabledMcpjsonServers"] as? [String] ?? []) }
        let turnedDown = leftOut(here).union(leftOut(json("\(project)/.claude/settings.local.json")))
        let ruledOut = leftOut(json("\(home)/.claude/settings.json")).union(leftOut(json("\(project)/.claude/settings.json")))
        var rows: [(row: Row, health: Health)] = []
        // Without an answer there is only what the settings say.
        let checked = health?.isEmpty == false

        func add(_ name: String, _ server: [String: Any], place: String, arg: String) {
            let isRuledOut = arg == "project" && ruledOut.contains(name), refused = !isRuledOut && arg == "project" && turnedDown.contains(name)
            var now = health?[name] ?? (checked ? Health(.failed, reason: "Claude Code leaves it out here") : known[toolName(of: name)] ?? Health(.unknown))
            if refused || isRuledOut || off.contains(name) || server["disabled"] as? Bool == true { now = Health(.off) }
            now = inSession(now, known[toolName(of: name)], running: running)
            let ownToken = (server["headers"] as? [String: Any])?.keys.contains { $0.lowercased() == "authorization" } == true
            var shown = row(name, now, address: address(of: server), place: place, arg: arg, signsIn: server["url"] != nil && !ownToken, turnedDown: refused, running: running)
            if refused { shown.status = "Off: you said no" }
            if isRuledOut { (shown.status, shown.actions) = ("Off in the settings", ["remove"]) }
            rows.append((shown, now))
        }
        func servers(_ value: Any?) -> [(String, [String: Any])] {
            (value as? [String: Any] ?? [:]).sorted { $0.key < $1.key }.compactMap { name, server in (server as? [String: Any]).map { (name, $0) } }
        }
        for server in shared {
            let own = known[toolName(of: server.name)]
            var now = off.contains(server.name) ? Health(.off) : inSession(server.health ?? own ?? Health(.unknown), own, running: running)
            let isLate = running && server.joined == false && [.connected, .unknown, .apart].contains(now.state)
            if isLate { now = Health(.apart) }
            var shown = row(server.name, now, address: server.kind, place: "Shared", arg: SharedServer.arg, signsIn: server.signsIn, running: running)
            if isLate { shown.joinsAfterRestart() }
            if now.state == .unknown { shown.status = running ? "Not used yet" : "Joins when the session starts" }
            rows.append((shown, now))
        }
        for (name, server) in servers(config["mcpServers"]) { add(name, server, place: "All projects", arg: "user") }
        for (name, server) in servers(here["mcpServers"]) { add(name, server, place: "This project", arg: "local") }
        for (name, server) in servers(json("\(project)/.mcp.json")?["mcpServers"]) { add(name, server, place: ".mcp.json", arg: "project") }
        for plugin in installedPlugins(project: project, registry: "\(home)/.claude/plugins/installed_plugins.json") where plugin.enabled && !plugin.path.isEmpty {
            for file in ["\(plugin.path)/.mcp.json", "\(plugin.path)/mcp.json"] {
                // As Claude Code calls it in its list, in /mcp and in the settings.
                for (name, server) in servers(json(file)?["mcpServers"]) { add("plugin:\(plugin.name):\(name)", server, place: "Plugin", arg: "") }
            }
        }
        // The ones only Claude Code knows: claude.ai's connectors and its own.
        let configured = Set(rows.map(\.row.name))
        for (name, checked) in (health ?? [:]).sorted(by: { $0.key < $1.key }) where !configured.contains(name) {
            let now = inSession(checked, known[toolName(of: name)], running: running)
            let place = name.hasPrefix("claude.ai ") ? "claude.ai" : name.hasPrefix("plugin:") ? "Plugin" : "Claude Code"
            rows.append((row(name, now, address: safe(now.target), place: place, arg: "", signsIn: now.target.hasPrefix("http"), running: running), now))
        }
        let sorted = rows.enumerated().sorted { ($0.element.health.rank, $0.offset) < ($1.element.health.rank, $1.offset) }.map(\.element)
        return Overview(title: "MCP servers", summary: summary(sorted.map(\.health)), rows: sorted.map(\.row), command: "/mcp", form: "mcp", kind: "mcp",
                        empty: "None set up for this project.")
    }

    /// How a server is in this session, when `checked` is how a new one would find it.
    private static func inSession(_ checked: Health, _ own: Health?, running: Bool) -> Health {
        guard checked.state == .connected, let own else { return checked }
        if running, [.signIn, .refused, .failed].contains(own.state) { return Health(.apart, target: checked.target) }
        return Health(.connected, target: checked.target, tools: checked.tools ?? own.tools)
    }

    /// "4 connected · 2 need sign-in · 1 not connected", or how many there are before anyone asked.
    public static func summary(_ servers: [Health]) -> String {
        func count(_ states: Health.State...) -> Int { servers.filter { states.contains($0.state) }.count }
        let ask = count(.signIn), waits = count(.waits), failed = count(.refused, .failed), rest = count(.off, .unset), on = count(.connected), apart = count(.apart)
        guard on + ask + waits + failed + apart > 0 else { return servers.isEmpty ? "" : "\(servers.count) set up" }
        return [(on, "connected"), (ask, ask == 1 ? "needs sign-in" : "need sign-in"), (waits, waits == 1 ? "waits for your OK" : "wait for your OK"),
                (apart, "to reconnect"), (failed, "not connected"), (rest, "off")].filter { $0.0 > 0 }.map { "\($0.0) \($0.1)" }.joined(separator: " · ")
    }

    private static func row(_ name: String, _ now: Health, address: String, place: String, arg: String, signsIn: Bool, turnedDown: Bool = false, running: Bool) -> Row {
        // The first one is what helps now; the others stand behind it.
        var actions: [String] = switch now.state {
        case .connected: (running ? ["reconnect"] : []) + (signsIn ? ["logout"] : [])
        case .signIn: signsIn ? ["login"] : []
        case .refused, .failed: ["retry"]
        case .off: turnedDown ? ["reconsider"] : running ? ["enable"] : []
        case .waits: running ? ["restart"] : []
        case .apart: ["reconnect"]
        case .unset, .unknown: []
        }
        if running, [.connected, .signIn, .refused, .failed, .apart].contains(now.state) { actions.append("disable") }
        if ["user", "local", "project"].contains(arg) { actions.append("remove") }
        var row = Row(name: name, detail: address, note: place, state: now.dot, actions: actions, arg: arg)
        row.status = now.words
        row.advice = now.advice
        return row
    }

    // MARK: How they are

    /// Asks the CLI, which connects to every server the way a new session would. That takes some
    /// seconds, as it starts the ones that are commands. By the name Claude Code gives them.
    public static func mcpHealth(project: String? = nil) async -> [String: Health] {
        parseMCPHealth(await run(["mcp", "list"], timeout: 90, project: project).output)
    }

    /// `name: target - ✔ Connected`, `! Needs authentication`, `⏸ Pending approval`, `⊘ Disabled`,
    /// `✘ Failed to connect — reason`, `- Not configured` or `- Not checked`.
    public static func parseMCPHealth(_ output: String) -> [String: Health] {
        var health: [String: Health] = [:]
        let line = #/(.+?): (.*?) - (?:(✔|✓|!|⚠|⏸|⊘|✘|✗) (.*)|- (Not (?:configured|checked).*))/#
        for text in output.split(whereSeparator: \.isNewline) {
            guard let found = text.trimmingCharacters(in: .whitespaces).wholeMatch(of: line) else { continue }
            let target = String(found.2).replacingOccurrences(of: #" ?\((HTTP|SSE|stdio)\)$"#, with: "", options: .regularExpression)
            health[String(found.1)] = self.health(mark: found.3, String(found.4 ?? found.5 ?? ""), target: target)
        }
        return health
    }

    private static func health(mark: Substring?, _ words: String, target: String) -> Health {
        switch mark {
        case "✔", "✓": Health(.connected, target: target)
        case "!", "⚠": Health(.signIn, target: target)
        case "⏸": Health(.waits, target: target)
        case "⊘": Health(.off, target: target)
        case nil: Health(words.hasPrefix("Not configured") ? .unset : .unknown, target: target)
        default: failure(words.replacingOccurrences(of: #"^Failed to connect[ —–-]*"#, with: "", options: .regularExpression), target: target)
        }
    }

    /// Asks about one server alone, which is much quicker than all of them.
    public static func mcpHealth(of server: String, target: String, project: String) async -> Health? {
        parseMCPStatus(await run(["mcp", "get", server], timeout: 30, project: project).output, target: target)
    }

    /// "Status: ✘ Failed to connect", and why under "Issue:".
    public static func parseMCPStatus(_ output: String, target: String = "") -> Health? {
        let lines = output.split(whereSeparator: \.isNewline).map { $0.trimmingCharacters(in: .whitespaces) }
        guard let found = lines.lazy.compactMap({ $0.wholeMatch(of: #/Status: (?:(✔|✓|!|⚠|⏸|⊘|✘|✗) )?(.*)/#) }).first else { return nil }
        let issue = lines.first { $0.hasPrefix("Issue: ") }.map { String($0.dropFirst(7)) }
        return health(mark: found.1, issue ?? String(found.2), target: target)
    }

    /// Why a server isn't connected, in words short enough for its row.
    public static func failure(_ words: String, code: String = "", target: String = "") -> Health {
        if code == "AUTH_HEADER_REJECTED" || words.contains("Authorization header") || words.range(of: #"HTTP 40[13]"#, options: .regularExpression) != nil {
            return Health(.refused, reason: words, target: target)
        }
        let known = [("ECONNREFUSED", "nothing answers there"), ("error sending request for url", "nothing answers there"),
                     ("No such file or directory", "its command wasn’t found"),
                     ("ENOTFOUND", "its address doesn’t exist"), ("EAI_AGAIN", "its address wasn’t found"),
                     ("ETIMEDOUT", "it doesn’t answer"), ("timed out", "it doesn’t answer"), ("ENOENT", "its command wasn’t found"),
                     ("command not found", "its command wasn’t found"), ("Connection closed", "it stopped right away"), ("certificate", "its certificate isn’t valid")]
        var reason = known.first { words.localizedCaseInsensitiveContains($0.0) }?.1
        if reason == nil, let status = words.firstMatch(of: #/HTTP (\d{3})/#) { reason = "it answers with error \(status.1)" }
        let own = words.replacingOccurrences(of: #"^(MCP startup failed: |handshaking with MCP server failed: )+"#, with: "", options: .regularExpression)
            .trimmingCharacters(in: CharacterSet(charactersIn: " .—–-"))
        return Health(.failed, reason: reason ?? (own.count > 90 ? String(own.prefix(90)) + "…" : own), target: target)
    }

    /// The name a server has in its tools: "claude.ai Gmail" is `mcp__claude_ai_Gmail__…`.
    public static func toolName(of server: String) -> String {
        server.replacingOccurrences(of: "[^A-Za-z0-9_-]", with: "_", options: .regularExpression)
    }

    /// What a session knows about its servers, by the name of their tools, and since when. Its record
    /// says it with the messages, long before the CLI has asked them all again.
    public static func servers(inRecord url: URL) -> (known: [String: Health], at: Date?) {
        guard let file = try? FileHandle(forReadingFrom: url) else { return ([:], nil) }
        defer { try? file.close() }
        var tools: [String: Set<String>] = [:], failed: [String: Health] = [:], waiting = Set<String>(), at: Date?
        let mark = Array(#""deferred_tools_delta""#.utf8)
        /// It stands right at the start of its line, behind the ids.
        func isNews(_ line: UnsafeRawBufferPointer) -> Bool {
            guard line.count > mark.count, let start = line.baseAddress else { return false }
            return (0..<min(line.count - mark.count, 500)).contains { line[$0] == mark[0] && memcmp(start + $0, mark, mark.count) == 0 }
        }
        func take(_ line: Data) {
            guard line.withUnsafeBytes(isNews), let object = try? JSONSerialization.jsonObject(with: line) as? [String: Any], object["isSidechain"] as? Bool != true,
                  let news = object["attachment"] as? [String: Any], news["type"] as? String == "deferred_tools_delta" else { return }
            at = TranscriptParser.date(of: object) ?? at
            func each(_ key: String, _ body: (_ server: String, _ tool: String) -> Void) {
                for name in news[key] as? [String] ?? [] where name.hasPrefix("mcp__") {
                    let parts = name.dropFirst(5).components(separatedBy: "__")
                    if parts.count > 1 { body(parts[0], parts.dropFirst().joined(separator: "__")) }
                }
            }
            each("removedNames") { tools[$0]?.remove($1) }
            for key in ["addedNames", "readdedNames"] { each(key) { tools[$0, default: []].insert($1) } }
            waiting = Set((news["pendingMcpServers"] as? [String] ?? []).map(toolName))
            failed = [:]
            for server in news["failedMcpServers"] as? [[String: Any]] ?? [] {
                guard let name = server["name"] as? String else { continue }
                failed[toolName(of: name)] = failure(server["error"] as? String ?? "", code: server["errorCode"] as? String ?? "")
            }
        }
        var rest = Data()
        while let more = try? file.read(upToCount: 1 << 20), !more.isEmpty {
            more.withUnsafeBytes { bytes in
                var from = 0
                while from < bytes.count, let end = memchr(bytes.baseAddress! + from, 10, bytes.count - from) {
                    let line = UnsafeRawBufferPointer(rebasing: bytes[from..<(end - UnsafeMutableRawPointer(mutating: bytes.baseAddress!))])
                    if !rest.isEmpty { rest.append(contentsOf: line); take(rest); rest = Data() } else if isNews(line) { take(Data(line)) }
                    from += line.count + 1
                }
                rest.append(contentsOf: bytes[from...])
            }
        }
        var known = failed
        for (server, names) in tools where !names.isEmpty && failed[server] == nil {
            // Before the sign-in there is only the tool that starts it.
            let only = names.isSubset(of: ["authenticate", "complete_authentication"])
            known[server] = only ? Health(.signIn) : Health(.connected, tools: names.count)
        }
        for server in waiting where known[server] == nil { known[server] = Health(.unknown) }
        return (known, at)
    }

    // MARK: What it answers

    /// What Claude Code says to a command of /mcp about a server: how the server is after it.
    public static func health(fromAnswer answer: String) -> Health? {
        if answer.hasPrefix("Reconnected to ") { return Health(.connected) }
        if answer.contains("needs sign-in") { return Health(.signIn) }
        if answer.hasPrefix("Turned off ") { return Health(.off) }
        if answer.hasPrefix("Couldn't reconnect to ") || answer.hasPrefix("Couldn’t reconnect to ") {
            return failure(answer.range(of: ": ").map { String(answer[$0.upperBound...]) } ?? "")
        }
        if answer.hasSuffix(" not found") { return Health(.failed, reason: "this session doesn’t know it") }
        return nil
    }

    /// The answers of /mcp about a server that stand on a screen: at rest behind "⎿" under the
    /// command, and while Claude works at the right over the prompt.
    public static func answers(about server: String, on lines: [String]) -> [String] {
        lines.map { $0.trimmingCharacters(in: CharacterSet(charactersIn: " ⎿\u{a0}│")) }.filter {
            $0.contains(server) && $0 != server && !$0.hasPrefix("❯") && !$0.contains("/mcp re") && !$0.hasSuffix("…") && health(fromAnswer: $0) != nil
                || $0.hasPrefix("Turned on ") && $0.contains(server)
        }
    }

    /// The same from a record: what was added to it since it was `from` bytes long.
    public static func answers(about server: String, in url: URL, from: UInt64) -> [String] {
        guard let file = try? FileHandle(forReadingFrom: url) else { return [] }
        defer { try? file.close() }
        guard (try? file.seek(toOffset: from)) != nil, let news = try? file.readToEnd() else { return [] }
        return String(decoding: news, as: UTF8.self).split(separator: "\n").compactMap { line in
            guard line.contains("local-command-stdout"), let object = try? JSONSerialization.jsonObject(with: Data(line.utf8)) as? [String: Any] else { return nil }
            for case .commandOutput(let words) in TranscriptParser.events(of: object) where words.contains(server) { return words }
            return nil
        }
    }

    /// The address of a server set up for one folder only, as Claude Code has it.
    public static func localServer(_ name: String, project: String) -> String? {
        let projects = json(NSHomeDirectory() + "/.claude.json")?["projects"] as? [String: Any] ?? [:]
        let real = URL(fileURLWithPath: project).resolvingSymlinksInPath().path
        for path in [project, real, "/private" + project] {
            if let server = ((projects[path] as? [String: Any])?["mcpServers"] as? [String: Any])?[name] as? [String: Any] { return server["url"] as? String }
        }
        return nil
    }

    // MARK: Addresses

    /// Where a server is, for a list that can end up in a screenshot: its address without query and
    /// login, or its command without what looks like a key.
    static func address(of server: [String: Any]) -> String {
        if let url = server["url"] as? String { return safe(url) }
        return safe(([server["command"] as? String ?? ""] + (server["args"] as? [String] ?? [])).filter { !$0.isEmpty }.joined(separator: " "))
    }

    public static func safe(_ target: String) -> String {
        if target.hasPrefix("http"), !target.contains(" ") { return withoutKeys(target) }
        let secret = #/(?i).*(key|token|secret|password|auth|credential).*/#
        var hides = false
        return target.split(separator: " ").map { word -> String in
            if hides, !word.hasPrefix("-") { hides = false; return "•••" }
            hides = false
            if let scheme = word.range(of: "://") {
                // "--url=https://…" too.
                let start = word[..<scheme.lowerBound].lastIndex(of: "=").map(word.index(after:)) ?? word.startIndex
                return word[..<start] + withoutKeys(String(word[start...]))
            }
            if let sign = word.firstIndex(of: "="), word[..<sign].wholeMatch(of: secret) != nil { return word[...sign] + "•••" }
            if word.hasPrefix("-"), word.wholeMatch(of: secret) != nil { hides = true; return String(word) }
            return isKey(word, with: "_-") ? "•••" : String(word)
        }.joined(separator: " ")
    }

    /// Long, of letters and digits, and no path or name of a package.
    private static func isKey(_ word: Substring, with marks: String) -> Bool {
        word.count >= 24 && word.allSatisfy { $0.isLetter || $0.isNumber || marks.contains($0) } && word.contains(where: \.isNumber) && word.contains(where: \.isLetter)
    }

    /// An address without what lets someone in. A key stands in its query or before the server's
    /// name, and with some services in the path: https://mcp.example/s/NjQ3…/mcp.
    private static func withoutKeys(_ address: String) -> String {
        // One that can't be read isn't shown.
        guard var parts = URLComponents(string: address) else { return "•••" }
        (parts.query, parts.user, parts.password, parts.fragment) = (nil, nil, nil, nil)
        return (parts.string ?? "•••").split(separator: "/", omittingEmptySubsequences: false).enumerated()
            .map { $0 > 2 && isKey($1, with: "_-=~%.") ? "•••" : String($1) }.joined(separator: "/")
    }
}
