import AppKit
import SwiftUI

/// Snapshot the exact additions before asking the user. Reading the source
/// again after confirmation could import a different set of commands.
struct MCPImportPlan {
    struct Entry {
        let name: String
        let preview: String
        let arguments: [String]
    }
    let entries: [Entry]
    let skipped: [String]

    init(_ servers: [(name: String, server: [String: Any])]) {
        var entries = [Entry](), skipped = [String]()
        for (name, server) in servers {
            guard AgentConfig.validName(name) else { skipped.append("Invalid server name"); continue }
            // Codex CLI takes environment values in process arguments. Never
            // copy these, or silently drop credentials and import a broken server.
            if ["env", "headers"].contains(where: { key in
                server[key] != nil && (server[key] as? [String: Any])?.isEmpty != true
            }) {
                skipped.append("\(name) · environment variables or headers")
                continue
            }
            let base = ["mcp", "add", name]
            if let url = server["url"] as? String, Self.validAddress(url) {
                entries.append(Entry(name: name, preview: url, arguments: base + ["--url", url]))
            } else if server["url"] == nil, let command = server["command"] as? String,
                      let args = (server["args"] ?? [String]()) as? [String] {
                let words = [command] + args
                let preview = AgentConfig.mcpCommandPreview(words)
                guard AgentConfig.mcpCommand(preview) == words else {
                    skipped.append("\(name) · invalid command")
                    continue
                }
                entries.append(Entry(name: name, preview: preview, arguments: base + ["--"] + words))
            } else {
                skipped.append("\(name) · unsupported configuration")
            }
        }
        self.entries = entries
        self.skipped = skipped
    }

    static func validAddress(_ text: String) -> Bool {
        guard text.range(of: "${", options: .literal) == nil,
              !text.unicodeScalars.contains(where: { CharacterSet.controlCharacters.contains($0) || CharacterSet.whitespacesAndNewlines.contains($0) }),
              let url = URLComponents(string: text), let scheme = url.scheme?.lowercased(), ["http", "https"].contains(scheme),
              let host = url.host, !host.isEmpty, url.user == nil, url.password == nil else { return false }
        return true
    }

    var review: String {
        var lines = entries.map { "\($0.name)\n\($0.preview)" }
        if !skipped.isEmpty { lines.append("Skipped · configure separately\n" + skipped.joined(separator: "\n")) }
        return lines.joined(separator: "\n\n")
    }
}

// The transcript view: a session's conversation as chat, with a compose box that types
// into the terminal. The page is WebKit (TranscriptWebView); the cards that answer the agent
// (TranscriptCards.swift) and the compose box (TranscriptCompose.swift) are native.

struct TranscriptPanel: View {
    @EnvironmentObject var store: Store
    @Environment(\.openSettings) private var openSettings
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @ObservedObject private var codex = CodexManager.shared
    @ObservedObject private var agents = BackgroundAgents.shared
    /// What Claude Code tells omux itself; quiet for other agents.
    @ObservedObject private var hooks: ClaudeLink
    @StateObject private var model: SessionTranscript
    let tabID: UUID
    let name: String
    private let initialProvider: SessionProvider
    let theme: Theme
    /// The page this panel draws into; a page outlives the sessions it shows, so switching is a redraw, not a reload.
    let slot: String
    /// Sessions dragged onto the page's edges split the pane, as on a terminal.
    var drop: DropHooks? = nil

    /// The session's provider: the agent running, else what the session is set up for. A shell
    /// becomes an agent session when the agent starts; a stopped agent session stays one.
    private var provider: SessionProvider {
        store.tab(tabID).map(store.transcriptProvider(of:)) ?? initialProvider
    }
    @State private var workingSince: Date?
    /// Messages waiting for the agent, and what the box says: both outlive this view.
    @ObservedObject private var delivery = PromptDelivery.shared
    private var sendNotice: String? {
        get { delivery.notice(tabID) }
        nonmutating set { delivery.say(newValue, tabID) }
    }
    /// The reply as it appears on the terminal, ahead of the transcript file.
    @State private var liveText: String?
    /// The API fails and Claude Code tries again: its own words, for as long as they stand on its screen.
    @State private var retrying: String?
    /// The turn has ended but its reply isn't in the transcript yet: the card stays on Working
    /// until the record lands, so Done never shows over a blank with the text popping in after.
    @State private var replyPending = false
    @State private var replyWait = 0
    @State private var heldSince: Date?
    /// The screen output and transcript version `readLive` last read at.
    @State private var liveRead = ScreenReadMemo<LiveReadKey>()
    private struct LiveReadKey: Equatable { let output: UInt64?; let version: Int }
    /// The page has drawn the conversation; until then a native stand-in shows the tail.
    @State private var pageReady = false
    @AppStorage(Prefs.accent) private var accentChoice = "neutral"
    @AppStorage(Prefs.transcriptFont) private var transcriptFont = ""
    @AppStorage(Prefs.transcriptSize) private var transcriptSize = 12.0
    @AppStorage(Prefs.transcriptWidth) private var transcriptWidth = TranscriptStyle.defaultWidth
    @AppStorage(Prefs.transcriptDensity) private var transcriptDensity = "comfortable"
    @AppStorage(Prefs.transcriptBubbles) private var transcriptBubbles = "tinted"
    @AppStorage(Prefs.transcriptTimestamps) private var transcriptTimestamps = true
    @AppStorage(Prefs.colorBlindPalette) private var colorBlindPalette = false
    @ObservedObject private var inspector = SessionInspector.shared
    private var style: TranscriptStyle {
        TranscriptStyle(accent: accentChoice, font: transcriptFont, size: transcriptSize, width: transcriptWidth,
                        density: transcriptDensity, bubbles: transcriptBubbles, timestamps: transcriptTimestamps, layout: transcriptLayout,
                        readingMode: inspector.layout.focus ? "focus" : "review",
                        colorBlind: colorBlindPalette)
    }
    @AppStorage(Prefs.transcriptLayout) private var transcriptLayout = TranscriptStyle.defaultLayout
    /// This view, to the box under the panes; see `PaneCompose.remove`.
    @State private var routeOwner = UUID()
    /// Whether the project is a git repository, checked once per folder rather than on every redraw.
    @State private var hasGit = false
    /// The folder has changes that aren't committed.
    @State private var uncommitted = false
    @ObservedObject private var commits = CommitDesk.shared
    @ObservedObject private var backs = GoBackDesk.shared

    init(tab: TabItem, provider: SessionProvider, theme: Theme, slot: String, drop: DropHooks? = nil,
         claudeFile: @escaping () -> URL?, claudeFolder: @escaping () -> URL? = { nil }, codexThread: @escaping () -> String?) {
        tabID = tab.id
        name = tab.name
        initialProvider = provider
        self.theme = theme
        self.slot = slot
        self.drop = drop
        hooks = ClaudeHooks.shared.link(tab.id)
        // A page that already loaded for this slot redraws in place: no stand-in needed.
        _pageReady = State(initialValue: TranscriptPages.shared.isLoaded(slot))
        _model = StateObject(wrappedValue: TranscriptModels.shared.model(for: tab, provider: provider, claudeFile: claudeFile, claudeFolder: claudeFolder, codexThread: codexThread))
    }

    private var isAgent: Bool { provider.isAgent }

    var body: some View { WithRuntime(tabID) { _ in sessionBody } }

