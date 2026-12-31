import AppKit
import OmuxCore

/// The MCP servers of each session's agent: how they are, and what their buttons do. The panel over
/// the message box, the list in the chat and the card of a sign-in all come from here.
@MainActor
final class AgentDesk: ObservableObject {
    static let shared = AgentDesk()
    typealias Health = AgentConfig.Health

    /// A sign-in that is under way, or didn't work out.
    struct SignIn: Equatable {
        enum Stage: Equatable {
            case opening
            /// It is up to the user now; with the page, to open it again.
            case waiting(URL?)
            /// Done: the session connects.
            case connecting
            /// claude.ai's own connectors are connected there.
            case elsewhere(URL)
            case failed(String)
        }
        let server: String
        let agent: SessionProvider
        var stage = Stage.opening
        fileprivate let attempt = UUID()

        var isOver: Bool { if case .failed = stage { true } else { false } }
    }

    /// By session, as far as they have been looked at.
    @Published private(set) var lists: [UUID: AgentConfig.Overview] = [:]
    @Published private(set) var signIns: [UUID: SignIn] = [:]
    /// Sessions whose agent is being asked how its servers are.
    @Published private(set) var checking: Set<UUID> = []
    /// What is being done to a server, in words.
    private var busy: [UUID: [String: String]] = [:]

    private weak var store: Store?
    /// What `claude mcp list` said last, by project. A session's own list and its panel ask together.
    private var checks: [String: Check] = [:]
    private var asking: [String: Task<Check, Never>] = [:]
    /// What Claude Code answered a session about a server, newer than the session's record.
    private var answers: [UUID: [String: (at: Date, health: Health)]] = [:]
    private var logins: [UUID: Process] = [:]
    private var codexLogins: [UUID: String] = [:]
    private var plain: [UUID: AgentConfig.Overview] = [:]

    private init() {
        NotificationCenter.default.addObserver(forName: NSApplication.willTerminateNotification, object: nil, queue: .main) { _ in
            MainActor.assumeIsolated { AgentDesk.shared.logins.values.forEach(AgentDesk.end) }
        }
    }

    // MARK: How they are

    private struct Check {
        var at = Date()
        var health: [String: Health]
        /// Of the servers omux gives its sessions, which Claude Code's own list leaves out.
        var shared: [String: Health]

        mutating func set(_ now: Health?, for server: String) {
            if let last = health[server] { health[server] = now.map { Health($0.state, reason: $0.reason, target: last.target) } }
            if shared[server] != nil { shared[server] = now }
        }
    }

    /// Reads a session's servers: from its files at once, and then from the agent itself, unless it
    /// was asked a moment ago. `fresh` asks again all the same.
    func look(_ id: UUID, fresh: Bool = false, in store: Store) async {
        self.store = store
        guard let tab = store.tab(id), let group = store.group(containing: id), !group.isRemote else { return }
        let agent = store.transcriptProvider(of: tab), project = store.configurationFolder(id)
        guard agent != .codex, agent != .gemini else {
            check(id, true)
            let found = await HarnessCatalog.load("mcp", project: project, provider: agent, tab: id)
            if let found { show(found, for: id) }
            if agent == .codex, let found, !found.rows.isEmpty, !CodexManager.shared.isConnected(id) {
                let said = await AgentConfig.run(["mcp", "list", "--json"], tool: "codex", timeout: 30, project: project)
                // It may have come up meanwhile, and knows more by itself then.
                if !CodexManager.shared.isConnected(id), let items = AgentConfig.codexServers(in: said.output) { show(HarnessCatalog.resting(found, items), for: id) }
            }
            check(id, false)
            return
        }
        let last = checks[project], age = last.map { Date().timeIntervalSince($0.at) } ?? .infinity, asks = fresh || age > 60
        if asks { check(id, true) }
        await draw(id, project, last.flatMap { age < 600 ? $0.health : nil })
        guard asks else { return }
        let health = await ask(project, SharedMCP.shared.granted(to: .claude, in: group))
        check(id, false)
        await draw(id, project, health)
    }

    private func check(_ id: UUID, _ now: Bool) {
        if now { checking.insert(id) } else { checking.remove(id) }
        redraw(id)
    }

