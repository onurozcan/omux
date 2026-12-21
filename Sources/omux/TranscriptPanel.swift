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
    @StateObject private var model: SessionTranscript
    let tabID: UUID
    let name: String
    private let initialProvider: SessionProvider
    let theme: Theme
    /// In the main panel the session header above already names the session; only the metrics show.
    let compact: Bool
    /// The page this panel draws into; a page outlives the sessions it shows, so switching is a redraw, not a reload.
    let slot: String
    /// Sessions dragged onto the page's edges split the pane, as on a terminal.
    var hooks: DropHooks? = nil

    /// The session's provider: the agent running, else what the session is set up for. A shell
    /// becomes an agent session when the agent starts; a stopped agent session stays one.
    private var provider: SessionProvider {
        store.tab(tabID).map(store.transcriptProvider(of:)) ?? initialProvider
    }
    @State private var workingSince: Date?
    @State private var sendNotice: String?
    /// The reply as it appears on the terminal, ahead of the transcript file.
    @State private var liveText: String?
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
    /// Prompts held back while Claude Code shows a permission dialog, since Return there would answer it.
    @State private var held: [String] = []
    /// Prompts waiting for the agent to come up, sent in order once it has: the hand-off
    /// written on a switch, then what the user typed meanwhile.
    @State private var starting: [(text: String, echoed: Bool, advance: Bool)] = []
    @AppStorage(Prefs.accent) private var accentChoice = "neutral"
    @AppStorage(Prefs.transcriptFont) private var transcriptFont = ""
    @AppStorage(Prefs.transcriptSize) private var transcriptSize = 12.0
    @AppStorage(Prefs.transcriptWidth) private var transcriptWidth = "full"
    @AppStorage(Prefs.transcriptDensity) private var transcriptDensity = "comfortable"
    @AppStorage(Prefs.transcriptBubbles) private var transcriptBubbles = "tinted"
    @AppStorage(Prefs.transcriptTimestamps) private var transcriptTimestamps = true
    @AppStorage(Prefs.colorBlindPalette) private var colorBlindPalette = false
    @ObservedObject private var inspector = SessionInspector.shared
    private var style: TranscriptStyle {
        TranscriptStyle(accent: accentChoice, font: transcriptFont, size: transcriptSize, width: transcriptWidth,
                        density: transcriptDensity, bubbles: transcriptBubbles, timestamps: transcriptTimestamps, layout: transcriptLayout,
                        readingMode: Persistence.workspaceEnabled ? (inspector.layout.focus ? "focus" : "review") : "",
                        colorBlind: colorBlindPalette)
    }
    @AppStorage(Prefs.transcriptLayout) private var transcriptLayout = "cards"
    /// Whether the project is a git repository, checked once per folder rather than on every redraw.
    @State private var hasGit = false

    init(tab: TabItem, provider: SessionProvider, theme: Theme, compact: Bool = false, slot: String? = nil, hooks: DropHooks? = nil,
         claudeFile: @escaping () -> URL?, claudeFolder: @escaping () -> URL? = { nil }, codexThread: @escaping () -> String?) {
        tabID = tab.id
        name = tab.name
        initialProvider = provider
        self.theme = theme
        self.compact = compact
        self.slot = slot ?? "panel-\(tab.id.uuidString)"
        self.hooks = hooks
        // A page that already loaded for this slot redraws in place: no stand-in needed.
        _pageReady = State(initialValue: TranscriptPages.shared.isLoaded(self.slot))
        _model = StateObject(wrappedValue: TranscriptModels.shared.model(for: tab, provider: provider, claudeFile: claudeFile, claudeFolder: claudeFolder, codexThread: codexThread))
    }

    private var isAgent: Bool { provider.isAgent }

    var body: some View { WithRuntime(tabID) { _ in sessionBody } }

    /// Drawn again whenever this session's live state changes; see `WithRuntime`.
    @ViewBuilder private var sessionBody: some View {
        let runtime = store.runtime[tabID] ?? TabRuntime()
        let showStart = Persistence.workspaceEnabled && model.isEmptyConversation &&
            (runtime.statusState == nil || runtime.statusState == .idle || runtime.statusState == .done)
        let ready = pageReady && model.loaded
        VStack(spacing: 0) {
            header(runtime)
            ZStack {
                TranscriptWebView(slot: slot, tabID: tabID, model: model, blocksVersion: model.version, envelope: envelope(runtime), theme: theme, style: style,
                                  onClick: select, onDragEdge: hooks?.edgeChanged, onDropSession: hooks?.dropped, onMessage: handle)
                    .opacity(ready && !showStart ? 1 : 0)
                    .accessibilityHidden(!ready || showStart)
                if showStart {
                    SessionStartView(tabID: tabID)
                } else if !ready {
                    TranscriptStandIn(blocks: model.blocks, notice: model.notice, loading: !model.loaded)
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
                .onAppear { if runtime.statusState == .working { workingSince = Date() } }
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
                    // HQ watches its own delivery even while the view is hidden.
                    guard store.headquarters?.tab.id != tabID, !connected, provider == .codex,
                          let text = model.takeUnsent() else { return }
                    if store.isStarting(tabID) {
                        sendNotice = "Codex updated itself; sending again once it's back…"
                        startAndSend(text, agentName: "Codex", echoed: false)
                        return
                    }
                    ComposeDrafts.text[tabID] = text
                    ComposeDrafts.version += 1
                    sendNotice = "Codex quit before taking the prompt. It's back in the box."
                }
                .onChange(of: runtime.statusState) { old, state in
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
                    workingSince = state == .working ? (workingSince ?? Date()) : nil
                    if state != .working {
                        // The reply read off the screen stays until its record lands, so the turn
                        // doesn't show Done over a blank before the text; the record replaces it.
                        liveRead.key = nil
                        if liveText != nil {
                            let lingering = liveText
                            DispatchQueue.main.asyncAfter(deadline: .now() + 6) { if liveText == lingering, store.runtime[tabID]?.statusState != .working { liveText = nil } }
                        }
                    }
                    // The dialog is gone: what was held goes now, in order.
                    if state != .blocked { releaseHeld() }
                    // Idle and staying idle: nothing is waiting in the agent's queue any more.
                    if state != .working, state != .blocked, model.hasQueuedEchoes {
                        DispatchQueue.main.asyncAfter(deadline: .now() + 5) {
                            let now = store.runtime[tabID]?.statusState
                            if now != .working, now != .blocked { model.settleQueue() }
                        }
                    }
                }
                .onChange(of: model.version) { _, _ in
                    if replyPending, replyLanded { replyPending = false; Timing.mark("reply-shown", tabID) }
                    if liveText != nil, runtime.statusState != .working, !replyPending { liveText = nil }
                }
                .task(id: runtime.statusState == .working) {
                    // While the agent writes, follow the reply on the screen.
                    guard runtime.statusState == .working else { return }
                    while !Task.isCancelled {
                        readLive()
                        try? await Task.sleep(for: .milliseconds(700))
                    }
                }
            // The cards and the box are as wide as the conversation above them.
            cards(runtime)
                .frame(maxWidth: columnWidth)
                .frame(maxWidth: .infinity)
                .transition(.opacity)
                .animation(reduceMotion ? nil : .easeOut(duration: 0.16), value: runtime.statusState == .blocked)
            if inPane {
                // The panes share one box under them all; this pane tells it how to write here.
                Color.clear.frame(height: 0)
                    .onAppear { routeCompose() }
                    .onChange(of: provider) { _, _ in routeCompose() }
                    .onDisappear { PaneCompose.shared.remove(tabID) }
            } else {
                if store.headquarters?.tab.id == tabID {
                    HQDeliveryBar(id: tabID, provider: provider)
                        .frame(maxWidth: columnWidth)
                }
                ComposeBox(tabID: tabID, name: name, provider: provider, theme: theme, model: model, notice: $sendNotice, send: send, onFocus: select,
                           onQueue: { requeue(action: $0, id: $1) })
                    .frame(maxWidth: columnWidth)
                    .frame(maxWidth: .infinity)
                    .onTapGesture(perform: select)
            }
        }
        .background(Persistence.workspaceEnabled ? WorkspaceStyle.background : Color(nsColor: theme.background))
        .onAppear {
            TranscriptModels.shared.show(model)
            var ids = Set(store.allTabs.map { $0.tab.id })
            if let hq = store.headquarters { ids.insert(hq.tab.id) }
            TranscriptModels.shared.prune(keeping: ids, store: store)
            TranscriptPages.shared.prune(keeping: Set(ids.map(\.uuidString)).union(["single"]))
        }
        .onDisappear { TranscriptModels.shared.hide(model) }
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
        .task(id: baseDirectory) { hasGit = FileManager.default.fileExists(atPath: (baseDirectory as NSString).appendingPathComponent(".git")) }
        .onChange(of: provider) { _, now in model.switchTo(now) }
        // The conversation moved on, so whatever dialog the terminal showed is over.
        .onChange(of: model.version) { _, _ in TerminalPeek.shared.hideAutomatic(tabID) }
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

    // MARK: Header

    @ViewBuilder
    private func header(_ runtime: TabRuntime) -> some View {
        if compact, slot == "single" || Persistence.workspaceEnabled {
            // The window's own header carries the readout for the one session it shows.
        } else if compact {
            HStack(spacing: 10) {
                Spacer()
                SessionReadout(tabID: tabID, model: model)
            }
            .padding(.horizontal, 8)
            .frame(height: 22)
        } else {
            HStack(spacing: 8) {
                if let color = runtime.statusColor { Circle().fill(color).frame(width: 7, height: 7) }
                Text(name).font(.system(size: 11, weight: .semibold)).lineLimit(1)
                Text(provider.label).foregroundStyle(.secondary)
                Spacer()
                SessionReadout(tabID: tabID, model: model, terminal: false)
            }
            .font(.system(size: 11))
            .padding(.horizontal, 12)
            .frame(height: 28)
            .overlay(alignment: .bottom) { Hairline() }
        }
    }

    /// "claude-opus-5-5" → "Opus 5.5".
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

    /// The context window a Claude model works in, as far as its name tells: a million tokens
    /// for the models that have it, 200k otherwise. A session already past 200k has the larger
    /// one. Nil for other agents, whose windows omux doesn't know.
    static func contextWindow(model: String?, provider: SessionProvider, used: Int) -> Int? {
        guard provider == .claude, let id = model?.lowercased() else { return nil }
        let large = id.contains("[1m]") || id.contains("fable") || id.contains("mythos") || used > 200_000
        return large ? 1_000_000 : 200_000
    }

    // MARK: Cards

    @ViewBuilder
    private func cards(_ runtime: TabRuntime) -> some View {
        let pending = model.pendingTool
        if provider == .gemini, let session = store.gemini[tabID] {
            GeminiStatusCard(session: session, tabID: tabID, pending: pending)
        } else if provider == .claude, runtime.statusState == .blocked, let pending, pending.name == "ExitPlanMode", let plan = pending.new {
            PlanCard(tabID: tabID, plan: plan)
        } else if provider == .claude, runtime.statusState == .blocked,
                  runtime.awaitsQuestion || pending?.name == "AskUserQuestion" && !runtime.awaitsPermission {
            ClaudeQuestion(model: model)
        } else if runtime.awaitsPermission || codex.approval(for: tabID) != nil {
            PermissionButtons(tabID: tabID, presentation: .expanded, pending: pending)
        } else if provider == .codex, let input = codex.question(for: tabID) {
            CodexQuestionCard(input: input, tabID: tabID, source: codex.source(of: input, in: tabID)).id(input.id)
        } else if provider == .codex, runtime.statusState == .blocked {
            // Non-approval prompts without a structured question.
            Button { TerminalPeek.shared.show(tabID, store: store) } label: {
                Label(runtime.statusDetail ?? "Codex needs input", systemImage: "terminal")
                    .font(.system(size: 12)).lineLimit(2)
            }.buttonStyle(.plain).help("Inspect original prompt").padding(.vertical, 4)
        } else if provider == .claude, !runtime.exited, runtime.busy {
            // Starting only once a prompt was sent and waits for it: a stopped session's shell
            // is no start, whatever its screen shows.
            ScreenPromptCard(tabID: tabID, starting: runtime.statusState == nil && !starting.isEmpty)
        }
    }

    // MARK: What the page gets

    /// Everything but the blocks, which travel separately so a status tick doesn't resend them.
    private struct Envelope: Encodable {
        struct Status: Encodable { var state: String; var detail: String?; var since: Int?; var workedFor: String?; var live: String?; var queueEditable = false }
        struct Agent: Encodable {
            var id: String
            var description: String
            var activity: String
            var elapsed: String
            var finished: Bool
            var blocked: Bool
            var codex = false
            var gemini = false
        }
        struct Summary: Encodable { var started: Int?; var turns: Int; var files: Int; var branch: String?; var tokensOut: Int }
        var name: String
        var summary: Summary?
        var status: Status?
        var notice: String?
        var truncated: Bool
        var agents: [Agent]
        /// The session's folder is a Git checkout, so the Changes tab has something to show.
        var git: Bool
    }

    private func envelope(_ runtime: TabRuntime) -> String {
        var status: Envelope.Status?
        if isAgent {
            switch runtime.statusState {
            case .working:
                status = .init(state: "working", detail: runtime.statusDetail, since: workingSince.map { Int($0.timeIntervalSince1970 * 1000) }, live: liveText, queueEditable: provider == .claude)
            case .done where replyPending:
                status = .init(state: "working", since: heldSince.map { Int($0.timeIntervalSince1970 * 1000) }, live: liveText, queueEditable: provider == .claude)
            case .done:
                var worked: String?
                if let start = model.lastPrompt, let end = model.lastWrite, end.timeIntervalSince(start) >= 2 {
                    worked = SessionTranscript.duration(end.timeIntervalSince(start))
                }
                status = .init(state: "done", workedFor: worked, live: liveText)
            case .blocked where runtime.awaitsQuestion:
                status = .init(state: "blocked")
            case .blocked where provider != .codex && !runtime.awaitsPermission && model.pendingTool.map({ !["ExitPlanMode", "AskUserQuestion"].contains($0.name) }) ?? true:
                status = .init(state: "blocked", detail: runtime.statusDetail ?? runtime.statusKind)
            case .error:
                status = .init(state: "error", detail: runtime.statusDetail)
            case .idle where runtime.statusKind == "interrupted" && !model.endsWithInterruption:
                status = .init(state: "interrupted")
            default:
                if runtime.exited, !model.blocks.isEmpty { status = .init(state: "stopped") }
            }
        }
        let live = agents.list(tabID, provider).map {
            Envelope.Agent(id: $0.id, description: $0.name, activity: $0.label, elapsed: $0.elapsed,
                           finished: $0.finished, blocked: $0.blocked, codex: provider == .codex, gemini: provider == .gemini)
        }
        var summary: Envelope.Summary?
        if model.promptCount >= 1 {
            summary = .init(started: model.firstPrompt.map { Int($0.timeIntervalSince1970 * 1000) }, turns: model.promptCount,
                            files: model.filesTouched.count, branch: store.tab(tabID)?.worktree?.branch, tokensOut: model.totalOut)
        }
        let envelope = Envelope(name: name, summary: summary, status: status, notice: model.blocks.isEmpty ? model.notice : nil,
                                truncated: model.truncated, agents: live,
                                git: hasGit)
        let data = (try? JSONEncoder().encode(envelope)) ?? Data("{}".utf8)
        return String(decoding: data, as: UTF8.self)
    }

    /// A click or focus in this pane makes it the selected session, so its border lights up.
    private func select() {
        if store.foregroundSessionID != tabID { store.showConversation(tabID) }
    }

    /// The page's own column: Settings › Appearance › Transcript › Width.
    private var columnWidth: CGFloat {
        switch transcriptWidth {
        case "wide": 900
        case "narrow": 700
        default: Persistence.workspaceEnabled && inspector.layout.focus && transcriptLayout == "cards" ? 850 : .infinity
        }
    }

    /// One of several panes on screen, as opposed to the one session the window shows.
    private var inPane: Bool { slot != "single" && compact }

    private func routeCompose() {
        PaneCompose.shared.set(.init(provider: provider, model: model, notice: $sendNotice, send: send, queue: { requeue(action: $0, id: $1) }), for: tabID)
    }

    // MARK: Streaming from the screen

    /// While the agent works, the reply it's writing is on the terminal before it's in the
    /// transcript: the text after the last reply marker, up to the prompt box.
    /// Whether the turn's reply is in the transcript: its last block of the conversation is the
    /// assistant's text, not the prompt or a tool call still ahead of it.
    private var replyLanded: Bool {
        model.blocks.last { [.user, .assistant, .tools, .thinking].contains($0.kind) }?.kind == .assistant
    }

    /// `final` reads once more as the turn ends, for a reply written since the last look.
    private func readLive(final: Bool = false) {
        guard provider == .claude, final || store.runtime[tabID]?.statusState == .working else { return }
        // Nothing new on the screen and nothing new in the transcript: the last read still holds.
        guard final || liveRead.changed(to: LiveReadKey(output: store.outputGeneration(tabID), version: model.version)) else { return }
        let lines = store.screenLines(tabID, count: 60)
        guard let start = lines.lastIndex(where: { line in
            let t = line.trimmingCharacters(in: .whitespaces)
            // A reply, not a tool call such as "● Bash(npm test)".
            return t.hasPrefix(ClaudeScreen.reply) && t.range(of: #"^● [A-Z][A-Za-z]+\("#, options: .regularExpression) == nil
        }) else { if liveText != nil { liveText = nil }; return }
        var collected: [String] = [String(lines[start].trimmingCharacters(in: .whitespaces).dropFirst(ClaudeScreen.reply.count))]
        for line in lines[(start + 1)...] {
            let t = line.trimmingCharacters(in: .whitespaces)
            if ClaudeScreen.replyEnds.contains(where: { t.hasPrefix($0) }) { break }
            collected.append(line.trimmingCharacters(in: .whitespaces))
        }
        var text = collected.joined(separator: "\n").trimmingCharacters(in: .whitespacesAndNewlines)
        if text.count > 1500 { text = "…" + text.suffix(1500) }
        // Already in the transcript: the file caught up.
        if let last = model.blocks.last(where: { $0.kind == .assistant }), !text.isEmpty,
           last.text.replacingOccurrences(of: "\n", with: " ").hasPrefix(text.prefix(80).replacingOccurrences(of: "\n", with: " ")) { text = "" }
        let value = text.isEmpty ? nil : text
        if value != liveText { liveText = value }
    }

    // MARK: Messages from the page

    private func handle(_ message: [String: Any]) {
        switch message["type"] as? String {
        case "reuse", "reviewTurn", "saveReply":
            guard Persistence.workspaceEnabled, let id = message["id"] as? Int,
                  message["session"] as? String == tabID.uuidString,
                  model.blocks.indices.contains(id), let group = store.group(containing: tabID) else { return }
            let block = model.blocks[id]
            if store.headquarters?.tab.id == tabID {
                if message["type"] as? String == "reuse", block.kind == .user {
                    PromptShelf.shared.reuse(block.text, in: tabID)
                } else { sendNotice = "Open a project to review changes or save notes." }
                return
            }
            select()
            RailState.shared.noteSelection(in: store)
            inspector.select(group.id)
            switch message["type"] as? String {
            case "reuse" where block.kind == .user:
                PromptShelf.shared.reuse(block.text, in: tabID)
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
        case "path":
            guard let raw = message["path"] as? String else { return }
            if let group = store.group(containing: tabID), group.isRemote {
                // A path on the session's machine: the Files tab gets it from there.
                let folder = store.runtime[tabID]?.cwd ?? store.tab(tabID)?.directory ?? group.directory ?? "~"
                store.previewRequest = raw.hasPrefix("/") || raw.hasPrefix("~") ? raw : folder + "/" + raw
                return
            }
            if let path = locate(raw) { store.preview(path) } else { sendNotice = "Couldn't find \(raw) in this project." }
        case "agent":
            guard let id = message["id"] as? String, message["session"] as? String == tabID.uuidString else { return }
            if let agent = agents.list(tabID, provider).first(where: { $0.id == id }) {
                store.openAgentTranscript(agent, in: tabID)
            }
        // The page draws what agents and tools wrote, so what it asks for is checked against
        // what omux put on it: a message from it is a request, not the user's word.
        case "send":
            // "Send again" on one of the user's own prompts: nothing else is sent as theirs.
            if let text = message["text"] as? String, model.blocks.contains(where: { $0.kind == .user && $0.text == text }) { send(text) }
        case "manage":
            // The real command, which opens the agent's dialog on the terminal: the one an
            // overview on the page carries, and no other.
            if provider != .gemini, let command = message["command"] as? String, command.hasPrefix("/"), !command.contains(" "),
               model.blocks.contains(where: { $0.info?.command == command }),
               store.sendText(command, to: tabID, submit: true) {
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.4) { TerminalPeek.shared.show(tabID, store: store, automatic: true) }
            }
        case "config":
            configure(message)
        case "rendered":
            guard message["session"] as? String == tabID.uuidString else { return }
            pageReady = true
        case "queue":
            if let action = message["action"] as? String, let id = message["id"] as? Int { requeue(action: action, id: id) }
        case "interrupt":
            // Escape with the conversation focused: stop the agent, as the stop button does.
            if isAgent { store.interruptTurn(tabID) }
        case "quote":
            if let text = message["text"] as? String {
                let quoted = text.split(separator: "\n", omittingEmptySubsequences: false).map { "> " + $0 }.joined(separator: "\n")
                ComposeDrafts.text[tabID] = (ComposeDrafts.text[tabID] ?? "") + quoted + "\n\n"
                ComposeDrafts.version += 1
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
        case "mcp-remove":
            guard AgentConfig.validName(name), scopes.contains(arg) else { return }
            work = { await AgentConfig.run(tool == "codex" ? ["mcp", "remove", name] : ["mcp", "remove", "-s", arg, name], tool: tool, project: project) }
        case "mcp-login", "mcp-reconnect":
            guard Self.validServerName(name) else { return }
            let option = action == "mcp-login" ? "Authenticate" : "Reconnect"
            // In the session's own /mcp dialog, so the running session gets the connection.
            if tool == "claude", let rt = store.runtime[tabID], !rt.exited, rt.statusState != nil, rt.statusState != .working {
                Task { @MainActor in
                    let result = await mcpDialog(server: name, option: option)
                    model.note(result)
                    refresh("mcp", block: blockID, project: project)
                }
                return
            }
            guard action == "mcp-login", AgentConfig.validName(name) else {
                model.note(action == "mcp-login" ? "Start the session to sign in to \(name)." : "Start the session to reconnect \(name)."); return
            }
            // No running session: the CLI signs in, in a terminal of its own, and sessions started afterwards connect.
            model.note("Signing in to \(name): finish in the browser. Sessions started afterwards will be connected.")
            work = { await AgentConfig.run(["mcp", "login", name], tool: tool, pty: true, project: project) }
        case "mcp-logout":
            guard AgentConfig.validName(name) else { return }
            work = { await AgentConfig.run(["mcp", "logout", name], tool: tool, project: project) }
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
        case "plugin-enable", "plugin-disable", "plugin-uninstall":
            guard tool == "claude" else { return }
            kind = "plugins"
            let parts = arg.split(separator: "|", maxSplits: 1).map(String.init)
            let id = parts.first ?? ""
            let scope = parts.count > 1 && scopes.contains(parts[1]) ? parts[1] : "user"
            guard id.range(of: #"^[\w.-]+@[\w.-]+$"#, options: .regularExpression) != nil else { return }
            let verb = String(action.dropFirst("plugin-".count))
            work = { await AgentConfig.run(["plugin", verb, "-s", scope, id], project: project) }
        case "perm-add":
            kind = "permissions"
            let rule = (fields["rule"] ?? "").trimmingCharacters(in: .whitespaces)
            let ruleKind = fields["kind"] ?? "allow"
            let file = AgentConfig.settingsFile(scope: fields["scope"] ?? "user", project: project)
            if let error = AgentConfig.editPermission(kind: ruleKind, rule: rule, file: file, add: true) { model.note("Couldn't add the rule: " + error) }
            else { model.note("Added \(ruleKind) rule \(rule). Applies to sessions started afterwards.") }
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
        // A row's button: "mcp-remove" is "remove" on a row of the servers' overview.
        let verb = action.split(separator: "-", maxSplits: 1).last.map(String.init) ?? action
        let arg = message["arg"] as? String ?? ""
        return overview.rows.contains { row in
            guard row.actions.contains(verb), row.arg == arg else { return false }
            if action.hasPrefix("perm-") { return row.name == message["kind"] as? String && row.detail == message["rule"] as? String }
            return row.name == message["name"] as? String
        }
    }

    /// Reorders or removes a queued prompt. Claude Code only lets the newest queued message be
    /// pulled back (↑ into the prompt, ⌃U to clear), so the queue is drained newest first and
    /// sent again in the order wanted.
    private func requeue(action: String, id: Int) {
        guard provider == .claude, store.runtime[tabID]?.statusState == .working else { return }
        // ⌃X ⌃S: Claude Code interrupts the turn and takes the queue now.
        if action == "now" { store.sendKeys("\u{18}\u{13}", to: tabID); return }
        // Only prompts Claude Code has confirmed as queued; one still on its way can't be pulled back yet.
        let queued = model.blocks.filter { $0.kind == .user && $0.pending == .queued }
        guard let index = queued.firstIndex(where: { $0.id == id }) else { return }
        if model.blocks.contains(where: { $0.kind == .user && $0.pending == .queuing }) { model.note("A prompt is still on its way to the queue; try again in a moment."); return }
        // ⌃U clears one line of the prompt, so a multi-line prompt can't be pulled back cleanly.
        if queued.contains(where: { $0.text.contains("\n") }) { model.note("A queued prompt spans several lines; reorder it with ↑ in the terminal."); return }
        var texts = queued.map(\.text)
        switch action {
        case "remove": texts.remove(at: index)
        case "up" where index > 0: texts.swapAt(index, index - 1)
        case "down" where index < texts.count - 1: texts.swapAt(index, index + 1)
        default: return
        }
        for block in queued { model.dismissEcho(block.id) }
        let count = queued.count
        Task { @MainActor in
            for _ in 0..<count {
                store.sendKeys("\u{1b}[A", to: tabID)
                try? await Task.sleep(for: .milliseconds(220))
                store.sendKeys("\u{15}", to: tabID)
                try? await Task.sleep(for: .milliseconds(220))
            }
            for text in texts {
                if store.sendText(text, to: tabID, submit: true) { model.echo(text, queued: true) }
                try? await Task.sleep(for: .milliseconds(400))
            }
        }
    }

    private func refresh(_ kind: String, block: Int, project: String) {
        showOverview(kind, project: project, replacing: block)
    }

    private func showOverview(_ kind: String, project: String, replacing block: Int? = nil) {
        guard store.group(containing: tabID)?.isRemote != true else { return }
        let agent: SessionProvider = provider.isAgent ? provider : .claude
        Task { @MainActor in
            guard let overview = await HarnessCatalog.load(kind, project: project, provider: agent, tab: tabID),
                  store.tab(tabID) != nil, model.provider == agent || provider == .shell else { return }
            model.presentTools(overview, project: project, replacing: block)
        }
    }

    /// Server names as Claude Code shows them: "hubspot", "claude.ai Gmail", "plugin:x:y".
    private static func validServerName(_ name: String) -> Bool {
        name.range(of: #"^[\w.:-]+( [\w.:-]+)*$"#, options: .regularExpression) != nil && name.count <= 80
    }

    // MARK: The /mcp dialog

    /// Drives Claude Code's /mcp dialog on the terminal: opens it, moves to the server, opens
    /// it, picks the option, waits for it, and closes the dialog. The terminal shows meanwhile.
    private func mcpDialog(server: String, option: String) async -> String {
        func screen() -> [String] { store.screenLines(tabID, count: 60) }
        func wait(_ seconds: Double, until condition: () -> Bool) async -> Bool {
            let end = Date().addingTimeInterval(seconds)
            while Date() < end {
                if condition() { return true }
                try? await Task.sleep(for: .milliseconds(150))
            }
            return condition()
        }
        /// What the highlighted row says: the text after ❯, without the status mark and column.
        func highlighted() -> String? {
            guard let line = screen().last(where: { $0.contains("❯") }), let mark = line.range(of: "❯") else { return nil }
            var text = String(line[mark.upperBound...]).trimmingCharacters(in: .whitespaces)
            while let first = text.first, "✔✓⚠!✘✗◯○● ".contains(first) { text.removeFirst() }
            return text.components(separatedBy: "  ").first?.trimmingCharacters(in: .whitespaces)
        }
        func closeDialog() async {
            store.sendKeys("\u{1b}", to: tabID)
            try? await Task.sleep(for: .milliseconds(300))
            if screen().contains(where: { $0.contains("Esc to") }) { store.sendKeys("\u{1b}", to: tabID) }
        }
        TerminalPeek.shared.show(tabID, store: store, automatic: true)
        guard store.sendText("/mcp", to: tabID, submit: true) else { return "The session isn't running." }
        guard await wait(6, until: { screen().contains { $0.contains("Manage MCP servers") } }) else { return "The /mcp dialog didn't open." }
        try? await Task.sleep(for: .milliseconds(300))
        // Down the list until the highlight is on the server.
        var last: String?
        var found = false
        for _ in 0..<80 {
            let now = highlighted()
            if now == server { found = true; break }
            if let now, now == last { break }
            last = now
            store.sendKeys("\u{1b}[B", to: tabID)
            try? await Task.sleep(for: .milliseconds(120))
        }
        guard found else { await closeDialog(); return "\(server) isn't in the session's /mcp list." }
        store.sendKeys("\r", to: tabID)
        guard await wait(4, until: { screen().contains { $0.contains("Esc to back") } }) else { await closeDialog(); return "Couldn't open \(server) in the dialog." }
        try? await Task.sleep(for: .milliseconds(200))
        // Along the options until the highlight is on the one asked for: "1. Authenticate".
        var picked = false
        last = nil
        for _ in 0..<6 {
            let now = highlighted().map { $0.replacingOccurrences(of: #"^\d+\. ?"#, with: "", options: .regularExpression) }
            if let now, now.hasPrefix(option) || (option == "Authenticate" && now.hasPrefix("Re-authenticate")) { picked = true; break }
            if let now, now == last { break }
            last = now
            store.sendKeys("\u{1b}[B", to: tabID)
            try? await Task.sleep(for: .milliseconds(150))
        }
        guard picked else { await closeDialog(); return "\(server) has no \(option) option right now." }
        store.sendKeys("\r", to: tabID)
        if option == "Authenticate" {
            // The browser opens; the dialog reports when the server is connected.
            let done = await wait(180, until: { screen().contains { $0.contains("✔ connected") || $0.contains("✓ connected") } })
            await closeDialog()
            return done ? "\(server) is signed in and connected in this session." : "Sign-in to \(server) didn't finish. The browser may still be waiting."
        }
        let done = await wait(20, until: { screen().contains { $0.contains("✔ connected") || $0.contains("✓ connected") } })
        await closeDialog()
        return done ? "\(server) reconnected." : "\(server) didn't reconnect; its details are in the terminal's /mcp."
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
            store.remoteDraft = (words.count > 1 ? words[1] : "", words.count > 2 ? words[2...].joined(separator: " ") : "")
            store.showRemoteProject = true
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

    private func send(_ text: String, advance: Bool = false) {
        let text = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return }
        if provider == .codex, store.inputDialogOpen(tabID) {
            sendNotice = "Answer Codex first, then send your draft."
            return
        }
        if machineCommand(text) { return }
        if provider == .gemini, store.usesGemini(tabID) {
            if let section = AgentSection.command(text) {
                sendNotice = nil
                clearDraft()
                showOverview(section.rawValue, project: projectDirectory)
                return
            }
            if text == "/auth" { clearDraft(); store.openGeminiCLI(for: tabID); return }
            guard let session = store.gemini[tabID], session.ready else {
                store.prepareGemini(tabID)
                sendNotice = "Connect to Gemini, then send your draft."
                return
            }
            guard session.send(text) else { sendNotice = "Wait for Gemini to finish before sending this draft."; return }
            sendNotice = nil
            clearDraft()
            if advance { store.advanceAfterSending(from: tabID) }
            return
        }
        // Overviews omux can draw from the agent's files, instead of the terminal's dialog.
        // Not for a session on another machine: the files that count are there, and the
        // agent's own dialog reads those.
        if provider != .custom, text.hasPrefix("/"), !text.contains(" "), store.group(containing: tabID)?.isRemote != true,
           !(provider == .codex && ["/status", "/version", "/account"].contains(text)),
           AgentConfig.hasOverview(for: String(text.dropFirst())) {
            sendNotice = nil
            ComposeDrafts.text[tabID] = ""
            ComposeDrafts.version += 1
            showOverview(String(text.dropFirst()), project: projectDirectory)
            return
        }
        if store.headquarters?.tab.id == tabID, provider == .codex || provider == .claude {
            sendNotice = nil
            store.hqDelivery.send(text, id: tabID, store: store, model: model) {
                sent(text)
                if advance && !text.hasPrefix("/") { store.advanceAfterSending(from: tabID) }
                if Self.opensDialog(text, provider: provider) {
                    TerminalPeek.shared.show(tabID, store: store, automatic: true)
                }
            }
            return
        }
        let runtime = store.runtime[tabID]
        let agentRunning = runtime.map { !$0.exited && Self.takesInput($0) } ?? false
        // A dialog takes Return as its answer: a permission or a question card, or one Claude
        // Code draws on the screen. The prompt waits until it's answered.
        if provider == .claude, !(runtime?.exited ?? true), !text.hasPrefix("/"),
           runtime?.awaitsPermission == true || runtime?.statusState == .blocked || store.dialogOnScreen(tabID) {
            held.append(text)
            model.echo(text, queued: true)
            model.remember(text)
            clearDraft()
            sendNotice = "Held until the dialog is answered"
            if runtime?.statusState != .blocked { releaseHeldWhenDialogGone() }
            return
        }
        if agentRunning || provider == .custom {
            Timing.mark("send", tabID)
            if store.sendText(text, to: tabID, submit: true) {
                sent(text)
                if advance && !text.hasPrefix("/") { store.advanceAfterSending(from: tabID) }
                if Self.opensDialog(text, provider: provider) {
                    // The command draws on the terminal, not in the transcript: show it.
                    DispatchQueue.main.asyncAfter(deadline: .now() + 0.4) { TerminalPeek.shared.show(tabID, store: store, automatic: true) }
                }
            } else { sendNotice = "The session isn't running. Press ▶ to start it." }
            return
        }
        // No agent yet, or a plain shell: start the agent the way ▶ does, then type the prompt.
        let agentName = isAgent ? provider.label : (UserDefaults.standard.string(forKey: Prefs.playAgent) == "codex" ? "Codex" : "Claude Code")
        sendNotice = "Starting \(agentName)…"
        // The prompt leaves the box now and shows as sending. Left in the box while the agent
        // starts, it looked stuck, and Return again sent it a second time.
        if isAgent { model.echo(text, queued: !starting.isEmpty) }
        model.remember(text)
        clearDraft()
        startAndSend(text, agentName: agentName, echoed: isAgent, advance: advance && !text.hasPrefix("/"))
    }

    /// Starts the agent (a no-op while it's already starting) and types the prompt once its
    /// input box is up. An agent that comes and went first is started again when Codex asked
    /// for that after updating itself; otherwise the prompt stays for the user.
    private func startAndSend(_ text: String, agentName: String, echoed: Bool, advance: Bool = false) {
        starting.append((text, echoed, advance))
        // A wait is already on; it sends this too, after what came before it.
        guard starting.count == 1 else { return }
        store.start(tabID)
        Task { @MainActor in
            defer { starting = [] }
            // The agent never took the prompts: their echoes go, and the text comes back to the box.
            @MainActor func giveBack() {
                _ = model.takeUnsent()
                ComposeDrafts.text[tabID] = starting.map(\.text).joined(separator: "\n\n")
                ComposeDrafts.version += 1
            }
            var sawAgent = false
            // How long Claude Code's own prompt box has been on screen without a status report.
            var promptShown = 0
            // Half-seconds with no agent in the shell and none on its way, and whether the
            // start has been asked for a second time.
            var idle = 0, retried = false
            for _ in 0..<240 {
                try? await Task.sleep(for: .milliseconds(500))
                guard let rt = store.runtime[tabID], !rt.exited else { continue }
                if rt.statusState == .error { giveBack(); sendNotice = "Couldn't start: " + (rt.statusDetail ?? "see the terminal"); return }
                // The prompt goes into the agent's input box, not a shell: Codex's TUI exits
                // on its own after updating itself, and would take the text with it. Its box
                // on the screen is the sure sign it's up. Claude Code reports its status as
                // soon as it's ready; typed at before that, it has been seen to stop reporting.
                if rt.provider == .codex, Store.showsChoice(store.screenLines(tabID)) {
                    sawAgent = true
                    sendNotice = "Codex asks something first. Answer it in the terminal; your message follows."
                    continue
                }
                let composer = rt.provider == .codex && !store.isStarting(tabID) && store.composerVisible(tabID)
                // A resumed Claude Code sometimes never reports: its prompt box, steady on the
                // screen for five seconds, is then taken as the sign it is up.
                if rt.provider != .codex, store.shellRunsAgent(tabID), ClaudeScreen.showsPrompt(store.screenLines(tabID, count: 14)) { promptShown += 1 } else { promptShown = 0 }
                if composer || promptShown >= 10 || (Self.takesInput(rt) && (rt.provider != .codex || rt.tuiReady)) {
                    // A beat for the prompt to be ready for input.
                    try? await Task.sleep(for: .seconds(1))
                    for (index, queued) in starting.enumerated() {
                        // The agent is busy with the first one: the next lands in its queue,
                        // once it has settled into the turn (typed right away, it's dropped).
                        if index > 0 {
                            try? await Task.sleep(for: .seconds(2.5))
                            // The last one still sits in the box: its Return was lost to the
                            // TUI's start-up. Again, or the next would be typed onto it.
                            if !store.inputDialogOpen(tabID), Store.inputHolds(Store.inputHead(of: starting[index - 1].text), in: store.screenLines(tabID)) {
                                store.sendKeys("\r", to: tabID)
                                try? await Task.sleep(for: .seconds(1))
                            }
                        }
                        while store.inputDialogOpen(tabID) {
                            guard !Task.isCancelled, store.runtime[tabID]?.exited == false else { return }
                            try? await Task.sleep(for: .milliseconds(250))
                        }
                        guard store.sendText(queued.text, to: tabID, submit: true) else { continue }
                        if queued.echoed { sendNotice = nil } else { sent(queued.text) }
                        if queued.advance { store.advanceAfterSending(from: tabID) }
                    }
                    return
                }
                let running = store.shellRunsAgent(tabID)
                if running { sawAgent = true; continue }
                // Nothing came up in the shell: the start was turned away, by a shell still
                // busy with its own start-up. Asked once more, now that it has settled.
                idle = sawAgent || store.isStarting(tabID) ? 0 : idle + 1
                if idle == 6, !retried { retried = true; store.start(tabID); continue }
                guard sawAgent, !store.isStarting(tabID) else { continue }
                // The agent came and went. omux starts Codex again after its self-update;
                // anything else is for the user to see in the terminal.
                store.refreshBusy(tabID)
                if store.isStarting(tabID) || store.shellRunsAgent(tabID) {
                    sawAgent = false
                    sendNotice = "\(agentName) updated itself; starting it again…"
                    continue
                }
                giveBack()
                sendNotice = "\(agentName) quit before taking the prompt. Its last words are in the terminal; the prompt is back in the box."
                return
            }
            giveBack()
            sendNotice = "The session didn't report ready. The prompt is back in the box; send it once the agent is at its prompt."
        }
    }

    /// Sends what was held behind a dialog, in order. One at a time with a pause between: pasted
    /// together, they would land in the input box as one prompt, and Claude Code drops a second
    /// prompt typed before it has settled into the turn the first one starts.
    private func releaseHeld() {
        guard !held.isEmpty else { return }
        let texts = held; held = []
        if sendNotice?.hasPrefix("Held") == true { sendNotice = nil }
        Task { @MainActor in
            for (index, text) in texts.enumerated() {
                if index > 0 { try? await Task.sleep(for: .seconds(2.5)) }
                _ = store.sendText(text, to: tabID, submit: true)
            }
        }
    }

    /// A dialog drawn on the screen leaves no status change to wait for: watch the screen.
    private func releaseHeldWhenDialogGone() {
        Task { @MainActor in
            for _ in 0..<240 {
                try? await Task.sleep(for: .milliseconds(500))
                guard !held.isEmpty else { return }
                if store.dialogOnScreen(tabID) || store.runtime[tabID]?.statusState == .blocked { continue }
                // A beat: after a model switch Claude Code re-reads its history first.
                try? await Task.sleep(for: .milliseconds(800))
                releaseHeld()
                return
            }
        }
    }

    /// Slash commands that open a dialog or print on the screen rather than into the conversation.
    /// Commands with an argument that just set something, and custom commands and skills, stay in chat.
    static func opensDialog(_ text: String, provider: SessionProvider) -> Bool {
        guard text.hasPrefix("/") else { return false }
        let words = text.split(whereSeparator: \.isWhitespace)
        let command = words.first.map { String($0.dropFirst()) } ?? ""
        let hasArgument = words.count > 1
        if provider == .codex { return true }
        let inChat: Set<String> = ["compact", "clear", "init", "review", "pr-comments", "plan"]
        let setWithArgument: Set<String> = ["model", "effort", "add-dir"]
        if inChat.contains(command) { return false }
        if setWithArgument.contains(command) { return !hasArgument }
        let builtIn: Set<String> = ["mcp", "config", "permissions", "plugins", "plugin", "skills", "hooks", "agents", "memory", "doctor",
                                    "resume", "rewind", "help", "login", "logout", "status", "usage", "context", "cost", "vim",
                                    "terminal-setup", "statusline", "bug", "release-notes", "upgrade", "export", "privacy-settings",
                                    "settings", "theme", "keybindings", "ide", "install-github-app", "install-slack-app", "model", "effort",
                                    "output-style", "tasks", "todos", "feedback"]
        // A custom command or skill replies in the conversation; anything else built in draws on screen.
        return builtIn.contains(command)
    }

    private func sent(_ text: String) {
        sendNotice = nil
        if isAgent, !text.hasPrefix("/") { model.echo(text, queued: store.runtime[tabID]?.statusState == .working) }
        model.remember(text)
        clearDraft()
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

    var body: some View {
        let tail = Array(blocks.suffix(14))
        VStack(alignment: .leading, spacing: 14) {
            Spacer(minLength: 0)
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
                        .background(Color.accent.opacity(0.16), in: RoundedRectangle(cornerRadius: 12)) }
                case .assistant:
                    Text(Self.clip(block.text, 1200)).font(.system(size: 13)).lineSpacing(3).frame(maxWidth: .infinity, alignment: .leading)
                case .tools:
                    VStack(alignment: .leading, spacing: 0) {
                        ForEach(block.tools.suffix(6)) { row in
                            HStack(spacing: 10) {
                                Text(row.name).font(.system(size: 10, weight: .semibold)).foregroundStyle(.secondary).frame(width: 52, alignment: .leading)
                                Text(row.detail).font(.system(size: 11, design: .monospaced)).lineLimit(1).truncationMode(.middle)
                                Spacer()
                                Text(row.result ?? "Running").font(.system(size: 11)).foregroundStyle(.secondary).lineLimit(1)
                            }
                            .padding(.horizontal, 12).frame(height: 30)
                        }
                    }
                    .background(.primary.opacity(0.035), in: RoundedRectangle(cornerRadius: 9))
                    .overlay(RoundedRectangle(cornerRadius: 9).strokeBorder(.primary.opacity(0.09)))
                case .note:
                    Text(block.text).font(.system(size: 10.5)).foregroundStyle(.secondary).frame(maxWidth: .infinity)
                default:
                    EmptyView()
                }
            }
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 14)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottomLeading)
        .clipped()
    }

    private static func clip(_ text: String, _ limit: Int) -> String {
        text.count > limit ? String(text.prefix(limit)) + "…" : text
    }
}

/// What a session runs on and how full its context is, in one line: the model, a meter of the
/// context against its window, and the way to the terminal underneath.
struct SessionReadout: View {
    @EnvironmentObject var store: Store
    @ObservedObject private var peek = TerminalPeek.shared
    let tabID: UUID
    @ObservedObject var model: SessionTranscript
    var terminal = true

    var body: some View {
        HStack(spacing: 9) {
            if let name = model.lastModel {
                Text(TranscriptPanel.shortModel(name)).foregroundStyle(.secondary).lineLimit(1)
            }
            if let used = model.lastContext {
                let window = TranscriptPanel.contextWindow(model: model.lastModel, provider: model.provider, used: used)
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
                    Text(window.map { "\(TranscriptPanel.tokens(used)) of \(TranscriptPanel.tokens($0))" } ?? "\(TranscriptPanel.tokens(used)) context")
                        .foregroundStyle(.secondary)
                        .monospacedDigit()
                        .lineLimit(1)
                }
                .help(help(used: used, window: window))
            }
            if terminal {
                // An eye, not a terminal: this looks behind the session, it doesn't open a shell.
                // One button both ways: filled and lit while the terminal is what shows.
                let peeking = peek.tabs.contains(tabID)
                Button { if peeking { peek.hide(tabID) } else { peek.show(tabID, store: store) } } label: {
                    Image(systemName: peeking ? "eye.fill" : "eye")
                }
                .buttonStyle(IconButtonStyle())
                .foregroundStyle(peeking ? AnyShapeStyle(.primary) : AnyShapeStyle(.secondary))
                .background(.primary.opacity(peeking ? 0.14 : 0), in: RoundedRectangle(cornerRadius: 5, style: .continuous))
                .help(peeking ? "Back to the conversation (⌥⌘P)" : "Show this session's terminal (⌥⌘P): for dialogs like /config, or to see the raw screen")
            }
        }
        .font(.system(size: 10))
        .lineLimit(1)
    }

    private func help(used: Int, window: Int?) -> String {
        var text = "\(used.formatted()) tokens in the context of the latest reply"
        if let window { text += ", of the \(TranscriptPanel.tokens(window)) this model is assumed to hold (\(Int((Double(used) / Double(window) * 100).rounded()))%)" }
        text += "."
        if model.totalOut > 0 { text += " \(model.totalOut.formatted()) tokens written this session." }
        return text
    }
}