    /// Drawn again whenever this session's live state changes; see `WithRuntime`.
    @ViewBuilder private var sessionBody: some View {
        let runtime = store.runtime[tabID] ?? TabRuntime()
        let showStart = model.isEmptyConversation &&
            (runtime.statusState == nil || runtime.statusState == .idle || runtime.statusState == .done)
        let ready = pageReady && model.loaded
        VStack(spacing: 0) {
            ZStack {
                TranscriptWebView(slot: slot, model: model, blocksVersion: model.version, envelope: envelope(runtime), theme: theme, style: style,
                                  onClick: select, onDragEdge: drop?.edgeChanged, onDropSession: drop?.dropped, onMessage: handle)
                    .opacity(ready && !showStart ? 1 : 0)
                    .accessibilityHidden(!ready || showStart)
                if showStart {
                    SessionStartView(tabID: tabID)
                } else if !ready {
                    TranscriptStandIn(blocks: model.blocks, notice: model.notice, loading: !model.loaded, steps: transcriptLayout != "chat")
                        .frame(maxWidth: columnWidth)
                        .frame(maxWidth: .infinity)
                        .transition(.opacity)
                        .task(id: model.loaded) {
                            // A page that never reports in shouldn't hide the conversation for good.
                            guard model.loaded else { return }
                            try? await Task.sleep(for: .seconds(4))
                            guard !Task.isCancelled else { return }
                            pageReady = true
                        }
                }
            }
            .animation(reduceMotion ? nil : .easeOut(duration: 0.15), value: ready)
                .onAppear { if runtime.statusState == .working { workingSince = runtime.workingSince ?? Date() } }
                .onChange(of: model.restartAsked) { _, _ in
                    // The user asked Claude Code to restart and it couldn't: omux does it, and the
                    // saved conversation comes back as it was.
                    guard provider == .claude, !(store.runtime[tabID]?.exited ?? true) else { return }
                    store.restart(tabID)
                    sendNotice = "Claude Code couldn't restart under Remote Control; omux restarted it. Run /remote-control to reconnect."
                }
                .onChange(of: runtime.agentConnected) { _, connected in
                    // Codex went away with a prompt still on its way: again once it's back
                    // from its self-update, else back into the box.
                    guard !connected, provider == .codex, !delivery.isWaiting(tabID), model.hasUnsent else { return }
                    let text = model.takeUnsent().joined(separator: "\n\n")
                    if store.isStarting(tabID) {
                        delivery.say("Codex updated itself; sending again once it's back…", tabID, lasts: true)
                        delivery.start(.init(text: text, echoed: false), to: tabID, agent: "Codex", in: store)
                        return
                    }
                    giveBack(text)
                    sendNotice = "Codex quit before taking the prompt. It's back in the box."
                }
                .onChange(of: runtime.statusState) { old, state in
                    if state != .blocked, sendNotice == Self.codexAsks || sendNotice == Self.geminiConnects && store.gemini[tabID]?.ready == true { sendNotice = nil }
                    let stateName = state.map { String(describing: $0) } ?? "none"
                    Timing.mark("status", tabID, stateName + (liveText != nil ? " live" : ""))
                    // Claude Code reports the turn over a moment before it writes the reply's
                    // record. Done waits for the record, briefly, and the last of the reply is
                    // read off the screen meanwhile.
                    if provider == .claude, old == .working, state == .done, !replyLanded {
                        readLive(final: true)
                        heldSince = workingSince
                        replyPending = true
                        replyWait += 1
                        let wait = replyWait
                        DispatchQueue.main.asyncAfter(deadline: .now() + 2.5) { if replyWait == wait { replyPending = false } }
                    } else if state != .done {
                        replyPending = false
                    }
                    workingSince = state == .working ? (workingSince ?? store.runtime[tabID]?.workingSince ?? Date()) : nil
                    if state != .working {
                        retrying = nil
                        // The reply read off the screen stays until its record lands, so the turn
                        // doesn't show Done over a blank before the text; the record replaces it.
                        liveRead.key = nil
                        if liveText != nil {
                            let lingering = liveText
                            DispatchQueue.main.asyncAfter(deadline: .now() + 6) { if liveText == lingering, store.runtime[tabID]?.statusState != .working { liveText = nil } }
                        }
                    }
                    // Idle and staying idle: nothing is waiting in the agent's queue any more.
                    if state != .working, state != .blocked, model.hasQueuedEchoes {
                        DispatchQueue.main.asyncAfter(deadline: .now() + 5) {
                            let now = store.runtime[tabID]?.statusState
                            if now != .working, now != .blocked { model.settleQueue() }
                        }
                    }
                }
                // A line of the reply as Claude Code writes it, without waiting for the next look.
                .onChange(of: hooks.live) { _, live in if live?.ended == false { readLive() } }
                .onChange(of: hooks.unconfirmed) { _, text in
                    if text != nil { sendNotice = Self.unconfirmed } else if sendNotice == Self.unconfirmed { sendNotice = nil }
                }
                .onChange(of: model.version, initial: true) { _, _ in
                    delivery.lookAgain(tabID)
                    if provider == .codex { SessionNames.nameCodex(tabID, from: model.blocks, in: store) }
                    if replyPending, replyLanded { replyPending = false; Timing.mark("reply-shown", tabID) }
                    if liveText != nil, runtime.statusState != .working, !replyPending { liveText = nil }
                }
                .task(id: runtime.statusState == .working) {
                    // While the agent writes, follow the reply on the screen.
                    guard runtime.statusState == .working else { return }
                    while !Task.isCancelled {
                        readLive()
                        let retry = provider == .claude ? ClaudeScreen.retry(store.screenLines(tabID, count: 24)) : nil
                        if retry != retrying { retrying = retry }
                        await model.findFirstRecord()
                        try? await Task.sleep(for: .milliseconds(700))
                    }
                }
            // The cards and the box are as wide as the conversation above them.
            SessionCards(model: model, provider: provider, runtime: runtime)
                .frame(maxWidth: columnWidth)
                .frame(maxWidth: .infinity)
                .transition(.opacity)
                .animation(reduceMotion ? nil : .easeOut(duration: 0.16), value: runtime.shownState == .blocked)
                // Its whole height before the conversation's: the two shared the room by halves, and
                // a line more in the message box pushed a question's buttons into its answers.
                .layoutPriority(1)
            if let goal = provider == .codex ? codex.goals[tabID] : provider == .claude && !runtime.exited ? model.goal : nil {
                GoalBar(link: hooks, goal: goal, provider: provider, tabID: tabID, working: runtime.statusState == .working,
                        send: { send($0, keepsDraft: true) }, dismiss: { model.dismissGoal() })
                    .frame(maxWidth: columnWidth)
                    .frame(maxWidth: .infinity)
            }
            GoBackSlot(tabID: tabID, messages: model.written)
                .frame(maxWidth: columnWidth)
                .frame(maxWidth: .infinity)
                .layoutPriority(1)
            // What the agent asks comes first.
            if !runtime.needsDecision, backs.open[tabID] == nil {
                CommitSlot(tabID: tabID, messages: model.promptCount)
                    .frame(maxWidth: columnWidth)
                    .frame(maxWidth: .infinity)
                    .layoutPriority(1)
            }
            CompareBar(tabID: tabID)
                .frame(maxWidth: columnWidth)
                .frame(maxWidth: .infinity)
            ReviewNotice(tabID: tabID)
                .frame(maxWidth: columnWidth)
                .frame(maxWidth: .infinity)
            if inPane {
                // The panes share one box under them all; this pane tells it how to write here.
                Color.clear.frame(height: 0)
                    .onAppear { routeCompose() }
                    .onChange(of: provider) { _, _ in routeCompose() }
                    .onDisappear { PaneCompose.shared.remove(tabID, by: routeOwner) }
            } else {
                ComposeBox(tabID: tabID, name: name, provider: provider, model: model, notice: delivery.binding(tabID), send: { send($0, advance: $1, keepsDraft: $2) }, onFocus: select,
                           onQueue: { requeue(action: $0, id: $1) })
                    .frame(maxWidth: columnWidth)
                    .frame(maxWidth: .infinity)
                    .onTapGesture(perform: select)
            }
        }
        .background(WorkspaceStyle.background)
        .onAppear {
            TranscriptModels.shared.show(model)
            let ids = Set(store.allTabs.map { $0.tab.id })
            TranscriptModels.shared.prune(keeping: ids, store: store)
            TranscriptPages.shared.prune(keeping: Set(ids.map(\.uuidString)).union(["single"]))
        }
        .onDisappear { TranscriptModels.shared.hide(model); delivery.leftScreen(tabID) }
        .task(id: store.conversationJump?.id) {
            guard let jump = store.conversationJump, jump.tab == tabID else { return }
            await reveal(jump)
        }
        .task(id: provider) {
            if provider == .gemini && store.usesGemini(tabID) && store.gemini[tabID] == nil {
                store.prepareGemini(tabID)
            }
        }
        .task(id: model.loaded) {
            if model.loaded, let section = ComposeDrafts.pendingSection.removeValue(forKey: tabID) {
                showOverview(section, project: projectDirectory)
            }
        }
        .onReceive(Changes.shared.$uncommitted.combineLatest(Changes.shared.$tabID)) { changed, tab in
            let now = changed && tab == tabID
            if now != uncommitted { uncommitted = now }
        }
        .task(id: baseDirectory) { hasGit = FileManager.default.fileExists(atPath: (baseDirectory as NSString).appendingPathComponent(".git")) }
        .onChange(of: provider) { _, now in model.switchTo(now) }
        // The conversation moved on, so whatever dialog the terminal showed is over. Not the answer
        // to a /btw: Claude Code gives it while it works.
        .onChange(of: model.version) { _, _ in
            guard TerminalPeek.shared.tabs.contains(tabID), !ClaudeScreen.takesEscape(store.screenLines(tabID, count: ClaudeScreen.dialogLines)) else { return }
            TerminalPeek.shared.hideAutomatic(tabID)
        }
    }