    /// Together with whoever asks about the same project right now.
    private func ask(_ project: String, _ shared: [SharedMCPServer]) async -> [String: Health] {
        if let running = asking[project] { return await running.value.health }
        let task = Task {
            async let own = AgentConfig.mcpHealth(project: project), ours = Self.health(of: shared)
            return await Check(health: own, shared: ours)
        }
        asking[project] = task
        let check = await task.value
        asking[project] = nil
        checks[project] = check.health.isEmpty && check.shared.isEmpty ? nil : check
        return check.health
    }

    /// Asked about one by one, Claude Code knows omux's own servers too, once it has them in its settings.
    private static func health(of servers: [SharedMCPServer]) async -> [String: Health] {
        var known: [SharedMCPServer] = []
        for server in servers where server.tokenVariable.isEmpty { if await register(server) { known.append(server) } }
        return await withTaskGroup(of: (String, Health?).self) { group in
            for server in known {
                group.addTask { (server.identifier, await AgentConfig.mcpHealth(of: server.identifier, target: server.target, project: await folder.path)) }
            }
            return await group.reduce(into: [:]) { $0[$1.0] = $1.1 }
        }
    }

    private func draw(_ id: UUID, _ project: String, _ health: [String: Health]?) async {
        guard let store, let group = store.group(containing: id) else { return }
        let record = store.claudeTranscriptURL(for: id), started = ClaudeHooks.shared.existing(id)?.startedAt
        let given = SharedMCP.shared.given[id], check = checks[project]
        let shared = SharedMCP.shared.granted(to: .claude, in: group).map {
            AgentConfig.SharedServer(name: $0.identifier, kind: $0.kind,
                                     signsIn: $0.transport == .http && $0.tokenVariable.isEmpty, joined: given?.contains($0.identifier), health: check?.shared[$0.identifier])
        }
        let answers = (answers[id] ?? [:]).filter { started == nil || $0.value.at >= started! }, running = isRunning(id)
        let list = await Task.detached(priority: .userInitiated) {
            var (known, at) = record.map(AgentConfig.servers(inRecord:)) ?? ([:], nil)
            // From before this start, when other servers may have answered.
            if let started, at.map({ $0 < started }) != false { known = [:] }
            for (server, answer) in answers where at.map({ $0 < answer.at }) != false {
                known[AgentConfig.toolName(of: server)] = answer.health.state == .connected ? Health(.connected, tools: known[AgentConfig.toolName(of: server)]?.tools) : answer.health
            }
            return AgentConfig.mcp(project: project, health: health, known: known, running: running, shared: shared)
        }.value
        show(list, for: id)
    }

    /// With what is being done right now, in the panel and in every list of the session's chat.
    private func show(_ list: AgentConfig.Overview, for id: UUID) {
        plain[id] = list
        var list = list
        list.checking = checking.contains(id)
        for index in list.rows.indices {
            let name = list.rows[index].name
            guard let words = busy[id]?[name] ?? (signIns[id].flatMap { $0.server == name && !$0.isOver ? "Signing in…" : nil }) else { continue }
            (list.rows[index].state, list.rows[index].status, list.rows[index].actions) = ("busy", words, [])
        }
        if lists[id] != list { lists[id] = list }
        guard let model = TranscriptModels.shared.existing(id) else { return }
        for block in model.blocks where block.info?.kind == "mcp" {
            var shown = list
            shown.opensForm = block.info?.opensForm == true
            if block.info != shown { model.update(info: block.id, with: shown) }
        }
    }

    private func redraw(_ id: UUID) { if let list = plain[id] { show(list, for: id) } }

    private func set(_ words: String?, _ server: String, _ id: UUID) {
        busy[id, default: [:]][server] = words
        redraw(id)
    }

    /// Claude Code is up in the session and takes commands.
    private func isRunning(_ id: UUID) -> Bool {
        guard let store, let rt = store.runtime[id], rt.provider == .claude, !rt.exited, rt.statusState != nil else { return false }
        return !store.agentIsGone(id)
    }

    /// The session's agent is there, whichever it is.
    private func isUp(_ id: UUID, _ agent: SessionProvider) -> Bool { agent == .codex ? CodexManager.shared.isConnected(id) : isRunning(id) }

    /// Something is asked in the terminal: what is typed now would answer that.
    private func waitsForAnswer(_ id: UUID) -> Bool {
        store?.runtime[id]?.statusState == .blocked || store?.inputDialogOpen(id) == true
    }

