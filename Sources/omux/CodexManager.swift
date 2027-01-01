import Foundation
import OmuxCore
import SwiftUI

struct CodexApproval: Hashable, Identifiable {
    let id: CodexRequestID
    private let instance = UUID()
    let threadID: String
    let turnID: String
    let method: String
    let detail: String
    let reason: String?
    /// What it asks to change.
    let edits: [CodexFileChange]
    private let offered: [Decision]
    let needsTerminalOptions: Bool
    /// Whether `detail` and `edits` have all of what it would do. Without a command or a file's
    /// text it says less than that.
    let saysAll: Bool
    let profile: CodexPermissionProfile?
    let elicitation: CodexElicitation?

    /// Keep each rule's exact arguments. The button only carries an ID local
    /// to this approval, never a command or an editable policy payload.
    private enum Decision: Hashable {
        case simple(String)
        case prefix([String])
        case network(host: String, action: String)

        init?(_ value: Any, command: Bool) {
            if let name = value as? String, ["accept", "acceptForSession", "decline", "cancel"].contains(name) {
                self = .simple(name)
                return
            }
            guard command, let object = value as? [String: [String: Any]], object.count == 1 else { return nil }
            if let item = object["acceptWithExecpolicyAmendment"], item.count == 1,
               let prefix = item["execpolicy_amendment"] as? [String],
               let first = prefix.first, !first.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                self = .prefix(prefix)
            } else if let item = object["applyNetworkPolicyAmendment"], item.count == 1,
                      let rule = item["network_policy_amendment"] as? [String: String], rule.count == 2,
                      let host = rule["host"], !host.isEmpty,
                      host.rangeOfCharacter(from: .controlCharacters.union(.whitespacesAndNewlines)) == nil,
                      let action = rule["action"], action == "allow" || action == "deny" {
                self = .network(host: host, action: action)
            } else { return nil }
        }

        func extra(at index: Int) -> (id: String, title: String)? {
            switch self {
            case .simple("acceptForSession"): return ("acceptForSession", "Allow for this session")
            case .simple("cancel"): return ("cancel", "Cancel turn")
            case .simple: return nil
            // One whole script for a login shell: there is nothing it could be the start of.
            case .prefix(let tokens) where tokens.count == 3 && ["-lc", "-c"].contains(tokens[1]) && ["zsh", "bash", "sh"].contains((tokens[0] as NSString).lastPathComponent):
                return ("rule-\(index)", "Always allow " + String(reflecting: tokens[2]))
            case .prefix(let tokens):
                // Quoted only where a word on its own would read as two, or as something else.
                let prefix = tokens.map { $0.range(of: "^[A-Za-z0-9_@%+=:,./-]+$", options: .regularExpression) == nil ? String(reflecting: $0) : $0 }
                    .joined(separator: " ")
                return ("rule-\(index)", "Always allow commands starting with " + prefix)
            case .network(let host, let action):
                return ("rule-\(index)", (action == "allow" ? "Always allow connections to " : "Always block connections to ") + host)
            }
        }

        var value: Any {
            switch self {
            case .simple(let name): return name
            case .prefix(let prefix):
                return ["acceptWithExecpolicyAmendment": ["execpolicy_amendment": prefix]]
            case .network(let host, let action):
                return ["applyNetworkPolicyAmendment": ["network_policy_amendment": ["host": host, "action": action]]]
            }
        }
    }

    /// `edits` are those of the step it is about: the request itself doesn't name them.
    init?(message: [String: Any], edits: [CodexFileChange] = [], folder: String? = nil) {
        guard let method = message["method"] as? String,
              ["item/commandExecution/requestApproval", "item/fileChange/requestApproval", "item/permissions/requestApproval",
               "mcpServer/elicitation/request"].contains(method),
              let id = CodexRequestID(message["id"]),
              let params = message["params"] as? [String: Any],
              let thread = params["threadId"] as? String,
              let turn = params["turnId"] as? String else { return nil }
        self.id = id; threadID = thread; turnID = turn; self.method = method; self.edits = edits
        if method == "mcpServer/elicitation/request" {
            guard let form = CodexElicitation(params: params) else { return nil }
            elicitation = form
            detail = form.detail
            reason = form.heading
            profile = nil
            offered = []
            needsTerminalOptions = false
            saysAll = true
            return
        }
        elicitation = nil
        reason = params["reason"] as? String
        if method == "item/permissions/requestApproval" {
            guard let requested = CodexPermissionProfile(params["permissions"]) else { return nil }
            profile = requested
            detail = requested.detail
            offered = []
            needsTerminalOptions = false
            saysAll = true
            return
        }
        profile = nil
        let command = method == "item/commandExecution/requestApproval"
        let files = edits.isEmpty ? nil : edits.map { $0.words { ClaudeRequest.place(of: $0, in: folder) } }.joined(separator: "\n")
        var summary = (params["command"] as? String).map(SessionTranscript.plainCommand) ?? files ?? reason ?? (command ? "Run command" : "Approve file changes")
        if let root = params["grantRoot"] as? String { summary += "\nWrite under " + String(reflecting: root) }
        if let network = params["networkApprovalContext"] as? [String: Any], let host = network["host"] as? String {
            summary += "\nNetwork access to " + String(reflecting: host)
        }
        if let value = params["additionalPermissions"], !(value is NSNull) {
            guard let extra = CodexPermissionProfile(value) else { return nil }
            summary += "\n" + extra.detail
        }
        detail = summary
        saysAll = command ? params["command"] is String || params["networkApprovalContext"] is [String: Any] : !edits.isEmpty && edits.allSatisfy(\.saysAll)
        var raw: [Any]
        if let list = params["availableDecisions"], !(list is NSNull) {
            // A restricted list takes precedence over proposals and defaults.
            raw = list as? [Any] ?? []
        } else if command {
            raw = ["accept", "decline"]
            if let prefix = params["proposedExecpolicyAmendment"], !(prefix is NSNull) {
                raw.append(["acceptWithExecpolicyAmendment": ["execpolicy_amendment": prefix]])
            }
            for rule in params["proposedNetworkPolicyAmendments"] as? [Any] ?? [] {
                raw.append(["applyNetworkPolicyAmendment": ["network_policy_amendment": rule]])
            }
        } else {
            // FileChangeApprovalDecision defines these four choices without a list.
            raw = ["accept", "acceptForSession", "decline", "cancel"]
        }
        let parsed = raw.compactMap { Decision($0, command: command) }
        needsTerminalOptions = parsed.isEmpty || parsed.count != raw.count
        var seen = Set<Decision>()
        offered = parsed.filter { seen.insert($0).inserted }
    }

    var additional: [(id: String, title: String)] {
        if let elicitation { return elicitation.additional }
        if profile != nil { return CodexPermissionProfile.additional }
        return offered.enumerated().compactMap { $0.element.extra(at: $0.offset) }
    }

    private func selected(_ choice: PermissionChoice) -> Decision? {
        switch choice {
        case .allow: return offered.first { $0 == .simple("accept") }
        case .deny: return offered.first { $0 == .simple("decline") }
        case .other(let id):
            return offered.enumerated().first { $0.element.extra(at: $0.offset)?.id == id }?.element
        }
    }

    func decision(_ choice: PermissionChoice) -> String? {
        guard case .simple(let name) = selected(choice) else { return nil }
        return name
    }

    func result(_ choice: PermissionChoice) -> [String: Any]? {
        if let elicitation { return elicitation.result(choice) }
        if let profile { return profile.result(choice) }
        return selected(choice).map { ["decision": $0.value] }
    }
}