    @MainActor private func reveal(_ jump: ConversationJump) async {
        defer { if store.conversationJump?.id == jump.id { store.conversationJump = nil } }
        var blockID: Int?
        var version = -1
        for _ in 0..<60 {
            // Let the page finish restoring its own position first.
            try? await Task.sleep(for: .milliseconds(80))
            guard !Task.isCancelled, store.selectedTabID == tabID, store.conversationJump?.id == jump.id else { return }
            guard model.loaded, let page = TranscriptPages.shared.page(for: slot), page.session == tabID, page.loaded else { continue }
            if version != model.version {
                version = model.version
                blockID = jump.block(in: model.blocks)
            }
            guard let blockID else { continue }
            let script = "omux.reveal(\(blockID), '\(tabID.uuidString)')"
            if let found = try? await page.webView.evaluateJavaScript(script) as? Bool, found { return }
        }
        Notices.shared.post("Match outside the loaded messages",
                           detail: "The matching excerpt is available in Search Conversations.", isError: false)
    }

    // MARK: Names and numbers

    /// "claude-opus-5-6" → "Opus 5.6".
    static func shortModel(_ id: String) -> String {
        let parts = id.split(separator: "-").map(String.init)
        guard parts.count >= 2 else { return id }
        let name = parts.dropFirst().first { !$0.allSatisfy(\.isNumber) } ?? parts[1]
        let version = parts.drop { !$0.allSatisfy(\.isNumber) }.prefix(2).joined(separator: ".")
        return (name.prefix(1).uppercased() + name.dropFirst()) + (version.isEmpty ? "" : " " + version)
    }

    static func tokens(_ n: Int) -> String {
        n >= 1_000_000 ? String(format: "%.1fM", Double(n) / 1_000_000).replacingOccurrences(of: ".0M", with: "M")
            : n >= 1000 ? String(format: n >= 100_000 ? "%.0fk" : "%.1fk", Double(n) / 1000) : "\(n)"
    }