    // MARK: What the buttons do

    /// Does what a row's button says, and says how it went.
    func perform(_ verb: String, _ row: AgentConfig.Row, in id: UUID, store: Store) async {
        self.store = store
        guard let tab = store.tab(id), let group = store.group(containing: id), !group.isRemote, busy[id]?[row.name] == nil else { return }
        let agent = store.transcriptProvider(of: tab), project = store.configurationFolder(id), server = row.name
        let tool = agent == .codex ? "codex" : agent == .gemini ? "gemini" : "claude"
        switch verb {
        case "login":
            await signIn(server, row, in: id, agent: agent == .codex ? .codex : .claude, project: project)
        case "reconnect", "retry":
            if agent == .codex { await reloadCodex(server, in: id); return }
            guard isRunning(id) else { set("Trying…", server, id); await look(id, fresh: true, in: store); set(nil, server, id); return }
            await type("reconnect", server, saying: "Reconnecting…", in: id, project: project)
        case "enable" where agent == .codex, "disable" where agent == .codex:
            await switchCodex(server, on: verb == "enable", in: id)
        case "enable", "disable":
            await type(verb, server, saying: verb == "enable" ? "Turning on…" : "Turning off…", in: id, project: project)
        case "logout":
            set("Signing out…", server, id)
            let shared = row.arg == AgentConfig.SharedServer.arg
            if shared, let own = SharedMCP.shared.servers.first(where: { $0.identifier == server }) { _ = await Self.register(own) }
            let (ok, output) = await AgentConfig.run(["mcp", "logout", server], tool: tool, project: shared ? Self.folder.path : project)
            set(nil, server, id)
            guard ok else { tell("Couldn’t sign out of \(server): \(AgentConfig.signInProblem(in: output, server: server))", id); return }
            if agent == .codex { await reloadCodex(server, in: id); return }
            learn(Health(.signIn), server, id, project)
            // It holds on to the connection it has until it makes a new one.
            if isRunning(id), !waitsForAnswer(id) { await type("reconnect", server, saying: "Signing out…", in: id, project: project) }
            else { await draw(id, project, checks[project]?.health) }
            tell("Signed out of \(server).", id)
        case "remove":
            guard AgentConfig.validName(server), ["user", "local", "project"].contains(row.arg) else { return }
            set("Removing…", server, id)
            let (ok, output) = await AgentConfig.run(tool == "codex" ? ["mcp", "remove", server] : ["mcp", "remove", "-s", row.arg, server], tool: tool, project: project)
            set(nil, server, id)
            tell(ok ? "Removed \(server). Sessions that run keep it until they start again." : "Couldn’t remove \(server): " + Self.firstLine(output), id)
            checks[project]?.health[server] = nil
            await look(id, in: store)
        case "restart", "reconsider":
            guard store.runtime[id]?.statusState != .working, !waitsForAnswer(id) else {
                tell("\(agent.label) is still at work here. Try again when it’s done.", id); return
            }
            if verb == "reconsider" {
                let (ok, output) = await AgentConfig.run(["mcp", "reset-project-choices"], project: project)
                guard ok else { tell("Couldn’t ask again: " + Self.firstLine(output), id); return }
            }
            checks[project] = nil
            if isUp(id, agent) {
                store.restart(id)
                set("Starting again…", server, id)
                for _ in 0..<40 where !isUp(id, agent) { try? await Task.sleep(for: .milliseconds(500)) }
                if agent == .codex { await comesUp(server, in: id) }
                set(nil, server, id)
            }
            await look(id, fresh: true, in: store)
        default: break
        }
    }

