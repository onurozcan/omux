import Foundation
import OmuxCLIProtocol
import OmuxCore

/// A permission, question or plan Claude Code is waiting on, as it asked for it. The answer goes
/// back to Claude Code itself, so nothing is typed into the terminal and nothing is read off it.
struct ClaudeRequest: Identifiable, Equatable {
    struct Rule: Identifiable, Equatable {
        let id: Int
        let title: String
        /// The update to send back when the user picks it: Claude Code's own suggestion, untouched.
        let update: Data
    }

    let id: UUID
    let received: Date
    let tool: ToolRow
    /// What Claude says a command is for, or which tool of an MCP server is to be used.
    let purpose: String?
    /// What makes it weigh more than its words say.
    let notes: [String]
    /// The kind of background agent that asks, when it isn't the session itself, and its id as
    /// `SubAgent` has it.
    let agent: String?
    let agentID: String?
    /// What the session's row and its notification say, in the terminal's words: a session reads
    /// the same whichever of the two speaks first.
    let ask: TabRuntime.Ask
    /// What those words name in full: the command, the file or the address.
    private let subject: String?
    let rules: [Rule]
    /// The whole input in a fixed order, to tell which request a later event is about.
    let input: Data

    init?(_ payload: [String: Any], received: Date = Date()) {
        guard let name = payload["tool_name"] as? String, !name.isEmpty else { return nil }
        let input = payload["tool_input"] as? [String: Any] ?? [:]
        id = UUID()
        self.received = received
        agentID = Self.agentID(payload)
        agent = agentID == nil ? nil : payload["agent_type"] as? String ?? "Background"
        tool = Self.row(name, input, folder: payload["folder"] as? String)
        notes = Self.notes(name, input, tool, shortened: payload["shortened"] as? Bool == true)
        purpose = ["Bash", "PowerShell"].contains(name) ? (input["description"] as? String).map(PermissionRequest.line)
            : McpCall.parts(name).flatMap { call in call.tool.map { McpCall.title(server: call.server, tool: $0) } }
        self.input = Self.key(input)
        ask = Self.ask(name, input, question: tool.questions.first?.text)
        subject = ["command", "file_path", "url"].lazy.compactMap { input[$0] as? String }.first
        rules = (payload["permission_suggestions"] as? [[String: Any]] ?? []).enumerated().compactMap { index, update in
            guard let title = Self.title(of: update), let data = try? JSONSerialization.data(withJSONObject: update) else { return nil }
            return Rule(id: index, title: title, update: data)
        }
    }

    private static func notes(_ name: String, _ input: [String: Any], _ tool: ToolRow, shortened: Bool) -> [String] {
        var notes: [String] = []
        if input["dangerouslyDisableSandbox"] as? Bool == true { notes.append("Outside the sandbox") }
        if input["replace_all"] as? Bool == true { notes.append("Replaces every occurrence") }
        if name == "Write", let path = tool.path, FileManager.default.fileExists(atPath: path) { notes.append("Replaces the file") }
        if input["edit_mode"] as? String == "delete" { notes.append("Deletes a cell") }
        // The helper says so, and it and the parser end a text they cut with this.
        if shortened || [tool.detail, tool.old, tool.new].contains(where: { $0?.hasSuffix("\n…") == true }) { notes.append(tooLong) }
        return notes
    }
    static let tooLong = "Too long to show in full"

    static func key(_ input: [String: Any]) -> Data {
        (try? JSONSerialization.data(withJSONObject: input, options: [.sortedKeys])) ?? Data()
    }

    static func agentID(_ payload: [String: Any]) -> String? { (payload["agent_id"] as? String).map { "agent-" + $0 } }

    /// Who asks, by the words the chat lists it under: what it was sent to do.
    func asker(among agents: [SubAgent]) -> String? {
        guard let agent else { return nil }
        return agents.first { $0.id == agentID }.map { "Agent “\($0.description)”" } ?? agent + " agent"
    }