struct CodexStatus: Equatable {
    let state: TabRuntime.StatusState
    var kind: String? = nil
    var detail: String? = nil

    static func decode(_ raw: [String: Any]) -> CodexStatus? {
        switch raw["type"] as? String {
        case "idle": return CodexStatus(state: .idle)
        case "active":
            let flags = raw["activeFlags"] as? [String] ?? []
            if flags.contains("waitingOnApproval") { return CodexStatus(state: .blocked, kind: "approval", detail: "Codex needs approval") }
            if flags.contains("waitingOnUserInput") { return CodexStatus(state: .blocked, kind: "question", detail: "Answer the question in Codex") }
            return CodexStatus(state: .working)
        case "systemError": return CodexStatus(state: .error, detail: "Codex reported an error")
        case "notLoaded": return CodexStatus(state: .idle, detail: "Conversation unloaded")
        default: return nil
        }
    }
}

/// The protocol client and TUI share an Omux-owned server per terminal. No global daemon is
/// stopped, and every operation is addressed to an exact thread or request ID.
@MainActor
final class CodexManager: ObservableObject {
    static let shared = CodexManager()
    private var connections: [UUID: CodexConnection] = [:]
    private let catalog: CodexConnection
    private let environment: [String: String]?
    var onThreadChange: ((UUID, String) -> Void)?
    var onStatus: ((UUID, CodexStatus) -> Void)?
    /// What happens in a session's conversation, as Codex says it.
    var onStep: ((UUID, String, [String: Any]) -> Void)?
    /// What a session's thread does, for the transcript showing it: items starting and
    /// completing, turns, and the reply's text as it streams in.
    typealias TranscriptEvent = CodexTranscriptEvent
    private var transcriptListeners: [UUID: (TranscriptEvent) -> Void] = [:]
    func listen(_ tabID: UUID, _ handler: ((TranscriptEvent) -> Void)?) {
        transcriptListeners[tabID] = handler
        guard let handler else { return }
        // Said once, maybe before the conversation was shown.
        if let context = contexts[tabID] { handler(.usage(context: context.used, window: context.window)) }
        for step in threads[tabID].flatMap({ steps[$0] }) ?? [] { handler(.activity(step)) }
    }
    private var contexts: [UUID: (used: Int, window: Int?)] = [:]
    @Published private(set) var approvals: [String: [CodexApproval]] = [:]
    @Published private(set) var answering: Set<CodexApproval> = []
    @Published private(set) var questions: [String: [CodexInput]] = [:]
    /// A running turn retains the sandbox it started with after a settings change.
    @Published private(set) var activePermissions: [UUID: CodexSettings.Permission] = [:]
    @Published private(set) var limits: [UsageMonitor.Limit] = []
    @Published private(set) var usageError: String?
    @Published private(set) var agents: [UUID: [CodexAgent]] = [:]
    /// What each connected session's next turn runs with.
    @Published private(set) var settings: [UUID: CodexSettings] = [:]
    /// What each connected session works towards.
    @Published private(set) var goals: [UUID: SessionGoal] = [:]
    private var agentOwners: [String: UUID] = [:]
    private var threads: [UUID: String] = [:]
    private var turns: [String: String] = [:]
    /// A review's work is announced under an ID of its own. Only stopping it takes that one.
    private var reviewWork: [String: String] = [:]
    /// Where the first item of each running turn comes from: "userShell" for a "!" command.
    private var origins: [String: String] = [:]
    private var status: [String: CodexStatus] = [:]
    private var completedTurns: [String: String] = [:]
    /// The steps that run, by thread: a request to edit names no files itself, and a conversation
    /// may be shown only later.
    private var steps: [String: [[String: Any]]] = [:]
    /// Why the automatic reviewer refused a step, by item, until the step is over; and by thread
    /// the ones it refused, with that as "refusal". Codex saves only some of them, and no reasons.
    private var refusals: [String: String] = [:]
    private var refused: [String: [[String: Any]]] = [:]
    /// What each session's Codex has warned of, to say it once.
    private var warned: [UUID: Set<String>] = [:]
    var onWarning: ((UUID, String) -> Void)?
    /// Threads between two turns of a goal, and how long the next one may take to start.
    private var roundsAwaited: Set<String> = []
    var roundGap: Duration = .seconds(5)
    private var quotaBucket: [String: Any] = [:]
    /// Which of the account's limits that is.
    private var quotaID: String?
    private var refreshingUsage = false
    private var retiring: [UUID: Task<Void, Error>] = [:]
    /// The message each session is sending: the next one waits for it, so they keep their order.
    private var sending: [UUID: Task<Void, Error>] = [:]
    struct Message: Equatable {
        let id: String, text: String
        /// Codex was handed it, and didn't turn it away.
        var sent = false
        /// The turn Codex took it into; before it is sent, the one whose end it waits for.
        var turn: String?
    }
    /// What each session's Codex hasn't read yet. It reads a message after its current step, and
    /// drops it without a word when it is stopped before that.
    private var unread: [UUID: [Message]] = [:]
    /// Messages Codex won't read any more; not `certain` when it may have.
    var onUnread: ((UUID, [Message], _ certain: Bool) -> Void)?

    /// `environment` is for the tests, which bring a Codex of their own.
    init(environment: [String: String]? = nil) {
        self.environment = environment
        catalog = CodexConnection(environment: environment)
    }

    func register(tabID: UUID, threadID: String) {
        if let old = threads[tabID], old != threadID { clearActivity(tabID) }
        threads[tabID] = threadID
        // Codex may have gone on while its terminal client was away: what waits is still its own.
        if turns[threadID] == nil, sending[tabID] == nil { lookUpUnread(tabID) }
    }

    /// `host` names the machine Codex runs on for a session of a project elsewhere; it counts
    /// when the connection is first made.
    func connection(for tabID: UUID, host: String? = nil) -> CodexConnection {
        if let connection = connections[tabID] { return connection }
        let connection = CodexConnection(environment: environment, remote: host.map { ($0, tabID.uuidString.lowercased()) })
        connections[tabID] = connection
        connection.onMessage = { [weak self] in self?.receive($0, owner: tabID) }
        connection.onDisconnect = { [weak self] in
            guard let self else { return }
            self.clearActivity(tabID)
            self.onStatus?(tabID, CodexStatus(state: .error, detail: CodexError.disconnected.localizedDescription))
        }
        return connection
    }

