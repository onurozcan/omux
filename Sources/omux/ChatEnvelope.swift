import Foundation
import OmuxCore

/// What the chat's page gets besides the conversation: who answers, how the turn stands and which
/// agents are at work. The Mac's own page and the phone's are told the same. It travels apart from
/// the blocks, so a status tick doesn't resend them.
struct ChatEnvelope: Encodable {
    struct Status: Encodable { var state: String; var detail: String?; var since: Int?; var workedFor: String?; var live: String?; var readsMidTurn = false }
    struct Agent: Encodable {
        var id: String
        var description: String
        var activity: String
        var elapsed: String
        var finished: Bool
        var blocked: Bool
        /// Started in the latest turn, whose step for it may not be saved yet.
        var fresh: Bool
        var codex = false
        var gemini = false
    }
    struct Summary: Encodable { var started: Int?; var turns: Int; var files: Int; var branch: String?; var tokensOut: Int }
    /// Who answers: names the replies in the chat layout.
    var agent: String
    var agentName: String
    var summary: Summary?
    var status: Status?
    /// The agent's turn isn't over, also while it waits for the user and the page shows no status.
    var going: Bool
    /// Messages that wait are on the compose box, not on the page.
    var queueElsewhere = false
    var notice: String?
    var truncated: Bool
    var agents: [Agent]
    /// The session's folder is a Git checkout, so the Changes tab has something to show.
    var git = false
    /// The last turn's line has the way to a commit.
    var commit = false
    /// The first message that can be gone back to, and the first block that goes while that is asked.
    var back: Int?
    var leaving: Int?

    /// The turn as whoever shows it has followed it.
    struct Turn {
        var workingSince: Date?
        /// When the turn began that is over, while its reply isn't in the conversation yet.
        var heldSince: Date?
        var replyPending = false
        /// The reply being written, ahead of the conversation.
        var live: String?
        /// The API fails and Claude Code tries again, in its own words.
        var retrying: String?
    }

    @MainActor
    init(_ model: SessionTranscript, provider: SessionProvider, runtime: TabRuntime, turn: Turn, branch: String?, agents listed: [BackgroundAgent]) {
        let hooks = ClaudeHooks.shared.link(model.tabID)
        let isAgent = provider.isAgent
        var status: Status?
        // Decided here and not once the state has changed: a page told "done" and then "working"
        // folds the turn's steps, opens them and folds them again. `workingSince` still being set
        // means the change to done hasn't been handled yet.
        let awaited = runtime.statusState == .done && provider == .claude && !Self.replyLanded(model) && (turn.replyPending || turn.workingSince != nil)
        // A message taken while the agent works opens a turn of its own on the page: each has its
        // own time, and ends with the time it counted. One it goes on with by itself counts on.
        func since(_ working: Date?) -> Int? {
            let start = provider == .gemini ? model.lastPrompt ?? working
                : model.rested > 0 ? model.lastPrompt?.addingTimeInterval(model.rested) : [working, model.lastPrompt].compactMap { $0 }.max()
            return start.map { Int($0.timeIntervalSince1970 * 1000) }
        }
        let asksFirst = runtime.asks?.isStart == true
        if isAgent, asksFirst { status = .init(state: "blocked") }
        else if isAgent, runtime.wants == nil {
            switch runtime.statusState {
            // In auto mode Claude Code can wait for an answer while its terminal says that it works.
            case .working where hooks.shown == nil || hooks.shown?.agent != nil:
                status = .init(state: "working", detail: turn.retrying ?? runtime.statusDetail, since: since(turn.workingSince), live: turn.live,
                               readsMidTurn: provider == .claude || provider == .codex && CodexManager.shared.canSend(model.tabID))
            case .done where awaited:
                status = .init(state: "working", since: since(turn.workingSince ?? turn.heldSince), live: turn.live)
            case .done:
                status = .init(state: "done", detail: runtime.statusKind == TabRuntime.background ? runtime.statusDetail : nil, workedFor: model.worked, live: turn.live)
            case .blocked where runtime.awaitsQuestion:
                status = .init(state: "blocked")
            case .blocked where provider != .codex && !runtime.awaitsPermission && hooks.shown?.plan == nil
                && model.pendingTool.map({ !["ExitPlanMode", "AskUserQuestion"].contains($0.name) }) ?? true:
                status = .init(state: "blocked", detail: runtime.statusDetail ?? runtime.statusKind)
            case .error:
                status = .init(state: "error", detail: runtime.statusDetail)
            case .idle where runtime.statusKind == "interrupted" && !model.endsWithInterruption:
                status = .init(state: "interrupted")
            default:
                if runtime.exited, !model.blocks.isEmpty { status = .init(state: "stopped") }
            }
        }
        agents = Self.runs(of: listed) + listed.filter { $0.run == nil }.map { agent in
            Agent(id: agent.id, description: agent.name, activity: agent.label, elapsed: agent.elapsed,
                  finished: agent.finished, blocked: agent.blocked, fresh: !agent.finished && Self.isFresh(agent, in: model),
                  codex: provider == .codex, gemini: provider == .gemini)
        }
        if model.promptCount >= 1 {
            summary = .init(started: model.firstPrompt.map { Int($0.timeIntervalSince1970 * 1000) }, turns: model.promptCount,
                            files: model.filesTouched.count, branch: branch, tokensOut: model.totalOut)
        }
        agent = provider.rawValue
        agentName = provider.label
        self.status = status
        going = isAgent && !runtime.exited && (awaited || asksFirst || runtime.statusState == .working || runtime.statusState == .blocked)
        notice = model.blocks.isEmpty ? model.notice : nil
        truncated = model.truncated
    }