    private static func ask(_ name: String, _ input: [String: Any], question: String?) -> TabRuntime.Ask {
        if name == "AskUserQuestion" { return .init(kind: "question", message: question ?? "") }
        if name == "ExitPlanMode" { return .plan }
        if let call = McpCall.parts(name), let tool = call.tool { return .init(kind: "permission", message: "approve \(call.server) - \(tool) (MCP)") }
        let summary = Transcript.summary(name: name, input: input)
        return .init(kind: "permission", message: summary == name ? "permission prompt" : "approve \(name): " + summary.dropFirst(name.count + 1))
    }

    /// Whether the prompt on the terminal's screen is the one for this, by what its status says. An
    /// agent's can be up there meanwhile. A command too long for the status isn't named there: then
    /// it goes by the last lines of it, which are on the screen.
    func isOnScreen(_ status: String?, command lines: [String]? = nil) -> Bool {
        guard let status else { return false }
        guard let subject, let name = status.firstRange(of: ": ") else { return status == ask.message || ends(with: lines ?? []) }
        return status[name.upperBound...].split(whereSeparator: \.isWhitespace) == subject.split(whereSeparator: \.isWhitespace)
    }

    /// Compares only plain characters: the lines are wrapped, and the rest a terminal draws its own way.
    private func ends(with lines: [String]) -> Bool {
        func plain(_ text: String) -> String { String(text.unicodeScalars.filter { (33...126).contains($0.value) }) }
        let shown = plain(lines.joined())
        return !shown.isEmpty && plain(subject ?? "").hasSuffix(shown)
    }

    /// Why Claude Code asks, off its prompt. For another tool than a command that place says what it is.
    func reason(on prompt: PermissionSnapshot?) -> String? { tool.command == nil ? nil : prompt?.reason }

    var asksQuestion: Bool { tool.name == "AskUserQuestion" && !tool.questions.isEmpty }
    var plan: String? { tool.name == "ExitPlanMode" ? tool.new : nil }

    /// What it wants to do, in full: the user decides on this text.
    var detail: String { tool.detail.isEmpty ? tool.name : tool.detail }

    private static func row(_ name: String, _ input: [String: Any], folder: String?) -> ToolRow {
        var row = TranscriptParser.tool(id: "", name: name, input: input)
        switch name {
        case "Bash", "PowerShell":
            row.detail = [(input["description"] as? String).map(PermissionRequest.line), input["command"] as? String].compactMap { $0 }.filter { !$0.isEmpty }.joined(separator: "\n")
        case "Edit", "Write", "MultiEdit", "NotebookEdit", "Read":
            row.detail = name + " " + place(of: row.path ?? "", in: folder)
            // It comes with an empty text for the cell, which is no edit to show.
            if input["edit_mode"] as? String == "delete" { row.new = nil }
        case "WebFetch": row.detail = "Fetch " + (input["url"] as? String ?? "")
        case "WebSearch": row.detail = "Search the web for " + (input["query"] as? String ?? "")
        case "AskUserQuestion", "ExitPlanMode": break
        default:
            // An MCP tool and everything it is called with.
            let call = McpCall.parts(name)
            let title = call.flatMap { call in call.tool.map { McpCall.title(server: call.server, tool: $0) } } ?? name
            row.detail = [title, McpCall.words(input)].filter { !$0.isEmpty }.joined(separator: "\n")
        }
        return row
    }

    /// A file in the session's folder by its place in there. Any other by its whole path, which
    /// is worth noticing.
    static func place(of path: String, in folder: String?) -> String {
        guard let folder, folder.count > 1, path.hasPrefix(folder + "/") else { return path }
        let rest = String(path.dropFirst(folder.count + 1))
        return rest.isEmpty || rest.split(separator: "/").contains("..") ? path : rest
    }