    /// `model` and `effort` are set on the thread here: the TUI attached over `--remote` runs
    /// turns with the thread's model, and its own `-c model=` flag doesn't reach it.
    /// `continuing` picks up the folder's latest conversation when the session has none of its
    /// own. One whose saved conversation is gone does so either way: it held one here. `taken`
    /// are the ones other sessions hold, which are left alone. `name` is asked for once it is
    /// needed: the first message can name the session while it still connects.
    func prepare(tabID: UUID, threadID: String?, cwd: String, name: @autoclosure () -> String, model: String? = nil, effort: String? = nil, host: String? = nil,
                 continuing: Bool = false, taken: Set<String> = [], fork: CodexFork? = nil, sharedServers: [SharedMCPServer] = []) async throws -> (threadID: String, command: String) {
        let connection = connection(for: tabID, host: host)
        connection.sessionEnvironment = host == nil ? sharedServers.compactMap(\.sessionEnvironment).first : nil
        // Taken out before the wait: a slow shutdown is reported once, not on every restart.
        if let previous = retiring.removeValue(forKey: tabID) {
            try await previous.value
            try Task.checkCancellation()
        }
        try await connection.connect()
        try Task.checkCancellation()
        var choice: [String: Any] = [:]
        if let model { choice["model"] = model }
        let config = SharedMCPServer.codexConfig(host == nil ? sharedServers : [], effort: effort)
        if !config.isEmpty { choice["config"] = config }
        func resume(_ id: String) async throws -> [String: Any] {
            try await connection.request("thread/resume", params: choice.merging(["threadId": id, "excludeTurns": true]) { $1 })
        }
        var threadID = threadID
        var response: [String: Any] = [:]
        var continuing = continuing
        if threadID == nil, let fork {
            // The other session keeps its conversation; this one gets a copy up to that turn.
            response = try await connection.request("thread/fork", params: choice.merging([
                "threadId": fork.thread, "lastTurnId": fork.turn, "cwd": cwd, "excludeTurns": true
            ]) { $1 })
            continuing = false
        } else if let saved = threadID {
            do { response = try await resume(saved) } catch CodexError.server(let message) where message.hasPrefix("no rollout found") {
                threadID = nil
                continuing = true
            }
        }
        // One that can't be resumed, because a Codex outside omux has it open, is left alone.
        if threadID == nil, continuing, let latest = await Self.latestThread(in: cwd, taken: taken, on: connection),
           let resumed = try? await resume(latest) {
            threadID = latest
            response = resumed
        }
        if threadID == nil, response["thread"] == nil {
            response = try await connection.request("thread/start", params: choice.merging(["cwd": cwd]) { $1 })
        }
        guard let thread = response["thread"] as? [String: Any], let id = thread["id"] as? String,
              let endpoint = connection.tuiEndpoint else { throw CodexError.server("Codex didn't return a conversation ID") }
        // Naming materializes a new conversation before a second client (the TUI)
        // resumes it, including conversations with no user turn yet.
        if threadID == nil {
            _ = try await connection.request("thread/name/set", params: ["threadId": id, "name": name()])
        }
        try Task.checkCancellation()
        register(tabID: tabID, threadID: id)
        if threadID != nil {
            // A child already running when we attach won't send another started event.
            // This query is independent of the page of messages the transcript loads.
            Task {
                let response = try? await connection.request("thread/list", params: [
                    "parentThreadId": id, "sourceKinds": ["subAgentThreadSpawn"], "limit": 100
                ])
                guard connections[tabID] === connection, threads[tabID] == id,
                      let rows = response?["data"] as? [[String: Any]] else { return }
                restoreAgents(rows, owner: tabID)
            }
        }
        settings[tabID] = CodexSettings(response)
        if let raw = thread["status"] as? [String: Any], let decoded = CodexStatus.decode(raw) {
            publish(id, decoded)
        }
        Task { await refreshUsage() }
        var command = Self.clientCommand(endpoint: endpoint, thread: id)
        // On another machine the session's shell wasn't started with the token in its
        // environment: the command takes it from the file kept there, so it is never typed.
        if let remote = connection.remote {
            command = "OMUX_CODEX_TOKEN=\"$(cat \"\(CodexConnection.remoteTokenPath(name: remote.name))\")\" " + command
        }
        return (id, command)
    }

    private static func clientCommand(endpoint: String, thread: String) -> String {
        "codex resume --remote \(Git.quote(endpoint)) --remote-auth-token-env OMUX_CODEX_TOKEN --no-alt-screen \(Git.quote(thread))"
    }

    /// The newest conversation held in `directory`, other than the ones `taken`.
    private static func latestThread(in directory: String, taken: Set<String>, on connection: CodexConnection) async -> String? {
        // Codex compares the path as it recorded it, which may have its links resolved.
        let paths = Array(Set([directory, URL(fileURLWithPath: directory).resolvingSymlinksInPath().path, realPath(directory)]))
        let page = try? await connection.request("thread/list", params: ["cwd": paths, "sortKey": "updated_at", "limit": min(100, taken.count + 1)])
        return (page?["data"] as? [[String: Any]] ?? []).compactMap { $0["id"] as? String }.first { !taken.contains($0) }
    }

    private static func realPath(_ path: String) -> String {
        guard let resolved = realpath(path, nil) else { return path }
        defer { free(resolved) }
        return String(cString: resolved)
    }

    /// A copy of a session's thread through one of its turns, for the session to go on in. The thread
    /// stays as it is.
    func fork(_ thread: String, through turn: String, for tabID: UUID, name: String) async throws -> String {
        if let own = connections[tabID], own.isReady { return try await copy(thread, through: turn, name: name, settings: settings[tabID], on: own) }
        // One that isn't up keeps its connection as it is: the session's shell has the token for it.
        try? await retiring[tabID]?.value
        let connection = CodexConnection(environment: environment)
        defer { connection.close() }
        try await connection.connect()
        let now = CodexSettings(try await connection.request("thread/resume", params: ["threadId": thread, "excludeTurns": true]))
        let made = try await copy(thread, through: turn, name: name, settings: now, on: connection)
        connection.close()
        // The session's own app-server goes on with it, and two at a time would be one too many.
        try? await connection.waitForShutdown()
        return made
    }

    private func copy(_ thread: String, through turn: String, name: String, settings: CodexSettings?, on connection: CodexConnection) async throws -> String {
        let response = try await connection.request("thread/fork", params: ["threadId": thread, "lastTurnId": turn, "excludeTurns": true])
        guard let copy = (response["thread"] as? [String: Any])?["id"] as? String else { throw GoBack.Failure.noFork }
        // Codex takes the rest over by itself; the model would be the configuration's again.
        if let change = settings?.modelUpdate { _ = try await connection.request("thread/settings/update", params: change.merging(["threadId": copy]) { $1 }) }
        // With a name it is saved, and there for the app-server that goes on with it.
        _ = try await connection.request("thread/name/set", params: ["threadId": copy, "name": name])
        return copy
    }

    /// Puts a thread away among Codex's archived ones.
    func archive(_ thread: String) async {
        guard (try? await catalog.connect()) != nil else { return }
        _ = try? await catalog.request("thread/archive", params: ["threadId": thread])
    }

    /// Changes what the thread's next turns run with, live: the TUI attached to it follows.
    /// The turn already running keeps what it started with.
    func update(_ tabID: UUID, _ change: [String: Any]) async throws {
        guard let thread = threads[tabID], let connection = connections[tabID], connection.isReady else { throw CodexError.disconnected }
        _ = try await connection.request("thread/settings/update", params: change.merging(["threadId": thread]) { $1 })
    }

    /// Calls the conversation what its session is called now, in Codex's lists too. When nobody
    /// chose that name (`automatic`), one given to it with /rename stays.
    func rename(_ tabID: UUID, to name: String, automatic: Bool = false) {
        guard let thread = threads[tabID], let connection = connections[tabID], connection.isReady else { return }
        Task {
            if automatic {
                let now = try? await connection.request("thread/read", params: ["threadId": thread, "includeTurns": false])
                guard let given = (now?["thread"] as? [String: Any])?["name"] as? String, CodexConversation.isPlaceholder(given) else { return }
            }
            _ = try? await connection.request("thread/name/set", params: ["threadId": thread, "name": name])
        }
    }

    /// Has the transcript read the thread now: a conversation just resumed shows before anything
    /// happens in it.
    func refreshTranscript(_ tabID: UUID) { transcriptListeners[tabID]?(.turn(completed: false)) }

    func thread(for tabID: UUID) -> String? { threads[tabID] }
    func isConnected(_ tabID: UUID) -> Bool { connections[tabID]?.isReady == true }
    func isLocal(_ tabID: UUID) -> Bool { connections[tabID]?.remote == nil }
    func localWatcherPID(_ tabID: UUID) -> pid_t? { connections[tabID]?.localWatcherPID }