    /// The context window a Claude model works in, as far as its name tells: a million tokens, but
    /// for the ones up to Opus 4.6, Sonnet 4 and Haiku 4 without [1m]. A session already past 200k
    /// has the larger one. Nil for other agents, whose windows omux doesn't know.
    /// `reported` is the agent's own number, which goes before any guess.
    static func contextWindow(model: String?, provider: SessionProvider, used: Int, reported: Int? = nil) -> Int? {
        if let reported, provider.isAgent { return max(reported, used) }
        guard provider == .claude, let id = model?.lowercased() else { return nil }
        let small = !id.contains("[1m]") && id.contains(#/claude-3|(sonnet|haiku)-4|opus-4(?!-([7-9]|[1-9][0-9])(?![0-9]))/#)
        return small && used <= 200_000 ? 200_000 : 1_000_000
    }

    private static let unconfirmed = "Claude Code hasn't confirmed your message. Check the terminal (⌥⌘P) before sending it again."

    // MARK: What the page gets

    /// Everything but the blocks, which travel separately so a status tick doesn't resend them.
    private struct Envelope: Encodable {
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
        var queueElsewhere: Bool
        var notice: String?
        var truncated: Bool
        var agents: [Agent]
        /// The session's folder is a Git checkout, so the Changes tab has something to show.
        var git: Bool
        /// The last turn's line has the way to a commit.
        var commit: Bool
        /// The first message that can be gone back to, and the first block that goes while that is asked.
        var back: Int?
        var leaving: Int?
    }

    private func envelope(_ runtime: TabRuntime) -> String {
        var status: Envelope.Status?
        // Decided here and not once the state has changed: a page told "done" and then "working"
        // folds the turn's steps, opens them and folds them again. `workingSince` still being set
        // means the change to done hasn't been handled yet.
        let awaited = runtime.statusState == .done && provider == .claude && !replyLanded && (replyPending || workingSince != nil)
        let live = shownLive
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
                status = .init(state: "working", detail: retrying ?? runtime.statusDetail, since: since(workingSince), live: live, readsMidTurn: provider == .claude || provider == .codex && codex.canSend(tabID))
            case .done where awaited:
                status = .init(state: "working", since: since(workingSince ?? heldSince), live: live)
            case .done:
                status = .init(state: "done", detail: runtime.statusKind == TabRuntime.background ? runtime.statusDetail : nil, workedFor: model.worked, live: live)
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
        let listed = agents.list(tabID, provider)
        let children = Self.runs(of: listed) + listed.filter { $0.run == nil }.map { agent in
            Envelope.Agent(id: agent.id, description: agent.name, activity: agent.label, elapsed: agent.elapsed,
                           finished: agent.finished, blocked: agent.blocked, fresh: !agent.finished && isFresh(agent),
                           codex: provider == .codex, gemini: provider == .gemini)
        }
        var summary: Envelope.Summary?
        if model.promptCount >= 1 {
            summary = .init(started: model.firstPrompt.map { Int($0.timeIntervalSince1970 * 1000) }, turns: model.promptCount,
                            files: model.filesTouched.count, branch: store.tab(tabID)?.worktree?.branch, tokensOut: model.totalOut)
        }
        let envelope = Envelope(agent: provider.rawValue, agentName: provider.label, summary: summary, status: status,
                                going: isAgent && !runtime.exited && (awaited || asksFirst || runtime.statusState == .working || runtime.statusState == .blocked),
                                queueElsewhere: ComposeBox.holdsQueue(runtime),
                                notice: model.blocks.isEmpty ? model.notice : nil,
                                truncated: model.truncated, agents: children,
                                git: hasGit,
                                commit: uncommitted && !model.filesTouched.isEmpty && commits.drafts[tabID] == nil && CommitDesk.offers(tabID, in: store),
                                back: GoBackDesk.offers(tabID, in: store) ? model.firstMessage : nil, leaving: backs.leaving[tabID])
        let encoder = JSONEncoder()
        // In one order: the page draws anew when this text is another one.
        encoder.outputFormatting = .sortedKeys
        let data = (try? encoder.encode(envelope)) ?? Data("{}".utf8)
        return String(decoding: data, as: UTF8.self)
    }

    /// The workflows at work, each as one line at the step that started it: their agents come and go.
    private static func runs(of agents: [BackgroundAgent]) -> [Envelope.Agent] {
        Dictionary(grouping: agents.filter { $0.run != nil }) { $0.run! }.sorted { $0.key.started < $1.key.started }.map { run, team in
            .init(id: run.id, description: run.name, activity: "\(team.count) running" + (run.done > 0 ? ", \(run.done) done" : ""),
                  elapsed: run.elapsedText, finished: false, blocked: team.contains(where: \.blocked), fresh: false)
        }
    }

    /// Whether an agent no step on the page names belongs to the latest turn. One from an earlier
    /// turn can run for hours: it isn't about what was asked since.
    private func isFresh(_ agent: BackgroundAgent) -> Bool {
        switch agent {
        case .claude(let a): model.lastPrompt.map { a.started >= $0.addingTimeInterval(-2) } ?? false
        case .codex(let a): !model.truncated && !model.blocks.contains { $0.agentIDs.contains(a.id) }
        case .gemini: true
        }
    }

    /// A click or focus in this pane makes it the selected session, so its border lights up.
    private func select() {
        if store.selectedTabID != tabID { store.selectedTabID = tabID }
    }

    /// The page's own column: Settings › Chat & terminal › Width.
    private var columnWidth: CGFloat {
        switch transcriptWidth {
        case "wide": 900
        case "narrow": 744
        default: inspector.layout.focus && style.groupsTurns ? 850 : .infinity
        }
    }

    /// One of several panes on screen, as opposed to the one session the window shows.
    private var inPane: Bool { slot != "single" }

    private func routeCompose() {
        PaneCompose.shared.set(.init(owner: routeOwner, provider: provider, model: model, notice: delivery.binding(tabID),
                                     send: { send($0, advance: $1, keepsDraft: $2) }, queue: { requeue(action: $0, id: $1) }), for: tabID)
    }

    // MARK: Streaming from the screen

    /// While the agent works, the reply it's writing is on the terminal before it's in the
    /// transcript: the text after the last reply marker, up to the prompt box.
    /// Whether the turn's reply is in the transcript: its last block of the conversation is the
    /// assistant's text, not the prompt or a tool call still ahead of it.
    private var replyLanded: Bool {
        model.blocks.last { [.user, .assistant, .tools, .thinking].contains($0.kind) }?.kind == .assistant
    }

    /// Whether the last reply in the transcript is this one.
    private func recorded(_ text: String) -> Bool {
        Self.isRecorded(text, last: model.blocks.last { $0.kind == .assistant }?.text)
    }

    static func isRecorded(_ text: String, last: String?) -> Bool {
        guard let last, !text.isEmpty else { return false }
        return last.prefix(100).replacingOccurrences(of: "\n", with: " ").hasPrefix(text.prefix(80).replacingOccurrences(of: "\n", with: " ").trimmingCharacters(in: .whitespaces))
    }

    /// The reply being written, until the very update that brings its record: both at once would
    /// show it twice, below the tool it called and above it. A long one is cut at the front, so
    /// it is told by Claude Code's own words.
    private var shownLive: String? {
        liveText.flatMap { recorded(hooks.live?.text ?? $0) ? nil : $0 }
    }

    /// The end of a long reply from the start of a paragraph, so the page isn't redrawing pages
    /// of text with every line. The whole reply follows in its record.
    static func tail(_ text: String, limit: Int = 8000) -> String {
        guard text.count > limit else { return text }
        let end = text.suffix(limit)
        guard let paragraph = end.range(of: "\n\n") else { return "…" + end }
        // Cut inside a code block, the rest of it would be drawn as prose.
        let before = text[..<paragraph.lowerBound].components(separatedBy: "\n").filter { $0.hasPrefix("```") }.count
        return "…\n\n" + (before % 2 == 1 ? "```\n" : "") + end[paragraph.upperBound...]
    }

    /// `final` reads once more as the turn ends, for a reply written since the last look.
    private func readLive(final: Bool = false) {
        guard provider == .claude, final || store.runtime[tabID]?.statusState == .working else { return }
        // Claude Code's own words, once it has sent any this turn.
        if let live = hooks.live {
            // The turn is over, but its state isn't here yet: the reply stays up until its record is.
            if live.ended, !final, !recorded(live.text) { return }
            let text = recorded(live.text) ? nil : Self.tail(live.text)
            if text != liveText { liveText = text }
            return
        }
        // It says so itself when it writes. Until then there is nothing to show: the screen has
        // the tools it runs, not a reply.
        if hooks.connected { if liveText != nil { liveText = nil }; return }
        // Nothing new on the screen and nothing new in the transcript: the last read still holds.
        guard final || liveRead.changed(to: LiveReadKey(output: store.outputGeneration(tabID), version: model.version)) else { return }
        var text = ClaudeScreen.reply(store.screenLines(tabID, count: 60))
        // Already in the transcript: the file caught up. Told by its start, so before it is cut.
        if let read = text, recorded(read) { text = nil }
        if let long = text, long.count > 1500 { text = "…" + long.suffix(1500) }
        if text != liveText { liveText = text }
    }

    // MARK: Messages from the page

    private func handle(_ message: [String: Any]) {
        switch message["type"] as? String {
        case "reuse", "reviewTurn", "saveReply":
            guard let id = message["id"] as? Int,
                  message["session"] as? String == tabID.uuidString,
                  model.blocks.indices.contains(id), let group = store.group(containing: tabID) else { return }
            let block = model.blocks[id]
            select()
            RailState.shared.noteSelection(in: store)
            inspector.select(group.id)
            switch message["type"] as? String {
            case "reuse" where block.kind == .user:
                PromptShelf.shared.reuse(SessionTranscript.ownWords(model.sentText(id) ?? block.text), in: tabID)
            case "reviewTurn":
                guard let turn = TurnReview(tabID: tabID, startingAt: id, blocks: model.blocks) else { return }
                store.showPanel(.changes)
                inspector.turn = turn
            case "saveReply" where block.kind == .assistant:
                store.showPanel(.notes)
                Task { @MainActor in
                    guard let document = await NotesDocument.readyPage(for: group), !document.changedOnDisk else {
                        Notices.shared.post("Couldn't add the reply", detail: "Check the project's Notes file and resolve any outside edits first.", isError: true)
                        return
                    }
                    document.appendReply(block.text)
                    if document.savedOnDisk {
                        Notices.shared.post("Added to project notes", detail: group.name, isError: false)
                    }
                }
            default: break
            }
        case "changes":
            store.showPanel(.changes)
        case "commit":
            guard message["session"] as? String == tabID.uuidString else { return }
            select()
            CommitDesk.shared.open(tabID, in: store)
        case "path":
            guard let raw = message["path"] as? String else { return }
            let line = message["line"] as? Int ?? 0
            if let group = store.group(containing: tabID), group.isRemote {
                // A path on the session's machine: the Files tab gets it from there.
                let folder = store.runtime[tabID]?.cwd ?? store.tab(tabID)?.directory ?? group.directory ?? "~"
                let there = raw.hasPrefix("/") || raw.hasPrefix("~") ? raw : folder + "/" + raw
                store.previewRequest = there
                FileDocument.name(line, in: there)
                return
            }
            if let path = locate(raw) { store.preview(path, line: line) } else { delivery.flash("Couldn't find \(raw) in this project.", tabID) }
        case "agent":
            guard let id = message["id"] as? String, message["session"] as? String == tabID.uuidString else { return }
            let listed = agents.list(tabID, provider)
            if let agent = listed.first(where: { $0.id == id }) {
                store.openAgentTranscript(agent, in: tabID)
            } else if listed.contains(where: { $0.run?.id == id }) {
                store.openAgentList(in: tabID)
            }
        // The page draws what agents and tools wrote, so what it asks for is checked against
        // what omux put on it: a message from it is a request, not the user's word.
        case "send":
            // "Send again" on one of the user's own prompts: nothing else is sent as theirs.
            guard let id = message["id"] as? Int, message["session"] as? String == tabID.uuidString,
                  model.blocks.indices.contains(id), model.blocks[id].kind == .user else { return }
            sendAgain(model.blocks[id])
        case "manage":
            // The real command, which opens the agent's dialog on the terminal: the one an
            // overview on the page carries, and no other.
            if let command = message["command"] as? String, model.blocks.contains(where: { $0.info?.command == command }) { store.openInTerminal(command, tabID) }
        case "config":
            configure(message)
        case "rendered":
            guard message["session"] as? String == tabID.uuidString else { return }
            pageReady = true
        case "interrupt":
            // Escape with the conversation focused: stop the agent, as the stop button does.
            if GoBackDesk.shared.cancel(tabID) { return }
            if isAgent, store.runtime[tabID]?.statusState == .working { store.interruptTurn(tabID) }
        case "compose":
            // The search was closed, or a letter typed with the conversation in front.
            if let letter = message["text"] as? String { PromptShelf.shared.typed.send((tabID, letter)) } else { PromptShelf.shared.focus.send(tabID) }
        case "fork":
            guard let id = message["id"] as? Int, message["session"] as? String == tabID.uuidString,
                  provider == .codex, model.blocks.indices.contains(id), let turn = model.blocks[id].turnID else { return }
            if codex.turn(of: tabID) == turn { delivery.flash("Codex is still answering this one. Fork from it once the reply is done.", tabID); return }
            store.forkCodex(tabID, after: turn)
        case "back":
            guard let id = message["id"] as? Int, message["session"] as? String == tabID.uuidString else { return }
            select()
            GoBackDesk.shared.ask(tabID, block: id, in: store)
        case "quote":
            if let text = message["text"] as? String {
                let quoted = text.split(separator: "\n", omittingEmptySubsequences: false).map { "> " + $0 }.joined(separator: "\n")
                PromptShelf.shared.reuse(quoted + "\n\n", in: tabID)
            }
        default:
            break
        }
    }

    /// An action from an overview: add or remove an MCP server, sign in to one, enable, disable or
    /// uninstall a plugin, add or remove a permission rule. Through the agent's own command line
    /// or its settings files, then the overview is redrawn.
    private func configure(_ message: [String: Any]) {
        guard let action = message["action"] as? String, let blockID = message["block"] as? Int,
              let shown = model.blocks.first(where: { $0.id == blockID && $0.kind == .info })?.info,
              Self.offers(shown, action: action, message: message) else { return }
        if action == "machines-open" {
            UserDefaults.standard.set(SettingsView.Pane.machines.rawValue, forKey: SettingsView.paneKey)
            openSettings()
            return
        }
        guard let group = store.group(containing: tabID), !group.isRemote else { return }
        if action == "gemini-cli" {
            if provider == .gemini { store.openGeminiCLI(for: tabID) }
            return
        }
        guard (shown.actionID == "gemini-cli") == (provider == .gemini) else { return }
        if shown.kind == "mcp", (shown.form == "codex-mcp") != (provider == .codex) { return }
        let fields = message["fields"] as? [String: String] ?? [:]
        let name = (fields["name"] ?? message["name"] as? String ?? "").trimmingCharacters(in: .whitespaces)
        let arg = message["arg"] as? String ?? ""
        let project = projectDirectory
        let scopes: Set<String> = ["user", "local", "project"]
        let tool = provider.isAgent ? provider.command : "claude"
        if let row = Self.row(shown, action: action, message: message) {
            let verb = String(action.drop { $0 != "-" }.dropFirst())
            if action.hasPrefix("mcp-") { Task { await AgentDesk.shared.perform(verb, row, in: tabID, store: store) }; return }
            if action.hasPrefix("plugin-"), tool == "claude" {
                Task {
                    await AgentDesk.shared.plugin(verb, row, in: tabID, store: store)
                    refresh("plugins", block: blockID, project: project)
                }
                return
            }
        }
        var kind = "mcp"
        var work: (() async -> (Bool, String))?
        switch action {
        case "mcp-add":
            let transport = fields["transport"] ?? "stdio"
            let target = (fields["target"] ?? "").trimmingCharacters(in: .whitespaces)
            let scope = scopes.contains(fields["scope"] ?? "") ? fields["scope"]! : "user"
            guard AgentConfig.validName(name), !target.isEmpty, ["stdio", "http", "sse"].contains(transport) else {
                model.note("Enter a command or URL and a server name beginning with a letter, digit or underscore."); return
            }
            let words: [String]
            let preview: String
            if transport == "stdio" {
                guard let parsed = AgentConfig.mcpCommand(target) else {
                    model.note("Check the command and its quotes. Use literal arguments without variable references."); return
                }
                words = parsed
                preview = AgentConfig.mcpCommandPreview(words)
            } else {
                guard MCPImportPlan.validAddress(target) else {
                    model.note("Enter an HTTP or HTTPS address without embedded credentials or variable references."); return
                }
                words = [target]
                preview = target
            }
            // Asked in omux's own window, which the page can't draw on or click: a server is a
            // command that runs every time the agent starts, so nothing on the page adds one alone.
            let question = Self.addServerQuestion(name: name, transport: transport, target: preview, scope: scope, agent: provider.label)
            let alert = NSAlert()
            alert.messageText = question.title
            alert.informativeText = question.detail
            alert.addButton(withTitle: "Add Server")
            alert.addButton(withTitle: "Cancel")
            // Return doesn't add it: the choice has to be made.
            alert.buttons.first?.keyEquivalent = ""
            guard alert.runModal() == .alertFirstButtonReturn else { return }
            if tool == "gemini" {
                let targetArgs = transport == "stdio" ? [words[0], "--"] + words.dropFirst() : [target]
                work = { await AgentConfig.run(["mcp", "add", "-s", scope, "-t", transport, name] + targetArgs, tool: tool, project: project) }
            } else if tool == "codex" {
                work = { await AgentConfig.run(transport == "stdio" ? ["mcp", "add", name, "--"] + words : ["mcp", "add", name, "--url", target], tool: "codex", project: project) }
            } else if transport == "stdio" {
                work = { await AgentConfig.run(["mcp", "add", "-s", scope, "-t", "stdio", name, "--"] + words, project: project) }
            } else {
                work = { await AgentConfig.run(["mcp", "add", "-s", scope, "-t", transport, name, target], project: project) }
            }
        case "mcp-import":
            guard tool == "codex" else { return }
            let plan = MCPImportPlan(AgentConfig.claudeUserServers())
            guard Self.confirmImport(plan) else { return }
            model.note("Adding \(plan.entries.count) server\(plan.entries.count == 1 ? "" : "s") to Codex…")
            work = {
                var failed = [String]()
                for entry in plan.entries {
                    let (ok, _) = await AgentConfig.run(entry.arguments, tool: "codex", timeout: 30, project: project)
                    if !ok { failed.append(entry.name) }
                }
                var parts = ["Added \(plan.entries.count - failed.count) to Codex"]
                if !plan.skipped.isEmpty { parts.append("skipped \(plan.skipped.count)") }
                if !failed.isEmpty { parts.append("failed: \(failed.joined(separator: ", "))") }
                return (failed.isEmpty, parts.joined(separator: " · ") + ". Codex sessions started afterwards get them.")
            }
        case "perm-add":
            kind = "permissions"
            let rule = (fields["rule"] ?? "").trimmingCharacters(in: .whitespaces)
            let ruleKind = fields["kind"] ?? "allow"
            let file = AgentConfig.settingsFile(scope: fields["scope"] ?? "user", project: project)
            if let error = AgentConfig.editPermission(kind: ruleKind, rule: rule, file: file, add: true) { model.note("Couldn't add the rule: " + error) }
            else { model.note("Added \(ruleKind) rule \(rule).") }
            refresh(kind, block: blockID, project: project)
            return
        case "perm-remove":
            kind = "permissions"
            let rule = message["rule"] as? String ?? ""
            let ruleKind = message["kind"] as? String ?? "allow"
            // Only the settings files the overview reads; nothing else gets rewritten.
            guard AgentConfig.isSettingsFile(arg, project: project) else { return }
            if let error = AgentConfig.editPermission(kind: ruleKind, rule: rule, file: arg, add: false) { model.note("Couldn't remove the rule: " + error) }
            else { model.note("Removed \(ruleKind) rule \(rule).") }
            refresh(kind, block: blockID, project: project)
            return
        default:
            return
        }
        guard let work else { return }
        let overviewKind = kind
        Task { @MainActor in
            let (ok, output) = await work()
            let firstLine = output.split(separator: "\n").first.map(String.init) ?? (ok ? "Done" : "Failed")
            model.note((ok ? "" : "Failed: ") + (firstLine.count > 200 ? String(firstLine.prefix(200)) + "…" : firstLine))
            refresh(overviewKind, block: blockID, project: project)
        }
    }

    static func confirmImport(_ plan: MCPImportPlan, present: @MainActor (NSAlert) -> NSApplication.ModalResponse = { $0.runModal() }) -> Bool {
        let alert = NSAlert()
        let count = plan.entries.count
        alert.messageText = count == 0 ? "No servers to copy" : "Copy \(count) MCP server\(count == 1 ? "" : "s") to Codex?"
        alert.informativeText = count == 0 ? "Configure skipped servers directly in Codex." :
            "Codex can run these commands or connect to these addresses in all your projects. Check each one before copying."
        if !plan.review.isEmpty {
            let scroll = NSTextView.scrollableTextView()
            scroll.frame = NSRect(x: 0, y: 0, width: 440, height: 200)
            guard let text = scroll.documentView as? NSTextView else { return false }
            text.isEditable = false
            text.font = .monospacedSystemFont(ofSize: 12, weight: .regular)
            text.textContainerInset = NSSize(width: 6, height: 6)
            text.string = plan.review
            alert.accessoryView = scroll
        }
        if count > 0 { alert.addButton(withTitle: count == 1 ? "Copy Server" : "Copy Servers") }
        alert.addButton(withTitle: count == 0 ? "OK" : "Cancel")
        if count > 0 { alert.buttons.first?.keyEquivalent = "" }
        return present(alert) == .alertFirstButtonReturn && count > 0
    }

    /// What is asked before an MCP server is added: the command or address in full, as it will
    /// be stored, so what is agreed to is what runs.
    static func addServerQuestion(name: String, transport: String, target: String, scope: String, agent: String) -> (title: String, detail: String) {
        let place = ["user": "for all your projects", "local": "for this project, on this Mac only", "project": agent == "Gemini" ? "in this project's .gemini/settings.json" : "in this project's .mcp.json, shared with the project"][scope] ?? "for all your projects"
        if transport == "stdio" {
            return ("Add the MCP server “\(name)”?",
                    "\(agent) will run this command each time it starts, \(place):\n\n\(target)\n\nOnly add a command you know.")
        }
        return ("Add the MCP server “\(name)”?",
                "\(agent) will connect to this address (\(transport)) each time it starts, \(place):\n\n\(target)\n\nOnly add a server you trust.")
    }

    /// Whether an overview omux drew offers `action`: through its add form, its extra button, or
    /// a button on the row the message names. These actions add MCP servers, which are commands
    /// that run, and change what an agent may do without asking, so the page can only ask for
    /// what was put on it. Markup that got onto the page some other way names an overview that
    /// isn't there, or a row it doesn't have.
    static func offers(_ overview: AgentConfig.Overview, action: String, message: [String: Any]) -> Bool {
        switch action {
        case "mcp-add":
            if overview.form == "gemini-mcp" {
                guard let fields = message["fields"] as? [String: String] else { return false }
                return ["user", "project"].contains(fields["scope"] ?? "") && ["stdio", "http", "sse"].contains(fields["transport"] ?? "")
            }
            if overview.form == "codex-mcp" {
                guard let fields = message["fields"] as? [String: String] else { return false }
                return fields["scope"] == "user" && ["stdio", "http"].contains(fields["transport"] ?? "")
            }
            return overview.form == "mcp"
        case "perm-add": return overview.form == "permission"
        case "machines-open", "mcp-import", "gemini-cli": return overview.actionID == action
        default: break
        }
        return row(overview, action: action, message: message) != nil
    }

    /// The row whose button was pressed: "mcp-remove" is "remove" on a row of the servers' overview.
    private static func row(_ overview: AgentConfig.Overview, action: String, message: [String: Any]) -> AgentConfig.Row? {
        let verb = action.split(separator: "-", maxSplits: 1).last.map(String.init) ?? action
        let arg = message["arg"] as? String ?? ""
        return overview.rows.first { row in
            guard row.actions.contains(verb), row.arg == arg else { return false }
            if action.hasPrefix("perm-") { return row.name == message["kind"] as? String && row.detail == message["rule"] as? String }
            return row.name == message["name"] as? String
        }
    }

    /// Reorders, removes or sends what waits in the agent's queue. False when it stays as it is.
    private func requeue(action: String, id: Int) -> Bool {
        if provider == .gemini { return store.gemini[tabID]?.requeue(action, block: id) == true }
        guard provider == .claude, store.runtime[tabID]?.statusState == .working else { return false }
        guard action == "now" else { return delivery.change(action, id, of: tabID, in: store) }
        // ⌃X ⌃S: Claude Code interrupts the turn and takes the queue now.
        store.sendKeys("\u{18}\u{13}", to: tabID)
        return true
    }

    private func sendAgain(_ block: ChatBlock) {
        let words = SessionTranscript.ownWords(model.sentText(block.id) ?? block.text)
        if words.isEmpty && block.images.isEmpty {
            sendNotice = "Only the conversation so far went out with this message; there is nothing of yours to send again."
        } else if !block.images.isEmpty, TranscriptParser.imageFiles(in: words).isEmpty {
            // The agent's record has the picture, and not where it came from.
            PromptShelf.shared.reuse(words, in: tabID)
            sendNotice = "Attach the picture again, then send."
        } else {
            PastedText.remember(words)
            send(words, keepsDraft: true)
        }
    }

    private func refresh(_ kind: String, block: Int, project: String) {
        showOverview(kind, project: project, replacing: block)
    }

    private func showOverview(_ kind: String, project: String, replacing block: Int? = nil) {
        guard store.group(containing: tabID)?.isRemote != true else { return }
        let agent: SessionProvider = provider.isAgent ? provider : .claude
        if kind == "mcp" {
            // At once, and then as they turn out to be.
            if block == nil {
                model.present(AgentDesk.shared.lists[tabID] ?? .init(title: "MCP servers", summary: "", rows: [], command: "", kind: "mcp", empty: "Reading…"), in: store)
            } else { Task { await AgentDesk.shared.look(tabID, fresh: true, in: store) } }
            return
        }
        Task { @MainActor in
            guard let overview = await HarnessCatalog.load(kind, project: project, provider: agent, tab: tabID),
                  store.tab(tabID) != nil, model.provider == agent || provider == .shell else { return }
            if let block { model.update(info: block, with: overview) } else { model.present(overview, in: store) }
        }
    }

    private var projectDirectory: String {
        store.configurationFolder(tabID)
    }

    /// The file a path in the conversation means. A full path is taken as it is. A partial one,
    /// like "Store/notes.txt", is looked for under the folder the session is in and the
    /// project's folder, then among the files the agent wrote in this conversation, then
    /// anywhere in the project: agents often name a file from a folder that isn't the session's.
    private func locate(_ raw: String) -> String? {
        let files = FileManager.default
        if raw.hasPrefix("/") || raw.hasPrefix("~") {
            let path = (raw as NSString).expandingTildeInPath
            return files.fileExists(atPath: path) ? path : nil
        }
        let project = store.group(containing: tabID)?.directory.map { ($0 as NSString).expandingTildeInPath }
        for root in [baseDirectory, projectDirectory, project].compactMap({ $0 }) {
            let path = ((root as NSString).appendingPathComponent(raw) as NSString).standardizingPath
            if files.fileExists(atPath: path) { return path }
        }
        let tail = "/" + (raw.hasPrefix("./") ? String(raw.dropFirst(2)) : raw)
        guard !tail.contains("/../") else { return nil }
        if let written = model.filesTouched.filter({ $0.hasSuffix(tail) && files.fileExists(atPath: $0) }).min(by: { $0.count < $1.count }) {
            return written
        }
        for root in [projectDirectory, project].compactMap({ $0 }) {
            if let found = FileIndex.shared(for: root).first(endingWith: tail) { return found }
        }
        return nil
    }

    private var baseDirectory: String {
        store.runtime[tabID]?.cwd ?? store.tab(tabID)?.directory.map { ($0 as NSString).expandingTildeInPath } ?? NSHomeDirectory()
    }

    // MARK: Sending

    /// Types the prompt into the terminal; starts the agent first when the session has none.
    /// The agent is at its prompt: Claude Code once it reports status, Codex once its TUI has
    /// drawn its prompt, not while omux still connects it (its status says "working" then). A TUI
    /// that never says so counts as ready eight seconds after its command was typed.
    static func takesInput(_ rt: TabRuntime) -> Bool {
        guard rt.provider == .codex else { return rt.statusState != nil || rt.agentConnected }
        guard rt.agentConnected else { return false }
        return rt.tuiReady || (rt.agentConnectedAt.map { Date().timeIntervalSince($0) > 8 } ?? false)
    }

    /// omux's own commands about machines: /machines, /machine and /remote. They are answered
    /// here and never typed into the agent. True when `text` was one.
    private func machineCommand(_ text: String) -> Bool {
        let words = text.split(whereSeparator: \.isWhitespace).map(String.init)
        guard let command = words.first, ["/machines", "/machine", "/remote"].contains(command) else { return false }
        sendNotice = nil
        ComposeDrafts.text[tabID] = ""
        ComposeDrafts.version += 1
        let machines = RemoteMachines.shared
        if command == "/remote" {
            Sheets.shared.remoteDraft = (words.count > 1 ? words[1] : "", words.count > 2 ? words[2...].joined(separator: " ") : "")
            Sheets.shared.remoteProject = true
            return true
        }
        let remote = store.groups.filter(\.isRemote)
        var hosts: [String]
        if command == "/machine" {
            guard let host = store.group(containing: tabID).flatMap({ $0.isRemote ? $0.host : nil }) else {
                model.note("This session runs on this Mac. /remote devbox ~/code/app makes a project on another machine.")
                return true
            }
            hosts = [host]
        } else {
            var seen: Set<String> = []
            hosts = (remote.compactMap(\.host) + machines.remembered).filter { seen.insert($0).inserted }
        }
        let projects = Dictionary(grouping: remote, by: { $0.host ?? "" }).mapValues { $0.map(\.name) }
        // What is known now, then what a fresh look at each finds.
        let id = model.show(machines.overview(hosts: hosts, projects: projects))
        Task {
            await withTaskGroup(of: Void.self) { group in
                for host in hosts { group.addTask { await machines.check(host, quietly: true) } }
            }
            model.update(info: id, with: machines.overview(hosts: hosts, projects: projects))
        }
        return true
    }

    /// Sends a message, and empties the box it was written in unless it `keepsDraft`: one that
    /// was sent before, a goal's "Go on". False when it couldn't go, and nothing has changed.
    @discardableResult
    private func send(_ text: String, advance: Bool = false, keepsDraft: Bool = false) -> Bool {
        let text = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return false }
        func clearBox() { if !keepsDraft { clearDraft() } }
        let isCommand = TranscriptParser.isCommand(text)
        if provider == .codex, store.inputDialogOpen(tabID) {
            sendNotice = Self.codexAsks
            return false
        }
        if machineCommand(text) { return true }
        if GoBackDesk.shared.moves(tabID) {
            delivery.flash("Still going back. Send it in a moment.", tabID)
            return false
        }
        // Codex's own list would take its terminal to another conversation and leave the chat here.
        if provider == .codex, text == "/resume", store.group(containing: tabID)?.isRemote != true {
            sendNotice = nil
            clearBox()
            Sheets.shared.recentSessions = true
            return true
        }
        if provider == .gemini, store.usesGemini(tabID) {
            if let section = AgentSection.command(text) {
                sendNotice = nil
                clearBox()
                showOverview(section.rawValue, project: projectDirectory)
                return true
            }
            if text == "/auth" { clearBox(); store.openGeminiCLI(for: tabID); return true }
            guard let session = store.gemini[tabID], session.ready else {
                store.prepareGemini(tabID)
                sendNotice = Self.geminiConnects
                return false
            }
            guard session.submit(text, images: true) else {
                delivery.flash("Gemini is changing a setting. Send your draft again in a moment.", tabID)
                return false
            }
            sendNotice = nil
            clearBox()
            if advance { store.advanceAfterSending(from: tabID) }
            return true
        }
        if provider == .codex, codex.canSend(tabID), !delivery.isWaiting(tabID), let command = CodexPrompt.Command(text) {
            sendNotice = nil
            clearBox()
            Task {
                do {
                    switch command {
                    case .compact: try await codex.compact(tabID)
                    case .review(let instructions): try await codex.review(CodexPrompt.reviewTarget(instructions), tabID: tabID)
                    }
                } catch {
                    giveBack(text)
                    sendNotice = error.localizedDescription
                }
            }
            return true
        }
        // The user's own messages, each with the way back to it.
        if ["/rewind", "/checkpoint"].contains(text), provider == .claude, GoBackDesk.offers(tabID, in: store) {
            sendNotice = nil
            clearBox()
            store.showPanel(.messages)
            return true
        }
        // Overviews omux can draw from the agent's files, instead of the terminal's dialog.
        // Not for a session on another machine: the files that count are there, and the
        // agent's own dialog reads those.
        if provider != .custom, text.hasPrefix("/"), !text.contains(" "), store.group(containing: tabID)?.isRemote != true,
           !(provider == .codex && ["/status", "/version", "/account"].contains(text)),
           AgentConfig.hasOverview(for: String(text.dropFirst())) {
            sendNotice = nil
            clearBox()
            showOverview(String(text.dropFirst()), project: projectDirectory)
            return true
        }
        if codexAsks(before: text) { return false }
        let runtime = store.runtime[tabID]
        // The state is the last the agent reported: one that was killed never took it back, and
        // its shell would run the message as a command.
        let agentRunning = runtime.map { !$0.exited && Self.takesInput($0) } ?? false && (provider == .custom || !store.agentIsGone(tabID))
        // A dialog takes Return as its answer: a permission or a question card, or one Claude
        // Code draws on the screen. The prompt waits until it's answered.
        if provider == .claude, agentRunning, runtime?.statusState == .blocked || store.dialogOnScreen(tabID) {
            let full = Handoffs.joined(text, tabID, to: provider)
            if !isCommand { model.echo(full, queued: true) }
            model.remember(text)
            clearBox()
            delivery.hold(.init(text: full, advance: advance && !isCommand), for: tabID, in: store)
            return true
        }
        // Behind the ones that wait already, or that Claude Code is only just taking.
        if provider == .claude, agentRunning {
            Timing.mark("send", tabID)
            let full = Handoffs.joined(text, tabID, to: provider)
            sent(text, as: full)
            clearBox()
            delivery.queue(.init(text: full, advance: advance && !isCommand), for: tabID, in: store)
            return true
        }
        if agentRunning || provider == .custom, (delivery.starting[tabID] ?? []).isEmpty {
            Timing.mark("send", tabID)
            let full = Handoffs.joined(text, tabID, to: provider)
            guard store.sendText(full, to: tabID, submit: true) else { sendNotice = "The session isn't running. Press ▶ to start it."; return false }
            sent(text, as: full)
            clearBox()
            if advance && !isCommand { store.advanceAfterSending(from: tabID) }
            if Self.opensDialog(text, provider: provider) {
                // The command draws on the terminal, not in the transcript: show it.
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.4) { TerminalPeek.shared.show(tabID, store: store, automatic: true) }
            }
            return true
        }
        // No agent yet, or a plain shell: start the agent the way ▶ does, then type the prompt.
        let agentName = isAgent ? provider.label : (UserDefaults.standard.string(forKey: Prefs.playAgent) == "codex" ? "Codex" : "Claude Code")
        if !delivery.isWaiting(tabID) { delivery.say("Starting \(agentName)…", tabID, lasts: true) }
        let full = isAgent ? Handoffs.joined(text, tabID, to: provider) : text
        // The prompt leaves the box now and shows as sending. Left in the box while the agent
        // starts, it looked stuck, and Return again sent it a second time.
        if isAgent, !isCommand { model.echo(full, queued: delivery.isWaiting(tabID)) }
        model.remember(text)
        clearBox()
        delivery.start(.init(text: full, echoed: isAgent, advance: advance && !isCommand), to: tabID, agent: agentName, in: store)
        return true
    }

    // What the box says when a message can't go yet, for as long as that is so.
    private static let codexAsks = "Answer Codex first, then send your draft."
    private static let geminiConnects = "Connect to Gemini, then send your draft."

    /// Shows the list Codex has open in its terminal, which would take the Return typed after `text`.
    private func codexAsks(before text: String) -> Bool {
        guard store.meetsCodexMenu(text, tabID) else { return false }
        sendNotice = Store.codexAsks
        TerminalPeek.shared.show(tabID, store: store, automatic: true)
        return true
    }

    /// Slash commands that open a dialog or print on the screen rather than into the conversation.
    /// Commands with an argument that just set something, and custom commands and skills, stay in chat.
    static func opensDialog(_ text: String, provider: SessionProvider) -> Bool {
        guard TranscriptParser.isCommand(text) else { return false }
        let words = text.split(whereSeparator: \.isWhitespace)
        let command = words.first.map { String($0.dropFirst()) } ?? ""
        let hasArgument = words.count > 1
        if provider == .codex { return true }
        let inChat: Set<String> = ["compact", "clear", "init", "review", "plan"]
        let setWithArgument: Set<String> = ["model", "effort", "add-dir"]
        if inChat.contains(command) { return false }
        if setWithArgument.contains(command) { return !hasArgument }
        let builtIn: Set<String> = ["mcp", "config", "permissions", "plugins", "plugin", "skills", "hooks", "agents", "memory",
                                    "resume", "rewind", "help", "login", "logout", "status", "usage", "context", "cost", "stats",
                                    "terminal-setup", "statusline", "bug", "release-notes", "upgrade", "export", "privacy-settings",
                                    "settings", "theme", "keybindings", "ide", "install-github-app", "install-slack-app", "model", "effort",
                                    "output-style", "tasks", "feedback", "btw", "diff", "copy", "sandbox", "chrome", "workflows"]
        // A custom command or skill replies in the conversation; anything else built in draws on screen.
        return builtIn.contains(command)
    }

    /// Puts a message back in the box, ahead of anything written since.
    private func giveBack(_ text: String) { ComposeDrafts.giveBack(Handoffs.returned(text, tabID), to: tabID) }

    /// `full` is what went out, with what the agent had to hear before it.
    private func sent(_ text: String, as full: String) {
        sendNotice = nil
        if isAgent, !TranscriptParser.isCommand(text) { model.echo(full, queued: store.runtime[tabID]?.statusState == .working) }
        model.remember(text)
    }

    /// The message is out, or waiting its turn with its text already taken: the box empties,
    /// attachments included, whichever way it went.
    private func clearDraft() {
        ComposeDrafts.text[tabID] = ""
        ComposeDrafts.attachments[tabID] = nil
        PromptShelf.shared.clear(tabID)
        ComposeDrafts.version += 1
        ComposeDrafts.save()
    }
}