    /// What picking a suggestion will do from now on, with its full reach. nil for one omux can't
    /// put into words: it is left out rather than offered under a vague name.
    static func title(of update: [String: Any]) -> String? {
        let reach: String
        switch update["destination"] as? String {
        case "session": reach = "for this session"
        case "localSettings": reach = "in this project"
        case "projectSettings": reach = "in this project, for everyone who uses it"
        case "userSettings": reach = "in all projects"
        default: return nil
        }
        switch update["type"] as? String {
        case "addRules":
            guard update["behavior"] as? String == "allow", let rules = update["rules"] as? [[String: Any]], !rules.isEmpty else { return nil }
            var names: [String] = []
            for rule in rules {
                guard let tool = rule["toolName"] as? String else { return nil }
                names.append((rule["ruleContent"] as? String).map { "\(tool)(\($0))" }
                    ?? McpCall.parts(tool).map { call in call.tool.map { "\($0) from \(call.server)" } ?? "every tool of \(call.server)" } ?? tool)
            }
            return "Always allow \(names.joined(separator: ", ")) \(reach)"
        case "setMode":
            switch update["mode"] as? String {
            case "acceptEdits": return "Allow all edits \(reach)"
            case "auto": return "Switch to auto mode \(reach)"
            default: return nil
            }
        case "addDirectories":
            guard let folders = update["directories"] as? [String], !folders.isEmpty else { return nil }
            return "Allow access to \(folders.map(\.tildeAbbreviated).joined(separator: ", ")) \(reach)"
        default: return nil
        }
    }
}

/// What Claude Code is told when the user turns something down. Every text begins as its own does
/// in the terminal: by that the chat knows a refusal from a failure, and shows of it only what
/// the user said.
enum Refusal {
    /// A tool of the session itself, or of an agent, which goes on without it.
    case tool, agentTool
    case plan
    case question
    /// Any of them, with what to do instead.
    case saying(String)

    var decision: ClaudeHook.Decision {
        switch self {
        case .tool: Self.deny(". Wait for them to say what to do instead.", stop: true)
        case .agentTool: Self.deny(". Go on without it, or finish and report what you needed it for.")
        case .plan: Self.deny(" yet: they want to keep planning. Wait for them to say what should change.", stop: true)
        case .question: Self.deny(" yet: they want to talk about it before choosing. Ask them what is unclear, in plain text.")
        case .saying(let words): Self.deny(" as it is. To tell you how to proceed, the user said: " + words)
        }
    }

    private static func deny(_ rest: String, stop: Bool = false) -> ClaudeHook.Decision {
        .deny(message: "The user doesn't want to proceed with this" + rest, stop: stop)
    }
}

/// What is being written on a plan's card. The card goes when another session is opened; this stays.
final class PlanNote: ObservableObject {
    @Published var text = ""
}

/// What one session's Claude Code has told omux itself.
@MainActor
final class ClaudeLink: ObservableObject {
    struct Live: Equatable {
        let message: String
        var text: String
        /// The turn it belongs to is over.
        var ended = false
    }

    /// Oldest first. Claude Code asks one at a time, but a background agent can ask meanwhile.
    @Published private(set) var requests: [ClaudeRequest] = [] { didSet { onRequests?() } }
    /// The last request, just answered. Its card stays, without working, until Claude Code has gone
    /// on: so long its prompt is still on the screen, and read from there it would be there to
    /// answer once more.
    @Published private(set) var answered: ClaudeRequest? { didSet { onRequests?() } }
    /// One answered just now whose card didn't stay: its prompt wasn't on the screen, or another came next.
    private var passed: ClaudeRequest?
    /// Claude Code got an answer and still asks: in auto mode it can leave the decision to its own prompt.
    @Published private(set) var again = false
    /// Something is asked, or isn't any more.
    var onRequests: (() -> Void)?
    /// The reply being written, as far as Claude Code has shown it.
    @Published private(set) var live: Live?
    /// A message Claude Code hasn't confirmed taking.
    @Published private(set) var unconfirmed: String?
    /// The tokens this session's model can hold, by Claude Code's own account.
    @Published private(set) var window: Int?
    @Published private(set) var questions: ClaudeInput?
    let planNote = PlanNote()
    /// What MCP servers ask the user for, in the order Claude Code shows it.
    @Published private(set) var forms: [ClaudeForm] = []
    var form: ClaudeForm? { forms.first }
    /// Claude Code has spoken since the session's terminal started: its hooks are on.
    private(set) var connected = false
    /// When Claude Code last said that it is up. It takes messages from that moment on.
    private(set) var startedAt: Date?
    /// When it last took a message.
    private(set) var tookAt: Date?
    /// A message typed now would be lost: Claude Code hasn't taken the one before yet, or is just
    /// settling into the turn that one started.
    var settling: Bool { !expected.isEmpty || tookAt.map { Date().timeIntervalSince($0) < 0.5 } ?? false }