    func approval(for tabID: UUID) -> CodexApproval? {
        if let root = threads[tabID], let approval = approvals[root]?.first { return approval }
        return (agents[tabID] ?? []).compactMap { approvals[$0.id]?.first }.first
    }

    func question(for tabID: UUID) -> CodexInput? {
        if let root = threads[tabID], let input = questions[root]?.first { return input }
        return agents[tabID]?.lazy.compactMap { self.questions[$0.id]?.first }.first
    }

    func source(of input: CodexInput, in tabID: UUID) -> String {
        agents[tabID]?.first { $0.id == input.threadID }?.name ?? "Codex"
    }

    /// Check identity too. A restarted server can reuse a request number.
    func submit(_ input: CodexInput, tabID: UUID, skipping: Bool = false) async {
        guard question(for: tabID) === input, turns[input.threadID] == input.turnID,
              !input.sending, let result = input.result(skipping: skipping) else { return }
        input.sending = true
        input.error = nil
        do {
            guard let connection = connections[tabID] else { throw CodexError.disconnected }
            try await connection.respond(to: input.requestID, result: result)
            // The TUI has the same dialog. Keep the guard until resolved or completed.
        } catch {
            input.sending = false
            input.error = error.localizedDescription
        }
    }

    /// Answers `approval`, the one the user was shown, and nothing else: once it's answered the
    /// next one moves up, and a second click (a double-click) must not accept that unseen.
    func answer(_ approval: CodexApproval, tabID: UUID, choice: PermissionChoice) async throws {
        guard self.approval(for: tabID) == approval, !answering.contains(approval),
              let result = approval.result(choice) else { return }
        answering.insert(approval)
        defer { answering.remove(approval) }
        try await connection(for: tabID).respond(to: approval.id, result: result)
        guard self.approval(for: tabID) == approval else { return }
        // Either client can resolve a request. Do not keep a clickable stale button
        // while waiting for the server's resolved notification.
        removeApproval(approval.id, owner: tabID)
        publish(approval.threadID, CodexStatus(state: turns[approval.threadID] == nil ? .idle : .working))
    }

    /// Whether a message can go to the session's conversation without its terminal.
    func canSend(_ tabID: UUID) -> Bool { threads[tabID] != nil && connections[tabID]?.isReady == true }

    /// Whether messages wait for the end of a turn that reads none.
    func holdsMessages(_ tabID: UUID) -> Bool { unread[tabID]?.contains { !$0.sent && $0.turn != nil } == true }

    /// The turn the session's conversation is in, if any.
    func turn(of tabID: UUID) -> String? { threads[tabID].flatMap { turns[$0] } }

    /// Sends a message to the session's conversation: a new turn, or into the running one, which
    /// reads it after its current step. Codex's own screen shows it too.
    func send(_ message: Message, tabID: UUID) async throws {
        guard canSend(tabID) else { throw CodexError.disconnected }
        unread[tabID, default: []].append(message)
        let before = sending[tabID]
        let task = Task {
            _ = await before?.result
            try await deliver(message, tabID: tabID)
        }
        sending[tabID] = task
        defer { if sending[tabID] == task { sending[tabID] = nil } }
        try await task.value
    }

    private func deliver(_ message: Message, tabID: UUID) async throws {
        guard let thread = threads[tabID], let connection = connections[tabID] else { return }
        let params: [String: Any] = ["threadId": thread, "clientUserMessageId": message.id,
                                     "input": CodexPrompt.input(message.text, local: connection.remote == nil)]
        func mark(sent: Bool, until turn: String? = nil) throws {
            // Given back while it waited.
            guard threads[tabID] == thread, let index = unread[tabID]?.firstIndex(where: { $0.id == message.id }) else { throw CancellationError() }
            unread[tabID]?[index].sent = sent
            unread[tabID]?[index].turn = turn
        }
        // For a turn that reads no messages: this one goes out after it.
        func wait(for turn: String) async throws {
            try mark(sent: false, until: turn)
            while turns[thread] == turn { try await Task.sleep(for: .milliseconds(100)) }
        }
        do {
            while let turn = turns[thread] {
                // The model has no part in a "!" command. Codex would take the message into its
                // turn and never answer.
                if origins[thread] == "userShell" { try await wait(for: turn); continue }
                try mark(sent: true)
                do {
                    _ = try await connection.request("turn/steer", params: params.merging(["expectedTurnId": turn]) { $1 })
                    return took(message, into: turn, thread: thread, owner: tabID)
                } catch CodexError.timeout {
                    // It is read in this turn or not at all: the end of the turn tells.
                    return took(message, into: turn, thread: thread, owner: tabID)
                } catch CodexError.server(let reason) where reason.contains("cannot steer") {
                    // It's a review or a compaction.
                    try await wait(for: turn)
                } catch CodexError.server(let reason) where reason.contains("active turn") {
                    // It ended meanwhile, so Codex took nothing: this starts the next one.
                    break
                }
            }
            try mark(sent: true)
            let turn = try await connection.request("turn/start", params: params)["turn"] as? [String: Any]
            guard let id = turn?["id"] as? String else { return }
            began(id, thread: thread, owner: tabID)
            took(message, into: id, thread: thread, owner: tabID)
        } catch {
            switch error {
            case CodexError.server: unread[tabID]?.removeAll { $0.id == message.id }
            case CodexError.timeout: break
            // Given back, or cut off on its way: `lookUpUnread` finds out whether it arrived.
            default: return
            }
            throw error
        }
    }

    /// Codex has the message, but the turn may be over by now without it.
    private func took(_ message: Message, into turn: String, thread: String, owner: UUID) {
        guard let index = unread[owner]?.firstIndex(where: { $0.id == message.id }) else { return }
        unread[owner]?[index].turn = turn
        if completedTurns[thread] == turn { returnUnread(owner, from: turn) }
    }

    /// The turn is over. Codex names every message it has read before it says so: the ones left
    /// were dropped, because it was stopped first. What waited for its end isn't sent then either.
    private func returnUnread(_ owner: UUID, from turn: String, stopped: Bool = false) {
        let left = (unread[owner] ?? []).filter { $0.sent ? $0.turn == turn : stopped }
        guard !left.isEmpty else { return }
        unread[owner]?.removeAll(where: left.contains)
        onUnread?(owner, left, true)
    }

    /// The connection is gone, and with it Codex's word on what it read. Once it has stopped, its
    /// saved conversation has that; when it can't be read, it is looked at again as the session is back.
    private func lookUpUnread(_ owner: UUID) {
        guard let thread = threads[owner], let left = unread.removeValue(forKey: owner), !left.isEmpty else { return }
        let stopping = retiring[owner], connection = connections[owner]
        Task {
            do {
                try await stopping?.value
                try await connection?.waitForShutdown()
                let read = Set(try await transcriptPage(threadID: thread, tabID: owner).items.compactMap { $0["clientId"] as? String })
                let dropped = left.filter { !read.contains($0.id) }
                if !dropped.isEmpty { onUnread?(owner, dropped, true) }
            } catch {
                unread[owner, default: []].insert(contentsOf: left, at: 0)
                onUnread?(owner, left, false)
            }
        }
    }

    /// The answer to a request that starts a turn can come before the turn's own event.
    private func began(_ id: String, thread: String, owner: UUID) {
        guard threads[owner] == thread, turns[thread] == nil, completedTurns[thread] != id else { return }
        activePermissions[owner] = settings[owner]?.permission
        turns[thread] = id
    }