    var json: String {
        let encoder = JSONEncoder()
        // In one order: the page draws anew when this text is another one.
        encoder.outputFormatting = .sortedKeys
        let data = (try? encoder.encode(self)) ?? Data("{}".utf8)
        return String(decoding: data, as: UTF8.self)
    }

    /// The whole of what the page draws: this object, with the blocks and the session as its first members.
    /// With a stamp the page keeps it for later: see `RemoteStamp`.
    static func page(blocks: String?, session: UUID, _ envelope: String, stamp: String? = nil) -> String {
        "{\"blocks\":" + (blocks ?? "null") + ",\"session\":\"\(session.uuidString)\"," + (stamp.map { "\"stamp\":\($0)," } ?? "") + envelope.dropFirst()
    }

    /// The workflows at work, each as one line at the step that started it: their agents come and go.
    private static func runs(of agents: [BackgroundAgent]) -> [Agent] {
        Dictionary(grouping: agents.filter { $0.run != nil }) { $0.run! }.sorted { $0.key.started < $1.key.started }.map { run, team in
            .init(id: run.id, description: run.name, activity: "\(team.count) running" + (run.done > 0 ? ", \(run.done) done" : ""),
                  elapsed: run.elapsedText, finished: false, blocked: team.contains(where: \.blocked), fresh: false)
        }
    }

    /// Whether an agent no step on the page names belongs to the latest turn. One from an earlier
    /// turn can run for hours: it isn't about what was asked since.
    @MainActor private static func isFresh(_ agent: BackgroundAgent, in model: SessionTranscript) -> Bool {
        switch agent {
        case .claude(let a): model.lastPrompt.map { a.started >= $0.addingTimeInterval(-2) } ?? false
        case .codex(let a): !model.truncated && !model.blocks.contains { $0.agentIDs.contains(a.id) }
        case .gemini: true
        }
    }

    // MARK: The reply

    /// Whether the turn's reply is in the conversation: its record follows a moment after the agent is done.
    @MainActor static func replyLanded(_ model: SessionTranscript) -> Bool {
        model.blocks.last { [.user, .assistant, .tools, .thinking].contains($0.kind) }?.kind == .assistant
    }

    /// Whether the last reply in the conversation is this one.
    @MainActor static func recorded(_ text: String, in model: SessionTranscript) -> Bool {
        TranscriptPanel.isRecorded(text, last: model.blocks.last { $0.kind == .assistant }?.text)
    }
}