    /// The rounds a goal may take. Counted here rather than from the transcript, which isn't read
    /// while the session is out of sight.
    struct Goal: Equatable {
        let limit: Int
        private(set) var rounds = 0
        private(set) var reached = false
        /// Checked, and nothing came after it yet.
        private var rests = false

        init(limit: Int) { self.limit = limit }
        mutating func startOver() { self = .init(limit: limit) }
        mutating func ended() { rounds += 1; rests = true }
        /// Claude Code hears of something that isn't the user's, as when a background agent reports:
        /// the rounds go on, unless the goal was met or given up with the last check.
        mutating func heard() { if rests { startOver() } else { reached = false } }
        /// Claude Code went on after a round, so the goal wasn't met. True once, when that was the last one.
        mutating func wentOn() -> Bool {
            rests = false
            guard !reached, rounds >= limit else { return false }
            reached = true
            return true
        }
    }
    @Published var goal: Goal?
    var onGoalLimit: (() -> Void)?
    var onUnconfirmed: ((String) -> Void)?
    /// What Claude Code really runs on: it can change by itself, when a model is overloaded or refuses.
    /// nil from another choice until it says so again.
    @Published private(set) var model: String?
    @Published private(set) var effort: String?
    /// What it goes back to after a turn that has its own: a command or a skill can name a model and
    /// an effort, and "ultrathink" asks for more.
    private var usual: (model: String?, effort: String?)?
    /// From a message to the end of its turn.
    private var inTurn = false
    /// Another model or effort was chosen in this turn, whose events can still tell of the one before.
    private var chosen = false
    /// The conversation Claude Code is on, and its file: another one after /clear, /branch and /resume.
    var onConversation: ((String, String?) -> Void)?
    private var conversation: String?
    /// The one the Claude Code in the front of the terminal was last seen on.
    var followed: String?
    /// The command the last turn left running, a server or a watcher. Claude Code calls that
    /// working; for the user the turn is over.
    private(set) var background: String?
    var onBackground: (() -> Void)?

    private var replies: [UUID: HeldReply] = [:]
    private var expected: [(id: UUID, text: String)] = []

    /// The one to answer now, and the one whose card is up.
    var request: ClaudeRequest? { answered == nil ? requests.first : nil }
    var shown: ClaudeRequest? { answered ?? requests.first }

    // MARK: Events

    /// The goal wasn't met and Claude Code goes on: known from the transcript while it is read,
    /// and otherwise from the next thing Claude Code does.
    func goalWentOn() {
        if goal?.wentOn() == true { onGoalLimit?() }
    }