    /// Has Codex look over changes, or whatever `target` says, in the session's conversation.
    func review(_ target: [String: Any], tabID: UUID) async throws {
        let (thread, connection) = try idle(tabID, "review")
        let turn = try await connection.request("review/start", params: ["threadId": thread, "target": target])["turn"] as? [String: Any]
        if let id = turn?["id"] as? String { began(id, thread: thread, owner: tabID) }
    }

    /// Summarizes the conversation so far, to make room in the model's context.
    func compact(_ tabID: UUID) async throws {
        let (thread, connection) = try idle(tabID, "compact the conversation")
        _ = try await connection.request("thread/compact/start", params: ["threadId": thread])
    }

    /// Has Codex work until `text` is true, for at most `budget` tokens. It starts right away, or
    /// after the turn it is in.
    func setGoal(_ text: String, budget: Int?, tabID: UUID) async throws {
        try await goal(tabID, ["objective": text, "status": "active", "tokenBudget": budget.map { $0 as Any } ?? NSNull()])
    }

    func changeGoal(_ tabID: UUID, status: String, budget: Int? = nil) async throws {
        var change: [String: Any] = ["status": status]
        if let budget { change["tokenBudget"] = budget }
        try await goal(tabID, change)
    }

    private func goal(_ tabID: UUID, _ change: [String: Any], within limit: Duration = .seconds(20)) async throws {
        guard let thread = threads[tabID], let connection = connections[tabID], connection.isReady else { throw CodexError.disconnected }
        let response = try await connection.request("thread/goal/set", params: change.merging(["threadId": thread, "origin": "user"]) { $1 }, within: limit)
        guard threads[tabID] == thread, let goal = (response["goal"] as? [String: Any]).flatMap(SessionGoal.init(codex:)) else { return }
        goals[tabID] = goal
    }

    func clearGoal(_ tabID: UUID) async throws {
        guard let thread = threads[tabID], let connection = connections[tabID], connection.isReady else { throw CodexError.disconnected }
        _ = try await connection.request("thread/goal/clear", params: ["threadId": thread, "origin": "user"])
        if threads[tabID] == thread { goals[tabID] = nil }
    }

    private func idle(_ tabID: UUID, _ action: String) throws -> (String, CodexConnection) {
        guard let thread = threads[tabID], let connection = connections[tabID], connection.isReady else { throw CodexError.disconnected }
        guard turns[thread] == nil else { throw CodexError.server("Codex is working. It can \(action) once it's done.") }
        return (thread, connection)
    }

    /// The main turn stops first: a sub-agent that is slow to stop, or has just ended, must not
    /// keep it working.
    func interrupt(_ tabID: UUID) async throws {
        guard let root = threads[tabID] else { return }
        var failure: Error?
        // Codex would start the goal's next turn as soon as this one is stopped. The pause takes
        // it a moment; without an answer the turn stops all the same.
        if goals[tabID]?.state == .active { try? await goal(tabID, ["status": "paused"], within: .seconds(1)) }
        do { try await stop(root, of: tabID) } catch { failure = error }
        await withTaskGroup(of: Void.self) { group in
            for agent in agents[tabID] ?? [] { group.addTask { try? await self.stop(agent.id, of: tabID) } }
        }
        if let failure { throw failure }
        if goals[tabID]?.state == .active {
            throw CodexError.server("Codex couldn't pause its goal, so it may go on. Pause it above the message box.")
        }
    }

    private func stop(_ thread: String, of tabID: UUID) async throws {
        guard let turn = turns[thread] else { return }
        do {
            _ = try await connection(for: tabID).request("turn/interrupt", params: ["threadId": thread, "turnId": reviewWork[thread] ?? turn])
        } catch CodexError.server(let reason) where reason.contains("no active turn") {
            // It ended by itself, and is about to say so.
        }
        // The response acknowledges cancellation; turn/completed confirms it.
        for _ in 0..<100 {
            if turns[thread] != turn { return }
            try await Task.sleep(for: .milliseconds(100))
        }
        throw CodexError.timeout
    }

    /// Stop a turn before removing its subscriber or deleting its worktree.
    func detach(_ tabID: UUID) async throws {
        guard threads[tabID] != nil else { return }
        try await interrupt(tabID)
        if let connection = connections.removeValue(forKey: tabID) {
            connection.close()
            try await connection.waitForShutdown()
        }
        clearActivity(tabID)
        threads[tabID] = nil
    }

    func shutdown() {
        // No time to look anything up: the app quits.
        for (id, left) in unread where !left.isEmpty { onUnread?(id, left, true) }
        unread = [:]
        for id in threads.keys { clearActivity(id) }
        threads.removeAll()
        connections.values.forEach { $0.close() }
        connections = [:]
        catalog.close()
    }

    func close(_ tabID: UUID) {
        if let connection = connections.removeValue(forKey: tabID) {
            connection.close()
            retiring[tabID] = Task { try await connection.waitForShutdown() }
        }
        clearActivity(tabID)
        threads[tabID] = nil
    }

    private func clearActivity(_ tabID: UUID) {
        lookUpUnread(tabID)
        let ids = Set((threads[tabID].map { [$0] } ?? []) + (agents[tabID] ?? []).map(\.id))
        answering = answering.filter { !ids.contains($0.threadID) }
        for id in ids {
            if questions[id] != nil { questions[id] = nil }
            approvals[id] = nil; turns[id] = nil; status[id] = nil; completedTurns[id] = nil; agentOwners[id] = nil; steps[id] = nil; reviewWork[id] = nil; origins[id] = nil
            roundsAwaited.remove(id)
        }
        activePermissions[tabID] = nil
        agents[tabID] = nil
        settings[tabID] = nil
        if goals[tabID] != nil { goals[tabID] = nil }
        contexts[tabID] = nil
        warned[tabID] = nil
        transcriptListeners[tabID]?(.ended)
    }

    /// The thread's latest items, oldest first: messages, commands, file changes and tool calls.
    /// A session that isn't running has no server of its own: the catalog's reads the thread from
    /// disk, which takes no hold of it, so the session can still start.
    func transcriptPage(threadID: String, tabID: UUID, before older: String? = nil) async throws -> CodexPage {
        let connection: CodexConnection
        if let own = connections[tabID], own.isReady {
            guard threads[tabID] == threadID || agentOwners[threadID] == tabID else { throw CodexError.disconnected }
            connection = own
        } else {
            try await catalog.connect()
            connection = catalog
        }
        return try await connection.transcriptPage(threadID: threadID, before: older)
            .adding(refused: refused[threadID] ?? [], newest: older == nil)
    }

    func transcript(threadID: String, tabID: UUID) async throws -> String {
        let page = try await transcriptPage(threadID: threadID, tabID: tabID)
        return page.items.compactMap { item -> String? in
            switch item["type"] as? String {
            case "agentMessage": return item["text"] as? String
            case "userMessage":
                let content = item["content"] as? [[String: Any]] ?? []
                return content.compactMap { $0["text"] as? String }.joined(separator: "\n")
            case "commandExecution":
                return "```sh\n" + (item["command"] as? String ?? "Command") + "\n```\n" + String((item["aggregatedOutput"] as? String ?? "").prefix(6000))
            case "fileChange": return "File changes · " + (item["status"] as? String ?? "")
            default: return nil
            }
        }.joined(separator: "\n\n")
    }

    func recent() async throws -> [CodexConversation] {
        let limit = 300
        try await catalog.connect()
        var result: [CodexConversation] = []
        var cursor: String?
        repeat {
            var params: [String: Any] = ["limit": min(100, limit - result.count), "sortKey": "updated_at"]
            if let cursor { params["cursor"] = cursor }
            let page = try await catalog.request("thread/list", params: params)
            let rows = page["data"] as? [[String: Any]] ?? []
            result.append(contentsOf: rows.compactMap(CodexConversation.init))
            let next = page["nextCursor"] as? String
            if next == cursor || rows.isEmpty { break }
            cursor = next
        } while cursor != nil && result.count < limit
        return Array(result.prefix(limit))
    }