/// The tail of the conversation drawn natively from the cached model: what shows for the
/// fraction of a second a pane's page takes to load and paint, so switching projects never
/// flashes blank. Plain text, no markdown, no tools detail; the page takes over.
struct TranscriptStandIn: View {
    let blocks: [ChatBlock]
    let notice: String?
    var loading = false
    /// The chat puts the agent's steps away.
    var steps = true

    var body: some View {
        let tail = Array(blocks.filter { steps || $0.kind != .tools }.suffix(14))
        VStack(alignment: .leading, spacing: 14) {
            if loading, tail.isEmpty {
                HStack(spacing: 8) {
                    ProgressView().controlSize(.small)
                    Text("Loading the conversation…").font(.system(size: 12)).foregroundStyle(.secondary)
                }
                .frame(maxWidth: .infinity)
            } else if tail.isEmpty, let notice {
                Text(notice).font(.system(size: 12)).foregroundStyle(.secondary).frame(maxWidth: .infinity)
            }
            ForEach(tail) { block in
                switch block.kind {
                case .user:
                    HStack { Spacer(minLength: 48); Text(Self.clip(block.text, 400)).font(.system(size: 13)).padding(.horizontal, 13).padding(.vertical, 9)
                        .background(.primary.opacity(0.07), in: RoundedRectangle(cornerRadius: 16)) }
                case .assistant:
                    Text(Self.clip(block.text, 1200)).font(.system(size: 13)).lineSpacing(3).frame(maxWidth: .infinity, alignment: .leading)
                case .tools:
                    VStack(alignment: .leading, spacing: 0) {
                        ForEach(block.tools.suffix(6)) { row in
                            HStack(spacing: 10) {
                                Text(row.name).font(.system(size: 10, weight: .semibold)).foregroundStyle(.secondary).frame(width: 52, alignment: .leading)
                                Text(row.title ?? row.detail).font(.system(size: 11, design: row.title == nil ? .monospaced : .default)).lineLimit(1).truncationMode(.middle)
                                Spacer()
                                Text(row.result ?? "Running").font(.system(size: 11)).foregroundStyle(.secondary).lineLimit(1)
                            }
                            .padding(.horizontal, 12).frame(height: 30)
                        }
                    }
                    .background(.primary.opacity(0.035), in: RoundedRectangle(cornerRadius: 8))
                    .overlay(RoundedRectangle(cornerRadius: 8).strokeBorder(.primary.opacity(0.09)))
                case .note:
                    Text(block.text).font(.system(size: 11)).foregroundStyle(.secondary).frame(maxWidth: .infinity)
                default:
                    EmptyView()
                }
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 14)
        // Longer than the pane, it shows its end, as the page does.
        .fixedSize(horizontal: false, vertical: true)
        .frame(maxWidth: .infinity, minHeight: 0, maxHeight: .infinity, alignment: .bottomLeading)
        .clipped()
    }

    private static func clip(_ text: String, _ limit: Int) -> String {
        text.count > limit ? String(text.prefix(limit)) + "…" : text
    }
}

/// What a session runs on and how full its context is, in one line: the model, and a meter of
/// the context against its window.
struct SessionReadout: View {
    @ObservedObject var model: SessionTranscript
    /// Only how full the context is.
    let brief: Bool
    @ObservedObject private var hooks: ClaudeLink