    func receive(_ event: String, _ payload: [String: Any], reply: HeldReply? = nil) {
        connected = true
        let agent = payload["agent_id"] != nil
        if !agent, let context = payload["context_window"] as? [String: Any], let size = context["context_window_size"] as? Int, size > 0, size != window {
            window = size
        }
        // A copy that /fork put to work in the background reports here as well.
        let session = payload["session_id"] as? String, own = !agent && (followed ?? session) == session
        if !agent, ["SessionStart", "UserPromptSubmit"].contains(event), let session {
            // Another conversation has no goal, or its own; a branch goes on with the one it came from.
            if conversation != nil, conversation != session, session != followed, payload["source"] as? String != "fork" { goal = nil }
            conversation = session
            onConversation?(session, payload["transcript_path"] as? String)
        }
        if own {
            if again { again = false }
            if !chosen {
                if let now = payload["model"] as? String, now != model { model = now }
                if let now = (payload["effort"] as? [String: Any])?["level"] as? String, now != effort { effort = now }
            }
            if event == "UserPromptSubmit", !inTurn { usual = nil }
            if usual == nil, Self.countsOnce(event, payload) { usual = (model, effort) }
            // The last words of a turn can come after its end, and /clear lets a command run on.
            // Everything else belongs to the next turn.
            if !["MessageDisplay", "SessionStart"].contains(event) {
                let left = event == "Stop" ? Self.leftRunning(payload["background_tasks"]) : nil
                if left != background { background = left; onBackground?() }
                inTurn = !["Stop", "StopFailure"].contains(event)
                if !inTurn { turnEnded() }
            }
        }
        let foreign = event == "UserPromptSubmit" && isForeign(payload["prompt"] as? String)
        if own, goal != nil {
            switch event {
            case "UserPromptSubmit": if foreign { goal?.heard() } else { goal?.startOver() }
            // With work in the background Claude Code puts the check off.
            case "Stop": if (payload["background_tasks"] as? [Any])?.isEmpty != false { goal?.ended() }
            case "MessageDisplay", "PostToolUse", "PostToolUseFailure", ClaudeHook.permission: goalWentOn()
            default: break
            }
        }
        switch event {
        case ClaudeHook.permission:
            guard let request = ClaudeRequest(payload) else { reply?.close(); return }
            if !agent { goneOn() }
            replies[request.id] = reply
            requests.append(request)
            keepQuestions()
            reply?.onGone { [weak self] in self?.drop { $0.id == request.id } }
        case "Elicitation":
            forms.append(ClaudeForm(payload))
        case ClaudeHook.formAnswer:
            guard let at = forms.firstIndex(where: { $0.server == payload["mcp_server_name"] as? String }) else { reply?.close(); return }
            let form = forms.remove(at: at)
            if let answer = form.answer {
                form.answer = nil
                var response = CLIResponse(ok: true)
                response.result = answer
                reply?.send(response)
            } else { reply?.close() }
        case "PostToolUse", "PostToolUseFailure", "PermissionDenied":
            // Answered in the terminal, or by another hook: Claude Code has moved on. Another
            // agent can want the very same command.
            let name = payload["tool_name"] as? String, key = ClaudeRequest.key(payload["tool_input"] as? [String: Any] ?? [:])
            let asker = ClaudeRequest.agentID(payload)
            let done: (ClaudeRequest) -> Bool = { $0.agentID == asker && $0.tool.name == name && ($0.input == key || $0.asksQuestion) }
            if answered.map(done) == true { goneOn() } else { drop(where: done) }
        case "UserPromptSubmit" where !agent:
            if !foreign {
                if !expected.isEmpty { expected.removeFirst() }
                clearUnconfirmed()
            }
            tookAt = Date()
            if live?.ended == true { live = nil }
        case "MessageDisplay" where !agent:
            guard let message = payload["message_id"] as? String, let delta = payload["delta"] as? String else { return }
            if live?.message == message { live?.text += delta } else { live = Live(message: message, text: delta) }
        case "Stop" where !agent, "StopFailure" where !agent:
            live?.ended = true
            goneOn()
            drop { $0.agent == nil }
        case "SessionStart":
            live = nil
            startedAt = Date()
        default: break
        }
    }

    /// Whether a prompt comes from somewhere else than the user. Claude Code puts such ones in
    /// tags: a background agent's report, another session's message.
    private func isForeign(_ prompt: String?) -> Bool {
        guard let typed = prompt.map(TranscriptParser.typed), typed.hasPrefix("<") else { return false }
        let key = TranscriptParser.matchKey(typed)
        return !expected.contains { TranscriptParser.matchKey($0.text) == key }
    }

    /// The user stopped the turn, which no hook of these says: what was written of the reply is all of it.
    func stopped() {
        if live?.ended == false { live?.ended = true }
        if inTurn { turnEnded() }
    }

    /// Another model or effort was chosen: what the hooks said is about the one before.
    func chose(_ command: String) {
        if command == "/model" { model = nil; usual?.model = nil }
        effort = nil; usual?.effort = nil
        chosen = inTurn
    }

    /// Whether what it runs on from here can be for this turn only. The rounds of a goal have nothing of their own.
    private static func countsOnce(_ event: String, _ payload: [String: Any]) -> Bool {
        if event == "PostToolUse" { return payload["tool_name"] as? String == "Skill" }
        guard event == "UserPromptSubmit", let prompt = payload["prompt"] as? String else { return false }
        return prompt.hasPrefix("/") ? !prompt.hasPrefix("/goal") : prompt.localizedCaseInsensitiveContains("ultrathink")
    }

    private func turnEnded() {
        inTurn = false; chosen = false
        if let usual, usual != (model, effort) { (model, effort) = usual }
    }

