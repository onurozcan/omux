import Foundation

/// Live, non-persisted state of one terminal tab.
public struct TabRuntime: Equatable {
    public var provider: SessionProvider?
    public var agentConnected = false
    /// When Codex's app-server took the session and its TUI command was typed.
    public var agentConnectedAt: Date?
    /// Codex's TUI has drawn its prompt (its first idle status line), so it takes input.
    public var tuiReady = false
    public var title = ""
    public var cwd: String?
    public var hasActivity = false
    /// When the session last did something: output, a status change, a bell.
    public var lastActivity: Date?
    public var needsAttention = false
    public var exited = false
    /// A program (e.g. claude) is running in the shell, as opposed to an idle prompt.
    public var busy = false
    public var statusState: StatusState? {
        didSet {
            switch statusState {
            case .working: if workingSince == nil { workingSince = Date() }
            case .blocked: break
            default: workingSince = nil
            }
        }
    }
    /// When the agent began what it is at, also while it waits for an answer about it.
    public private(set) var workingSince: Date?
    public var statusDetail: String?
    /// Why a blocked program waits: permission, question or auth.
    public var statusKind: String?
    /// The kind of a turn that is over but left a command running; `statusDetail` names it.
    public static let background = "background"
    /// OSC 7501 records other than the root, e.g. Claude Code's subagents.
    public var statusChildren: [StatusChild] = []
    /// What Claude Code asks omux itself. It stands whatever the terminal reports: a background
    /// agent waits for its answer without a word there, while the session works on.
    public var asks: Ask?
    /// What a program here wants from omux itself, such as a shell, that its agent's own rules don't
    /// cover. It stands until the user has answered, whatever the agent reports meanwhile.
    public var wants: Ask?
    /// Claude Code was seen working without permission prompts. Only a session that was started
    /// so can go back to it.
    public var skipsPrompts = false

    /// In the terminal's words for it: "permission", "approve Bash: npm test".
    public struct Ask: Equatable, Sendable {
        public let kind: String
        public let message: String
        public init(kind: String, message: String) { self.kind = kind; self.message = message }
        public static let plan = Ask(kind: "permission", message: "approve plan")
        /// Read from its screen while it starts: whether to use a new server, or trust the folder.
        public static func start(_ message: String) -> Ask { Ask(kind: "start", message: message) }
        public var isStart: Bool { kind == "start" }
    }

    /// The state to show, and why it waits. `statusState` is the terminal's own, which says
    /// whether it takes a message now.
    public var shownState: StatusState? { asks == nil && wants == nil ? statusState : .blocked }
    public var shownKind: String? { wants?.kind ?? asks?.kind ?? statusKind }
    public var shownDetail: String? { wants?.message ?? asks?.message ?? statusDetail }

    public init(provider: SessionProvider? = nil, agentConnected: Bool = false, agentConnectedAt: Date? = nil, tuiReady: Bool = false,
                title: String = "", cwd: String? = nil, hasActivity: Bool = false, lastActivity: Date? = nil, needsAttention: Bool = false,
                exited: Bool = false, busy: Bool = false, statusState: StatusState? = nil, statusDetail: String? = nil,
                statusKind: String? = nil, statusChildren: [StatusChild] = []) {
        self.provider = provider; self.agentConnected = agentConnected; self.agentConnectedAt = agentConnectedAt; self.tuiReady = tuiReady
        self.title = title; self.cwd = cwd; self.hasActivity = hasActivity; self.lastActivity = lastActivity
        self.needsAttention = needsAttention; self.exited = exited; self.busy = busy; self.statusState = statusState
        self.statusDetail = statusDetail; self.statusKind = statusKind; self.statusChildren = statusChildren
    }

    /// A new terminal runs: nothing the one before it reported still holds.
    public mutating func started(_ provider: SessionProvider, in directory: String?) {
        self.provider = provider; agentConnected = false; agentConnectedAt = nil; tuiReady = false
        exited = false; cwd = directory; title = ""; skipsPrompts = false; asks = nil; wants = nil
        statusState = nil; statusKind = nil; statusDetail = nil; statusChildren = []
    }

    public enum StatusState: String, Sendable { case idle, working, done, blocked, error }