    init(tabID: UUID, model: SessionTranscript, brief: Bool = false) {
        self.model = model; self.brief = brief
        hooks = ClaudeHooks.shared.link(tabID)
    }

    var body: some View {
        HStack(spacing: 9) {
            if !brief, let name = model.lastModel {
                Text(TranscriptPanel.shortModel(name)).foregroundStyle(.secondary).lineLimit(1)
            }
            if let used = model.lastContext {
                let window = TranscriptPanel.contextWindow(model: model.lastModel, provider: model.provider, used: used, reported: reported)
                HStack(spacing: 5) {
                    if let window {
                        let share = min(1, Double(used) / Double(window))
                        ZStack(alignment: .leading) {
                            Capsule().fill(.primary.opacity(0.1))
                            Capsule().fill(share >= 0.9 ? Palette.error : share >= 0.75 ? Palette.needs : Palette.quiet)
                                .frame(width: max(3, 34 * share))
                        }
                        .frame(width: 34, height: 3)
                    }
                    ViewThatFits(in: .horizontal) {
                        Text(window.map { "\(TranscriptPanel.tokens(used)) of \(TranscriptPanel.tokens($0))" } ?? "\(TranscriptPanel.tokens(used)) context")
                        Text(TranscriptPanel.tokens(used))
                    }
                    .foregroundStyle(.secondary)
                    .monospacedDigit()
                }
                .help(help(used: used, window: window))
            }
        }
        .font(.system(size: 10))
        .lineLimit(1)
    }

    private var reported: Int? { model.provider == .claude ? hooks.window : model.contextWindow }

    private func help(used: Int, window: Int?) -> String {
        var text = "\(used.formatted()) tokens in the context of the latest reply"
        if let window { text += ", of the \(TranscriptPanel.tokens(window)) \(reported == nil ? "this model is assumed to hold" : "this session holds") (\(Int((Double(used) / Double(window) * 100).rounded()))%)" }
        text += "."
        if model.totalOut > 0 { text += " \(model.totalOut.formatted()) tokens written this session." }
        return text
    }
}