    /// What goes on after a turn, in a few words. nil when nothing does, or when an agent of Claude
    /// Code's own is among it: then the work isn't done.
    static func leftRunning(_ tasks: Any?) -> String? {
        guard let tasks = tasks as? [[String: Any]], let first = tasks.first,
              tasks.allSatisfy({ ["shell", "monitor", "MCP task"].contains($0["type"] as? String) }) else { return nil }
        let words = (first["command"] ?? first["description"]) as? String ?? "a command"
        let line = words.split(whereSeparator: \.isNewline).first.map(String.init) ?? words
        return (line.count > 80 ? line.prefix(80) + "…" : line) + (tasks.count > 1 ? " and \(tasks.count - 1) more" : "")
    }

    // MARK: Answers

    /// `onScreen`: an agent's request has its prompt on the session's screen, as Claude Code waits
    /// for that agent.
    @discardableResult
    func answer(_ id: UUID, _ decision: ClaudeHook.Decision, onScreen: Bool = false, within limit: Duration = .seconds(1.5)) -> Bool {
        guard answered == nil, let reply = replies[id], let request = requests.first(where: { $0.id == id }) else { return false }
        var response = CLIResponse(ok: true)
        response.result = decision.encoded
        reply.send(response)
        replies[id] = nil
        // With another one waiting that is next, and it is answered by itself, whatever the screen shows.
        if requests.count == 1, request.agent == nil || onScreen {
            answered = request
            if questions?.request == id { questions?.sending = true }
        } else { passed = request }
        Task { @MainActor [weak self] in
            try? await Task.sleep(for: limit)
            guard let self else { return }
            if self.passed?.id == id { self.passed = nil }
            guard self.answered?.id == id else { return }
            self.goneOn()
            self.again = true
        }
        drop { $0.id == id }
        return true
    }

    /// The session's status says what is asked on its screen.
    func asks(_ status: String?) {
        if passed?.isOnScreen(status) == true { again = true }
    }

    /// Claude Code has taken the answer, or asks something else.
    func goneOn() {
        if again { again = false }
        guard answered != nil else { return }
        answered = nil
        keepQuestions()
    }

    enum FormAnswer { case taken, stillOpen, lost }

    /// Hands Claude Code omux's answer to a form. It asks for it once its own dialog is closed,
    /// through a hook it waits ten seconds for. `stillOpen` leaves the answer to that dialog;
    /// after `lost` there is none any more, and the server takes it that the user cancelled.
    func answer(_ form: ClaudeForm, with answer: String, within limit: Duration = .seconds(10),
                dialog: () -> [String]?, escape: () -> Void) async -> FormAnswer {
        form.answer = answer
        let end = ContinuousClock.now + limit
        func waits() -> Bool { form.answer != nil && .now < end && forms.contains { $0 === form } }
        func pause() async { try? await Task.sleep(for: .milliseconds(40)) }
        var open = dialog()
        let shown = open != nil
        while waits(), let before = open {
            escape()
            // Not a second time on what hasn't changed: a busy Claude Code may not have read the
            // key yet, and once the dialog is closed it would stop the turn.
            repeat { await pause() } while waits() && dialog() == before
            // An open list in the dialog took that one for itself. With another form waiting it is
            // that one's dialog by now, which can ask the very same.
            await pause()
            open = forms.count > 1 ? nil : dialog()
        }
        while shown, waits() { await pause() }
        if form.answer == nil { return .taken }
        form.answer = nil
        guard shown, dialog() == nil else { return .stillOpen }
        clearForms { $0 === form }
        return .lost
    }

    private func clearForms(where matches: (ClaudeForm) -> Bool = { _ in true }) {
        if forms.contains(where: matches) { forms.removeAll(where: matches) }
    }

    /// The session was blocked until then: what it had asked by that time has been answered
    /// elsewhere. What it asked since stands, as in auto mode it can wait without being blocked, and
    /// so does what its background agents want. The status and the hooks come on separate ways: a
    /// request from just before may be newer than the status, and nobody answers one that fast.
    func settle(blockedUntil end: Date = Date()) {
        let old = { (received: Date) in end.timeIntervalSince(received) > 0.3 }
        drop { $0.agent == nil && old($0.received) }
        clearForms { old($0.received) && !$0.sending }
    }