    func refreshUsage() async {
        guard !refreshingUsage else { return }
        refreshingUsage = true
        defer { refreshingUsage = false }
        let connection: CodexConnection
        // On another machine Codex can be signed in to another account.
        if let ready = connections.values.first(where: { $0.isReady && $0.remote == nil }) {
            connection = ready
        } else {
            // No Codex session yet: ask the catalog server, the one the recent list uses.
            do { try await catalog.connect() } catch {
                quotaBucket = [:]; limits = []; usageError = error.localizedDescription
                return
            }
            connection = catalog
        }
        func read(refreshing: Bool) async throws {
            let account = try await connection.request("account/read", params: ["refreshToken": refreshing])
            guard account["account"] is [String: Any] else {
                quotaBucket = [:]; limits = []; usageError = "Codex isn't signed in: run codex login"
                return
            }
            let result = try await connection.request("account/rateLimits/read", params: ["excludeResetCreditDetails": true])
            applyLimits(result, replace: true)
        }
        do {
            do { try await read(refreshing: false) } catch CodexError.server(let reason) where reason.contains("401") {
                // The login has run out. Codex gets a new one only when it is asked to.
                try await read(refreshing: true)
            }
        } catch {
            quotaBucket = [:]; limits = []; usageError = "Codex usage unavailable"
        }
    }

    private func applyLimits(_ result: [String: Any], replace: Bool = false) {
        if replace { quotaBucket = [:] }
        if let bucket = result["rateLimits"] as? [String: Any] {
            // Some models have a limit of their own. The one that is read is the account's main one.
            let id = bucket["limitId"] as? String
            if quotaBucket.isEmpty { quotaID = id } else if let id, let quotaID, id != quotaID { return }
            for key in ["primary", "secondary"] {
                if let update = bucket[key] as? [String: Any] {
                    let previous = quotaBucket[key] as? [String: Any] ?? [:]
                    // Sparse: a null field is unknown in this update and doesn't clear what we had.
                    quotaBucket[key] = previous.merging(update.filter { !($0.value is NSNull) }) { _, new in new }
                }
            }
        }
        limits = ["primary", "secondary"].compactMap { key in
            guard let raw = quotaBucket[key] as? [String: Any], let used = raw["usedPercent"] as? Int else { return nil }
            let minutes = raw["windowDurationMins"] as? Int ?? 0
            let label = minutes >= 1440 ? "\(minutes / 1440)d" : minutes >= 60 ? "\(minutes / 60)h" : "\(minutes)m"
            return UsageMonitor.Limit(id: "codex-" + key, label: label, percent: used,
                                      resetsAt: (raw["resetsAt"] as? NSNumber).map { Date(timeIntervalSince1970: $0.doubleValue) })
        }
        usageError = limits.isEmpty ? "Codex usage unavailable for this account" : nil
    }

    /// A turn towards a goal ended and Codex starts the next one by itself: the session is still
    /// working, and nothing is announced between the two. If none comes it is done after all.
    private func awaitNextRound(_ thread: String) {
        roundsAwaited.insert(thread)
        publish(thread, CodexStatus(state: .working))
        let ended = completedTurns[thread], gap = roundGap
        Task { [weak self] in
            try? await Task.sleep(for: gap)
            guard let self, self.roundsAwaited.contains(thread), self.turns[thread] == nil, self.completedTurns[thread] == ended else { return }
            self.publish(thread, CodexStatus(state: .done))
        }
    }

    private func publish(_ thread: String, _ value: CodexStatus) {
        if value.state != .working { roundsAwaited.remove(thread) }
        status[thread] = value
        guard let tab = threads.first(where: { $0.value == thread })?.key ?? agentOwners[thread] else { return }
        publishSession(tab)
    }

    func publishSession(_ tab: UUID) {
        guard let root = threads[tab] else { return }
        var effective = status[root] ?? CodexStatus(state: .idle)
        if let approval = approval(for: tab) {
            effective = CodexStatus(state: .blocked, kind: "permission", detail: approval.detail)
        } else if let input = question(for: tab) {
            let name = source(of: input, in: tab)
            let detail = input.form.map { "\($0.server) asks for your " + ($0.fields.isEmpty ? "OK" : "input") } ?? (input.prompts.count == 1 ? "\(name) has a question" : "\(name) has \(input.prompts.count) questions")
            if input.blocking || effective.state == .blocked {
                effective = CodexStatus(state: .blocked, kind: "question", detail: detail)
            } else {
                effective.kind = "optionalQuestion"
                effective.detail = detail
            }
        } else if effective.state != .blocked,
                  let child = agents[tab]?.first(where: { status[$0.id]?.kind == "approval" }) {
            effective = CodexStatus(state: .blocked, kind: "approval", detail: child.name + " needs approval")
        }
        onStatus?(tab, effective)
    }

    private func removeQuestions(_ thread: String, matching: (CodexInput) -> Bool) {
        guard let current = questions[thread], current.contains(where: matching) else { return }
        let remaining = current.filter { !matching($0) }
        questions[thread] = remaining.isEmpty ? nil : remaining
        if remaining.isEmpty, status[thread]?.kind == "question" {
            status[thread] = CodexStatus(state: turns[thread] == nil ? .idle : .working)
        }
    }

    private func removeApproval(_ id: CodexRequestID, owner: UUID) {
        let owned = Set((threads[owner].map { [$0] } ?? []) + (agents[owner] ?? []).map(\.id))
        for thread in Array(approvals.keys) where owned.contains(thread) {
            approvals[thread]?.removeAll { $0.id == id }
            if approvals[thread]?.isEmpty == true { approvals[thread] = nil }
        }
    }