    /// Turns a plugin of Claude Code on or off, or takes it away, and has the running session follow.
    func plugin(_ verb: String, _ row: AgentConfig.Row, in id: UUID, store: Store) async {
        self.store = store
        let parts = row.arg.split(separator: "|", maxSplits: 1).map(String.init), plugin = parts.first ?? ""
        let scope = parts.count > 1 && ["user", "local", "project"].contains(parts[1]) ? parts[1] : "user", project = store.configurationFolder(id)
        guard ["enable", "disable", "uninstall"].contains(verb), store.group(containing: id)?.isRemote == false,
              plugin.range(of: #"^[\w.-]+@[\w.-]+$"#, options: .regularExpression) != nil else { return }
        let (ok, output) = await AgentConfig.run(["plugin", verb, "-s", scope, plugin], project: project)
        guard ok else { tell("Couldn’t \(ToolVerb.label(verb).lowercased()) \(row.name): " + Self.firstLine(output), id); return }
        checks[project] = nil
        guard isRunning(id) else { return }
        // It reads its plugins when it starts, and when it is told to.
        if store.runtime[id]?.statusState != .working, !waitsForAnswer(id), await store.submit("/reload-plugins", to: id) { return }
        tell("This session follows after /reload-plugins, once Claude Code is done.", id)
    }

    /// Types a command of /mcp into the running session and takes in what Claude Code answers.
    @discardableResult
    private func type(_ verb: String, _ server: String, saying words: String, in id: UUID, project: String) async -> Health? {
        guard let store else { return nil }
        guard !waitsForAnswer(id) else { tell("Answer Claude Code first, then try again.", id); return nil }
        set(words, server, id)
        defer { set(nil, server, id) }
        let record = store.claudeTranscriptURL(for: id)
        let length = record.flatMap { try? FileManager.default.attributesOfItem(atPath: $0.path)[.size] as? UInt64 } ?? 0
        var before = AgentConfig.answers(about: server, on: store.screenLines(id, count: 60))
        guard await store.submit("/mcp \(verb) \(server)", to: id) else { tell("Couldn’t reach Claude Code. Nothing was changed.", id); return nil }
        var answer: String?, recorded = false
        let end = Date().addingTimeInterval(40)
        while answer == nil, Date() < end, isRunning(id) {
            try? await Task.sleep(for: .milliseconds(150))
            if let said = record.flatMap({ AgentConfig.answers(about: server, in: $0, from: length).last }) { answer = said; recorded = true; break }
            // While it works it only says it on the screen. One from before can stand there still.
            let now = AgentConfig.answers(about: server, on: store.screenLines(id, count: 60))
            if now.count > before.count { answer = now.last } else { before = now }
        }
        guard let answer else { tell("Claude Code didn’t say what became of \(server).", id); return nil }
        if !recorded { tell(answer, id) }
        let health = AgentConfig.health(fromAnswer: answer)
        if let health {
            learn(health, server, id, project)
            await draw(id, project, checks[project]?.health)
        } else {
            // Turned on: it connects now, and only the next look says how that went.
            answers[id]?[server] = nil
            Task { await look(id, fresh: true, in: store) }
        }
        return health
    }

    private func learn(_ health: Health, _ server: String, _ id: UUID, _ project: String) {
        answers[id, default: [:]][server] = (Date(), health)
        checks[project]?.set(health, for: server)
    }

    private func tell(_ words: String, _ id: UUID) { PromptDelivery.shared.flash(words, id, for: 6) }

    private static func firstLine(_ output: String) -> String {
        let line = output.split(separator: "\n").map { $0.trimmingCharacters(in: .whitespaces) }.first { !$0.isEmpty } ?? "it stopped without a reason."
        return line.count > 200 ? String(line.prefix(200)) + "…" : line
    }

    // MARK: Signing in

    /// The agent's own command opens the page and waits for it; the running session connects after it.
    private func signIn(_ server: String, _ row: AgentConfig.Row, in id: UUID, agent: SessionProvider, project: String) async {
        drop(id)
        let attempt = SignIn(server: server, agent: agent)
        signIns[id] = attempt
        redraw(id)
        if agent == .codex, CodexManager.shared.isConnected(id) { await signInToCodex(server, in: id, attempt); return }
        var folder = project
        if row.arg == AgentConfig.SharedServer.arg {
            guard let shared = SharedMCP.shared.servers.first(where: { $0.identifier == server }), await Self.register(shared) else {
                stage(.failed("omux couldn’t hand the server to Claude Code."), id, attempt); return
            }
            guard signIns[id]?.attempt == attempt.attempt else { return }
            folder = Self.folder.path
        }
        let process = AgentConfig.start(["mcp", "login", server], tool: agent.command, project: folder) { output in
            guard let page = AgentConfig.signInPage(in: output) else { return }
            Task { @MainActor in AgentDesk.shared.opened(page, id, attempt) }
        } done: { ok, output in
            Task { @MainActor in await AgentDesk.shared.ended(ok, output, id, attempt, project) }
        }
        if let process { logins[id] = process } else { stage(.failed("The \(agent.command) command couldn’t be started."), id, attempt) }
    }

    private func stage(_ stage: SignIn.Stage, _ id: UUID, _ attempt: SignIn) {
        guard signIns[id]?.attempt == attempt.attempt, signIns[id]?.stage != stage else { return }
        signIns[id]?.stage = stage
        redraw(id)
    }

    private func opened(_ page: URL, _ id: UUID, _ attempt: SignIn) {
        guard signIns[id]?.attempt == attempt.attempt, signIns[id]?.stage == .opening else { return }
        stage(.waiting(page), id, attempt)
    }

    private func ended(_ ok: Bool, _ output: String, _ id: UUID, _ attempt: SignIn, _ project: String) async {
        guard signIns[id]?.attempt == attempt.attempt else { return }
        logins[id] = nil
        guard ok else { stage(.failed(AgentConfig.signInProblem(in: output, server: attempt.server)), id, attempt); return }
        if attempt.server.hasPrefix("claude.ai ") {
            stage(.elsewhere(AgentConfig.signInPage(in: output) ?? URL(string: "https://claude.ai/customize/connectors")!), id, attempt)
            return
        }
        await connect(id, attempt, project)
    }

    /// The sign-in is there: the running session picks it up.
    private func connect(_ id: UUID, _ attempt: SignIn, _ project: String) async {
        guard let store else { return }
        let server = attempt.server
        guard attempt.agent == .claude, isRunning(id) else {
            finish(id, attempt)
            checks[project]?.set(nil, for: server)
            tell("Signed in to \(server). Sessions started from now on have it.", id)
            await look(id, fresh: true, in: store)
            return
        }
        if SharedMCP.shared.isLate(server, in: id) {
            finish(id, attempt)
            tell("Signed in to \(server). It joins when this session starts again.", id)
            await look(id, fresh: true, in: store)
            return
        }
        stage(.connecting, id, attempt)
        if waitsForAnswer(id) {
            // Behind what is asked now.
            PromptDelivery.shared.hold(.init(text: "/mcp reconnect \(server)"), for: id, in: store)
            finish(id, attempt)
            tell("Signed in to \(server). It joins once you’ve answered.", id)
            return
        }
        let health = await type("reconnect", server, saying: "Connecting…", in: id, project: project)
        guard signIns[id]?.attempt == attempt.attempt else { return }
        if let health, health.state != .connected {
            stage(.failed("Signed in, but the server still isn’t connected\(health.reason.isEmpty ? "." : ": " + health.reason)"), id, attempt)
        } else { finish(id, attempt) }
    }

    private func finish(_ id: UUID, _ attempt: SignIn) {
        guard signIns[id]?.attempt == attempt.attempt else { return }
        signIns[id] = nil
        redraw(id)
    }

    /// Puts the card away. A sign-in that was under way ends with it.
    func drop(_ id: UUID) {
        logins.removeValue(forKey: id).map(Self.end)
        codexLogins[id] = nil
        guard signIns[id] != nil else { return }
        signIns[id] = nil
        redraw(id)
    }

    /// Once more, or connected on claude.ai meanwhile.
    func again(_ id: UUID, in store: Store) async {
        guard let last = signIns[id] else { return }
        if case .elsewhere = last.stage { await connect(id, last, store.configurationFolder(id)); return }
        guard let row = plain[id]?.rows.first(where: { $0.name == last.server }) else { drop(id); return }
        await perform("login", row, in: id, store: store)
    }

    /// It runs in a terminal of its own: the command under it would go on waiting.
    private nonisolated static func end(_ process: Process) {
        guard process.isRunning else { return }
        let under = ProcessTree.descendants(of: process.processIdentifier)
        process.terminate()
        for pid in under { kill(pid, SIGTERM) }
    }

    // MARK: Shared servers

    /// Claude Code signs in only to a server it has in its settings. omux gives its own ones to a
    /// session as it starts, so they are set up in a folder nobody works in: a sign-in counts for
    /// the server, wherever it was made.
    static var folder: URL { Persistence.directory.appendingPathComponent("MCP/Sign-in", isDirectory: true) }

    private static func register(_ server: SharedMCPServer) async -> Bool {
        guard server.transport == .http, server.problem == nil else { return false }
        let folder = folder, name = server.identifier, target = server.target
        guard (try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])) != nil else { return false }
        if await Task.detached(operation: { AgentConfig.localServer(name, project: folder.path) }).value == target { return true }
        _ = await AgentConfig.run(["mcp", "remove", "-s", "local", name], project: folder.path)
        return await AgentConfig.run(["mcp", "add", "-s", "local", "-t", "http", name, target], project: folder.path).ok
    }

    /// A shared server was removed: Claude Code forgets its sign-in with it.
    static func unregister(_ server: SharedMCPServer) {
        let name = server.identifier, folder = folder.path
        guard server.transport == .http, FileManager.default.fileExists(atPath: folder) else { return }
        Task {
            guard await Task.detached(operation: { AgentConfig.localServer(name, project: folder) }).value != nil else { return }
            _ = await AgentConfig.run(["mcp", "remove", "-s", "local", name], project: folder)
        }
    }

    // MARK: Codex

    private func signInToCodex(_ server: String, in id: UUID, _ attempt: SignIn) async {
        var params: [String: Any] = ["name": server]
        if let thread = CodexManager.shared.thread(for: id) { params["threadId"] = thread }
        do {
            let answer = try await CodexManager.shared.connection(for: id).request("mcpServer/oauth/login", params: params)
            guard signIns[id]?.attempt == attempt.attempt else { return }
            guard let page = (answer["authorizationUrl"] as? String).flatMap(URL.init(string:)), ["http", "https"].contains(page.scheme) else {
                stage(.failed("Codex gave no page to sign in at."), id, attempt); return
            }
            codexLogins[id] = answer["loginId"] as? String ?? ""
            stage(.waiting(page), id, attempt)
            NSWorkspace.shared.open(page)
        } catch { stage(.failed(error.localizedDescription), id, attempt) }
    }

    /// Codex says how a sign-in ended.
    func codexSignedIn(_ id: UUID, _ params: [String: Any]) {
        guard let attempt = signIns[id], attempt.agent == .codex, params["name"] as? String == attempt.server, let login = codexLogins[id],
              login.isEmpty || params["loginId"] as? String == nil || params["loginId"] as? String == login else { return }
        codexLogins[id] = nil
        guard params["success"] as? Bool == true else {
            stage(.failed(params["error"] as? String ?? "Codex couldn’t finish the sign-in."), id, attempt); return
        }
        stage(.connecting, id, attempt)
        Task { await reloadCodex(attempt.server, in: id); finish(id, attempt) }
    }

    /// Codex has no command for it: whether it starts a server stands in its settings.
    private func switchCodex(_ server: String, on: Bool, in id: UUID) async {
        guard AgentConfig.validName(server) else { return }
        set(on ? "Turning on…" : "Turning off…", server, id)
        do {
            let change: [String: Any] = ["keyPath": "mcp_servers.\(server).enabled", "value": on, "mergeStrategy": "replace"]
            _ = try await CodexManager.shared.connection(for: id).request("config/value/write", params: change)
            await reloadCodex(server, in: id)
        } catch {
            set(nil, server, id)
            tell("Couldn’t turn \(server) \(on ? "on" : "off"): \(error.localizedDescription)", id)
        }
    }

    private func reloadCodex(_ server: String, in id: UUID) async {
        guard let store else { return }
        set("Connecting…", server, id)
        if CodexManager.shared.isConnected(id) {
            _ = try? await CodexManager.shared.connection(for: id).request("config/mcpServer/reload", params: [:])
            await comesUp(server, in: id)
        } else { await look(id, in: store) }
        set(nil, server, id)
    }

    /// Codex connects to its servers one by one.
    private func comesUp(_ server: String, in id: UUID) async {
        guard let store else { return }
        for _ in 0..<20 {
            try? await Task.sleep(for: .milliseconds(500))
            await look(id, in: store)
            if plain[id]?.rows.first(where: { $0.name == server })?.state != "" { return }
        }
    }

    /// A session is gone, and with it what was kept about it.
    func forget(_ id: UUID) {
        drop(id)
        lists[id] = nil; plain[id] = nil; busy[id] = nil; answers[id] = nil; checking.remove(id)
    }
}