    func drop(where matches: (ClaudeRequest) -> Bool) {
        let gone = requests.filter(matches)
        guard !gone.isEmpty else { return }
        for request in gone { replies.removeValue(forKey: request.id)?.close() }
        requests.removeAll { request in gone.contains { $0.id == request.id } }
        keepQuestions()
    }

    /// The first question asked keeps what was chosen and written for it, and so does a plan.
    private func keepQuestions() {
        if !planNote.text.isEmpty, answered?.plan == nil, !requests.contains(where: { $0.plan != nil }) { planNote.text = "" }
        let asked = answered?.asksQuestion == true ? answered : requests.first(where: \.asksQuestion)
        if questions?.request != asked?.id { questions = asked.map { ClaudeInput($0) } }
    }

    func reset() {
        goneOn()
        drop { _ in true }
        clearForms()
        connected = false; startedAt = nil; tookAt = nil; live = nil; unconfirmed = nil; window = nil; expected = []; background = nil; model = nil; effort = nil
        usual = nil; inTurn = false; chosen = false; followed = nil
        // The goal comes back with its conversation.
        goal?.startOver()
    }

    // MARK: Receipts

    /// A message was typed into Claude Code; it says so itself when it has taken it.
    func expect(_ text: String, within limit: Duration = .seconds(5)) {
        guard connected, Self.confirms(text) else { return }
        let id = UUID()
        expected.append((id, text))
        Task { @MainActor [weak self] in
            try? await Task.sleep(for: limit)
            guard let self, let index = self.expected.firstIndex(where: { $0.id == id }) else { return }
            let text = self.expected.remove(at: index).text
            self.unconfirmed = text
            self.onUnconfirmed?(text)
        }
    }

    func isExpecting(_ text: String) -> Bool { expected.contains { $0.text == text } }

    /// It is known not to have arrived. False when it was taken, or isn't one that is confirmed.
    func dropExpected(_ text: String) -> Bool {
        guard let index = expected.firstIndex(where: { $0.text == text }) else { return false }
        expected.remove(at: index)
        return true
    }

    /// The message did arrive, and Claude Code's hooks didn't say so: nothing waits for them, and
    /// omux reads the screen as without them, until one speaks again.
    func wentSilent() {
        connected = false; expected = []; live = nil
        clearUnconfirmed()
    }

    /// Dealt with: nothing is left to say about it.
    func clearUnconfirmed() { if unconfirmed != nil { unconfirmed = nil } }

    /// Commands Claude Code runs by itself aren't reported as messages.
    static func confirms(_ text: String) -> Bool { !TranscriptParser.isCommand(text) && !text.hasPrefix("!") }
}

@MainActor
final class ClaudeHooks {
    static let shared = ClaudeHooks()
    private var links: [UUID: ClaudeLink] = [:]
    /// A session's Claude Code asks something, or doesn't any more.
    var onRequests: ((UUID) -> Void)?
    /// A session's goal used up its rounds and Claude Code went on: it has to be stopped.
    var onGoalLimit: ((UUID) -> Void)?
    /// Claude Code hasn't said that it took a message.
    var onUnconfirmed: ((UUID, String) -> Void)?
    /// Claude Code says which conversation a session is on, and its file.
    var onConversation: ((UUID, String, String?) -> Void)?
    /// A turn left a command running, or the session works again.
    var onBackground: ((UUID) -> Void)?

    func link(_ id: UUID) -> ClaudeLink {
        if let link = links[id] { return link }
        let link = ClaudeLink()
        link.onRequests = { [weak self] in self?.onRequests?(id) }
        link.onGoalLimit = { [weak self] in self?.onGoalLimit?(id) }
        link.onUnconfirmed = { [weak self] text in self?.onUnconfirmed?(id, text) }
        link.onConversation = { [weak self] in self?.onConversation?(id, $0, $1) }
        link.onBackground = { [weak self] in self?.onBackground?(id) }
        links[id] = link
        return link
    }

    func existing(_ id: UUID) -> ClaudeLink? { links[id] }