    func receive(_ message: [String: Any], owner: UUID) {
        guard let method = message["method"] as? String,
              let params = message["params"] as? [String: Any] else { return }
        let thread = params["threadId"] as? String
        if let thread, threads[owner] != thread, agentOwners[thread] != owner { return }
        if let input = CodexInput(message: message) ?? CodexInput(form: message, turn: thread.flatMap { turns[$0] }) {
            let id = input.threadID
            guard turns[id] == input.turnID || (turns[id] == nil && completedTurns[id] != input.turnID
                  && [.working, .blocked].contains(status[id]?.state)),
                  questions[id]?.contains(where: { $0.requestID == input.requestID || !input.itemID.isEmpty && $0.itemID == input.itemID }) != true else { return }
            turns[id] = input.turnID
            questions[id, default: []].append(input)
            if agentOwners[id] == owner, input.blocking { updateAgent(id, owner: owner, state: "waiting") }
            publishSession(owner)
            return
        }
        if let thread, thread == threads[owner], let listener = transcriptListeners[owner] {
            switch method {
            case "item/agentMessage/delta", "item/plan/delta":
                if let item = (params["itemId"] ?? params["item_id"]) as? String, let delta = params["delta"] as? String {
                    listener(.delta(item: item, text: delta, plan: method == "item/plan/delta"))
                }
            case "item/started", "item/completed":
                var item = params["item"] as? [String: Any]
                // Not every kind of item says itself that it runs.
                if method == "item/started" { item?["status"] = "inProgress" }
                if let item { listener(.activity(item)) }
                listener(.item(id: item?["id"] as? String ?? "", type: item?["type"] as? String ?? "", completed: method == "item/completed"))
            case "turn/started": listener(.turn(completed: false))
            case "item/commandExecution/outputDelta":
                if let item = params["itemId"] as? String, let delta = params["delta"] as? String { listener(.output(item: item, text: delta)) }
            case "turn/plan/updated":
                if let steps = params["plan"] as? [[String: Any]] { listener(.plan(steps)) }
            default: break
            }
        }
        if let thread, thread == threads[owner] { onStep?(owner, method, params) }
        if let thread, let item = params["item"] as? [String: Any], let id = item["id"] as? String {
            steps[thread, default: []].removeAll { $0["id"] as? String == id }
            if method == "item/started" { steps[thread]?.append(item.merging(["status": "inProgress"]) { $1 }) }
        }
        let asked = message["id"] == nil ? nil : thread.flatMap { steps[$0]?.first { $0["id"] as? String == params["itemId"] as? String } }
        let edits = (asked?["changes"] as? [[String: Any]] ?? []).map(CodexFileChange.init)
        if let approval = CodexApproval(message: message, edits: edits, folder: settings[owner]?.folder), completedTurns[approval.threadID] != approval.turnID,
           turns[approval.threadID] == approval.turnID || (turns[approval.threadID] == nil && [.working, .blocked].contains(status[approval.threadID]?.state)) {
            turns[approval.threadID] = approval.turnID
            if approvals[approval.threadID]?.contains(where: { $0.id == approval.id }) != true {
                approvals[approval.threadID, default: []].append(approval)
            }
            publish(approval.threadID, CodexStatus(state: .blocked))
            return
        }
        switch method {
        case "thread/started":
            // A TUI /clear creates a new root conversation. A server is private to
            // this terminal, so the new root can never be attributed to another tab.
            guard let raw = params["thread"] as? [String: Any], let id = raw["id"] as? String else { return }
            if let parent = Self.parent(of: raw) {
                guard threads[owner] == parent || agentOwners[parent] == owner else { return }
                updateAgent(id, owner: owner, name: Self.agentName(raw))
                return
            }
            let source = raw["source"] as? [String: Any]
            guard raw["parentThreadId"] as? String == nil, source?["subAgent"] == nil,
                  let current = threads[owner], current != id else { return }
            // Codex's TUI also starts short-lived threads of its own beside the conversation. They
            // are never saved: taking one for a /clear lost the session's conversation.
            guard raw["ephemeral"] as? Bool != true else { return }
            clearActivity(owner)
            threads[owner] = id
            onThreadChange?(owner, id)
            guard let connection = connections[owner] else { return }
            Task {
                do {
                    guard threads[owner] == id, connections[owner] === connection else { return }
                    if raw["name"] as? String == nil {
                        _ = try await connection.request("thread/name/set", params: ["threadId": id, "name": "Codex conversation"])
                    }
                    let response = try await connection.request("thread/resume", params: ["threadId": id, "excludeTurns": true])
                    guard threads[owner] == id, connections[owner] === connection else { return }
                    settings[owner] = CodexSettings(response)
                } catch { publish(id, CodexStatus(state: .error, detail: error.localizedDescription)) }
            }
        case "item/started", "item/completed":
            guard let thread, let item = params["item"] as? [String: Any] else { return }
            if method == "item/completed", questions[thread] != nil,
               let id = item["id"] as? String, let turn = params["turnId"] as? String {
                // A form belongs to the tool that is running, whose item is over now.
                removeQuestions(thread) { $0.turnID == turn && ($0.itemID == id || $0.form != nil && item["type"] as? String == "mcpToolCall") }
                publishSession(owner)
            }
            if origins[thread] == nil { origins[thread] = item["source"] as? String ?? "" }
            if let id = item["clientId"] as? String { unread[owner]?.removeAll { $0.id == id } }
            if item["type"] as? String == "enteredReviewMode", let turn = params["turnId"] as? String { began(turn, thread: thread, owner: owner) }
            if method == "item/completed", let id = item["id"] as? String, let why = refusals.removeValue(forKey: id), item["status"] as? String == "declined" {
                refused[thread, default: []].append(item.merging(["refusal": why, "turnId": params["turnId"] ?? ""]) { $1 })
            }
            // The model is back.
            if status[thread]?.state == .working, status[thread]?.detail != nil { publish(thread, CodexStatus(state: .working)) }
            for event in CodexAgentActivity.events(in: item) {
                updateAgent(event.id, owner: owner, name: event.name, state: event.state)
            }
        case "item/autoApprovalReview/completed":
            guard let step = params["targetItemId"] as? String, let review = params["review"] as? [String: Any],
                  review["status"] as? String != "approved", let why = review["rationale"] as? String, !why.isEmpty else { return }
            refusals[step] = why
        case "error":
            // One that ends the turn comes with the end of it. After any other Codex tries again.
            guard let thread, params["willRetry"] as? Bool == true, turns[thread] != nil,
                  let error = params["error"] as? [String: Any] else { return }
            publish(thread, CodexStatus(state: .working, detail: error["message"] as? String))
        case "mcpServer/oauthLogin/completed": AgentDesk.shared.codexSignedIn(owner, params)
        case "warning", "guardianWarning":
            // What the reviewer made of one step is on its row. What Codex says before the first
            // turn is about its settings and stays on its own screen.
            guard thread == nil || thread == threads[owner], turn(of: owner) != nil, let message = params["message"] as? String,
                  !message.hasPrefix("Automatic approval review approved ("), !message.hasPrefix("Automatic approval review denied ("),
                  warned[owner, default: []].insert(message).inserted else { return }
            let stopped = message.hasPrefix("Automatic approval review rejected too many")
            onWarning?(owner, stopped ? "The reviewer refused too many steps, so Codex stopped." : message)
        case "thread/settings/updated":
            guard let thread, thread == threads[owner], let raw = params["threadSettings"] as? [String: Any],
                  let value = CodexSettings(raw), settings[owner] != value else { return }
            settings[owner] = value
        case "thread/goal/updated":
            guard let thread, thread == threads[owner], let goal = (params["goal"] as? [String: Any]).flatMap(SessionGoal.init(codex:)), goals[owner] != goal else { return }
            goals[owner] = goal
        case "thread/goal/cleared":
            if let thread, thread == threads[owner], goals[owner] != nil { goals[owner] = nil }
        case "thread/status/changed":
            guard let thread, let raw = params["status"] as? [String: Any], let value = CodexStatus.decode(raw) else { return }
            if value.state == .idle, let last = status[thread],
               last.state == .done || last.state == .error || last.kind == "interrupted" || roundsAwaited.contains(thread) { return }
            publish(thread, value)
            if agentOwners[thread] == owner {
                updateAgent(thread, owner: owner, state: Self.agentState(value))
            }
        case "turn/started":
            guard let thread, let turn = params["turn"] as? [String: Any], var id = turn["id"] as? String else { return }
            reviewWork[thread] = nil; origins[thread] = nil
            if let root = turn["rootTurnId"] as? String, root != id, root == turns[thread] { reviewWork[thread] = id; id = root }
            if threads[owner] == thread, turns[thread] != id { activePermissions[owner] = settings[owner]?.permission }
            removeQuestions(thread) { $0.turnID != id }
            // A resumed turn can announce itself after its first request.
            if turns[thread] != id { approvals[thread] = nil }
            turns[thread] = id
            roundsAwaited.remove(thread)
            if agentOwners[thread] == owner { updateAgent(thread, owner: owner, state: "running") }
            publish(thread, CodexStatus(state: .working))
        case "turn/completed":
            guard let thread, let turn = params["turn"] as? [String: Any],
                  let id = turn["id"] as? String, id == turns[thread] else { return }
            removeQuestions(thread) { _ in true }
            if threads[owner] == thread {
                activePermissions[owner] = nil
                // A late completion must not discard another turn's streaming reply.
                transcriptListeners[owner]?(.turn(completed: true))
            }
            turns[thread] = nil; approvals[thread] = nil; reviewWork[thread] = nil; origins[thread] = nil
            steps[thread]?.removeAll { !TranscriptEvent.outlivesTurn($0) }
            completedTurns[thread] = id
            if threads[owner] == thread { returnUnread(owner, from: id, stopped: turn["status"] as? String == "interrupted") }
            let failed = turn["status"] as? String == "failed"
            if turn["status"] as? String == "interrupted" {
                publish(thread, CodexStatus(state: .idle, kind: "interrupted"))
            } else {
                let error = turn["error"] as? [String: Any]
                if !failed, threads[owner] == thread, goals[owner]?.state == .active { awaitNextRound(thread) }
                else { publish(thread, CodexStatus(state: failed ? .error : .done, detail: error?["message"] as? String)) }
            }
            if agentOwners[thread] == owner {
                updateAgent(thread, owner: owner, state: failed ? "errored" : turn["status"] as? String ?? "completed")
            }
        case "serverRequest/resolved":
            guard let id = CodexRequestID(params["requestId"]) else { return }
            let owned = (threads[owner].map { [$0] } ?? []) + (agents[owner] ?? []).map(\.id)
            let target = thread ?? owned.first { candidate in
                questions[candidate]?.contains(where: { $0.requestID == id }) == true ||
                approvals[candidate]?.contains(where: { $0.id == id }) == true
            }
            guard let target else { return }
            removeQuestions(target) { $0.requestID == id }
            removeApproval(id, owner: owner)
            if turns[target] != nil {
                publish(target, CodexStatus(state: .working))
                if agentOwners[target] == owner, questions[target] == nil, approvals[target] == nil {
                    updateAgent(target, owner: owner, state: "running")
                }
            } else if status[target]?.kind == "approval" {
                publish(target, CodexStatus(state: .idle))
            } else { publishSession(owner) }
        case "thread/tokenUsage/updated":
            guard let thread, thread == threads[owner], let usage = params["tokenUsage"] as? [String: Any],
                  let used = (usage["last"] as? [String: Any])?["totalTokens"] as? Int, used > 0 else { return }
            contexts[owner] = (used, usage["modelContextWindow"] as? Int)
            transcriptListeners[owner]?(.usage(context: used, window: usage["modelContextWindow"] as? Int))
        case "account/rateLimits/updated":
            if connections[owner]?.remote == nil { applyLimits(params) }
        default: break
        }
    }