    /// The state without what changes many times a turn: the status wording, the subagent
    /// records, the window title and the time of the last sign of life. Two states equal in this
    /// look the same to everything but the session's own views.
    public var coarse: TabRuntime {
        var copy = self
        copy.statusDetail = nil; copy.statusChildren = []; copy.title = ""; copy.lastActivity = nil; copy.workingSince = nil
        return copy
    }

    public struct StatusChild: Equatable, Sendable {
        public let id: String
        public let state: StatusState?
        public let kind: String?
        public let message: String?
        public let title: String?
        public init(id: String, state: StatusState?, kind: String?, message: String?, title: String?) {
            self.id = id; self.state = state; self.kind = kind; self.message = message; self.title = title
        }
    }

    /// Claude Code is waiting on a tool permission, which Allow/Deny can answer. It reports plan
    /// approval and peer messages as "permission" too, but their first option isn't a plain
    /// yes; a tool prompt's message reads "approve <Tool>: …", or just "permission prompt" when
    /// it has no description for the call, as with some long Bash commands. A tool of an MCP
    /// server reads "approve <server> - <tool> (MCP)", where the server's name can have spaces.
    public var awaitsPermission: Bool {
        if wants != nil { return true }
        if let asks { return asks.kind == "permission" && asks != .plan }
        guard statusState == .blocked else { return false }
        if provider == .codex, statusKind == "approval" { return true }
        guard statusKind == "permission" else { return false }
        guard provider != .codex, provider != .gemini, let message = statusDetail else { return true }
        if message.hasPrefix("approve AskUserQuestion:") || message.hasPrefix("approve ExitPlanMode:") { return false }
        if message.hasPrefix("approve message from ") { return false }
        return message == "permission prompt" || message.range(of: #"^approve ([\w-]+: |.+ - \S+ \(MCP\)(: |$))"#, options: .regularExpression) != nil
    }

    /// Attention goes with what is shown: wanted while the session waits for the user, or when it
    /// has finished or failed, with nobody looking, and over once it was answered.
    public mutating func attend(from before: StatusState?, watched: Bool) {
        let now = shownState
        if before == .blocked, now != .blocked { needsAttention = false }
        // A state that is only reported again was seen, or not, before.
        if !watched, now == .blocked || now != before && (now == .done || now == .error) { needsAttention = true }
    }

    /// Before its first text chunk, Claude can acknowledge Escape with just
    /// an idle status. Wait for that acknowledgement and retain it across
    /// repeated idle reports. A real completion or error always wins.
    public func reportedKind(_ kind: String?, for state: StatusState?) -> String? {
        guard provider == .claude, kind == nil else { return kind }
        if state == .working, statusKind == "interrupting" { return "interrupting" }
        if state == .idle, statusKind == "interrupting" || statusKind == "interrupted" { return "interrupted" }
        return kind
    }

    public func statusLine(showFolder: Bool = true) -> String? {
        if let s = shownState {
            switch s {
            case .blocked where wants != nil: return wants?.message
            // The Claude hook describes the first question, even on later pages.
            case .blocked where provider == .claude && shownKind == "question": return "Waiting for your answer"
            case .blocked where shownDetail == Ask.plan.message || shownDetail?.hasPrefix("approve ExitPlanMode:") == true: return "Plan ready to review"
            case .blocked:
                // Claude Code's hook says "approve Bash: npm test"; what it is about is enough here.
                guard let asked = shownDetail ?? shownKind, asked != "permission prompt", asked != "permission" else { return "Needs you" }
                return "Needs you · " + (asked.hasPrefix("approve ") ? String(asked.dropFirst("approve ".count)) : asked)
            case .working: return statusDetail.map { "Working · \($0)" } ?? "Working…"
            case .done where statusKind == Self.background: return "Done · still running: \(statusDetail ?? "a command")"
            case .done: return "Done"
            case .error: return statusDetail.map { "Error · \($0)" } ?? "Error"
            case .idle where statusKind == "interrupted": return "Interrupted"
            case .idle: break
            }
        }
        if exited { return "Stopped" }
        if !title.isEmpty { return title }
        if showFolder, let cwd { return cwd.tildeAbbreviated }
        return nil
    }
}