    func receive(_ request: CLIRequest, for id: UUID, reply: HeldReply?) {
        guard let event = request.name, let text = request.text,
              let payload = try? JSONSerialization.jsonObject(with: Data(text.utf8)) as? [String: Any] else { reply?.close(); return }
        if event == ClaudeHook.permission, let reply, Handoffs.isRead(payload, in: id) {
            // The user chose this agent to go on with the conversation, which is all that is in it.
            var response = CLIResponse(ok: true)
            response.result = ClaudeHook.Decision.allow(permissions: nil, answers: nil).encoded
            reply.send(response)
            return
        }
        link(id).receive(event, payload, reply: reply)
    }

    /// The session's status left "blocked", or its turn ended. Claude Code lets go of a request
    /// that was answered in its terminal, so this is for one it forgot. From one prompt to the next
    /// the status can go through "working": only once it has stayed that way is nothing asked any more.
    func settle(_ id: UUID, stillBlocked: @escaping @MainActor () -> Bool) {
        guard let link = links[id] else { return }
        let end = Date()
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.2) { [weak link] in
            if !stillBlocked() { link?.settle(blockedUntil: end) }
        }
    }

    /// The session's terminal started over or ended.
    func reset(_ id: UUID) { links[id]?.reset() }
    func forget(_ id: UUID) { links.removeValue(forKey: id)?.reset() }

    // MARK: The plugin

    /// The first Claude Code with every event the plugin listens to.
    nonisolated static let minimumVersion = [2, 1, 152]

    /// The plugin's folder in the app bundle. One of its hooks names ExitPlanMode only so that /plan
    /// goes to plan mode, and not to a sidebar in the terminal that omux knows nothing of.
    nonisolated static var pluginFolder: String? {
        guard CommandServer.binDirectory != nil, let folder = Bundle.main.resourceURL?.appendingPathComponent("claude-plugin").path,
              FileManager.default.fileExists(atPath: folder + "/hooks/hooks.json") else { return nil }
        return folder
    }

    /// The command with omux's plugin loaded. Untouched when it isn't plainly `claude`, when it
    /// asks for a Claude Code without extras, or when the installed one is too old to know the events.
    nonisolated static func adding(plugin folder: String?, to command: String, version: [Int]?) -> String {
        let words = command.split(whereSeparator: \.isWhitespace)
        guard let folder, words.first == "claude", !words.contains("--bare"), !words.contains("--safe-mode"),
              let version, !version.lexicographicallyPrecedes(minimumVersion) else { return command }
        return command + " --plugin-dir " + Git.quote(folder)
    }

    /// The installed Claude Code's version, read from where it is installed: running it would take
    /// a second. Looked up again off the main thread for the next start, since it updates itself;
    /// the last answer is kept for the sessions omux resumes as it launches.
    nonisolated static func currentVersion() -> [Int]? {
        Task.detached(priority: .utility) {
            guard let version = version(of: ClaudeModels.program()) else { return }
            UserDefaults.standard.set(version.map(String.init).joined(separator: "."), forKey: Prefs.claudeVersion)
        }
        if let lastVersion { return lastVersion }
        // The shell's PATH isn't read yet, and reading it takes too long for a session to wait on.
        let usual = [NSHomeDirectory() + "/.local/bin/claude", "/opt/homebrew/bin/claude", "/usr/local/bin/claude"]
        return usual.lazy.compactMap { version(of: URL(fileURLWithPath: $0).resolvingSymlinksInPath()) }.first
    }

    /// The version found when a session last started, without looking again: for a view to ask.
    nonisolated static var lastVersion: [Int]? { UserDefaults.standard.string(forKey: Prefs.claudeVersion).flatMap(numbers) }

    nonisolated static func version(of program: URL?) -> [Int]? {
        guard let program else { return nil }
        // …/claude/versions/2.1.358, or the app inside …/bundles/2.1.358@2e91923b…/claude.app.
        for part in program.pathComponents.reversed() {
            if let version = numbers(String(part.prefix { $0 != "@" })) { return version }
        }
        let package = program.deletingLastPathComponent().appendingPathComponent("package.json")
        guard let data = try? Data(contentsOf: package),
              let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any], let version = object["version"] as? String else { return nil }
        return numbers(version)
    }

    private nonisolated static func numbers(_ text: String) -> [Int]? {
        let parts = text.split(separator: ".").map { Int($0) }
        return parts.count == 3 && !parts.contains(nil) ? parts.compactMap { $0 } : nil
    }
}