    private static func spawn(_ raw: [String: Any]) -> [String: Any]? {
        let source = raw["source"] as? [String: Any]
        let agent = source?["subAgent"] as? [String: Any]
        return agent?["thread_spawn"] as? [String: Any]
    }

    private static func parent(of raw: [String: Any]) -> String? {
        raw["parentThreadId"] as? String ?? spawn(raw)?["parent_thread_id"] as? String
    }

    private static func agentName(_ raw: [String: Any]) -> String? {
        let metadata = spawn(raw)
        return raw["agentNickname"] as? String ?? metadata?["agent_nickname"] as? String
            ?? raw["agentRole"] as? String ?? metadata?["agent_role"] as? String
    }

    private static func agentState(_ value: CodexStatus) -> String {
        switch value.state {
        case .working: "running"
        case .blocked: "waiting"
        case .error: "errored"
        case .idle: "idle"
        case .done: "completed"
        }
    }

    /// Older servers may ignore the parent filter. Verify each relationship locally.
    func restoreAgents(_ rows: [[String: Any]], owner: UUID) {
        guard let root = threads[owner] else { return }
        for row in rows {
            guard Self.parent(of: row) == root, let id = row["id"] as? String,
                  agentOwners[id] == nil, let raw = row["status"] as? [String: Any],
                  let value = CodexStatus.decode(raw) else { continue }
            updateAgent(id, owner: owner, name: Self.agentName(row), state: Self.agentState(value))
            if value.kind == "approval", agentOwners[id] == owner { publish(id, value) }
        }
    }

    /// Resume includes the turn that may have started before we subscribed.
    /// Live events received while the request was pending take precedence.
    func synchronizeAgent(_ thread: [String: Any], owner: UUID) {
        guard let id = thread["id"] as? String, agentOwners[id] == owner,
              let agent = agents[owner]?.first(where: { $0.id == id }),
              !agent.finished || agent.state == "idle" else { return }
        let history = thread["turns"] as? [[String: Any]] ?? []
        if let active = history.last(where: { $0["status"] as? String == "inProgress" }),
           let turnID = active["id"] as? String {
            guard completedTurns[id] != turnID, turns[id] == nil else { return }
            turns[id] = turnID
        } else if turns[id] != nil || completedTurns[id] != nil {
            return
        }
        if let raw = thread["status"] as? [String: Any], let value = CodexStatus.decode(raw) {
            publish(id, value)
            updateAgent(id, owner: owner, name: Self.agentName(thread), state: Self.agentState(value))
        }
    }

    private func updateAgent(_ id: String, owner: UUID, name: String? = nil, state: String? = nil) {
        guard !id.isEmpty, !threads.values.contains(id),
              agentOwners[id] == nil || agentOwners[id] == owner else { return }
        agentOwners[id] = owner
        var list = agents[owner] ?? []
        if let index = list.firstIndex(where: { $0.id == id }) {
            if let name, !name.isEmpty, list[index].name == "Codex agent" { list[index].name = String(name.prefix(160)) }
            if let state { list[index].state = state }
        } else {
            list.append(CodexAgent(id: id, name: String((name ?? "Codex agent").prefix(160)), state: state ?? "running"))
            let active = list.last?.finished == false
            status[id] = CodexStatus(state: active ? .working : .idle)
            if active, let connection = connections[owner] {
                Task {
                    // A child can be announced before its initial history write.
                    for attempt in 0..<5 {
                        guard agentOwners[id] == owner, connections[owner] === connection else { return }
                        do {
                            let response = try await connection.request("thread/resume", params: ["threadId": id, "excludeTurns": false])
                            guard agentOwners[id] == owner, connections[owner] === connection else { return }
                            if let thread = response["thread"] as? [String: Any] {
                                synchronizeAgent(thread, owner: owner)
                            }
                            return
                        } catch {
                            do { try await Task.sleep(for: .milliseconds(100 * (attempt + 1))) } catch { return }
                        }
                    }
                }
            }
        }
        if agents[owner] != list { agents[owner] = list }
        // Some child agents end through a parent activity update alone.
        if state != nil, list.first(where: { $0.id == id })?.finished == true,
           questions[id] != nil || approvals[id] != nil || status[id]?.kind == "approval" {
            questions[id] = nil
            approvals[id] = nil
            completedTurns[id] = turns.removeValue(forKey: id)
            status[id] = CodexStatus(state: .idle)
            publishSession(owner)
        }
    }
}

struct CodexAgent: Identifiable, Equatable {
    let id: String
    var name: String
    var state: String
    var finished: Bool { ["completed", "errored", "shutdown", "interrupted", "notFound", "idle"].contains(state) }
    var label: String {
        switch state {
        case "pendingInit": "Starting"
        case "notFound": "Unavailable"
        case "errored": "Failed"
        case "shutdown": "Stopped"
        default: state.capitalized
        }
    }
}

struct CodexAgentRef: Equatable {
    let tabID: UUID
    let agent: CodexAgent
}

