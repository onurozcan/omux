import AppKit
import Combine
import OmuxCLIProtocol
import OmuxHostKit
import SwiftUI

extension UUID: @retroactive Identifiable {
    public var id: UUID { self }
}

/// One session's live state, published to the views that show that session and to no others.
@MainActor
final class SessionState: ObservableObject {
    @Published fileprivate(set) var runtime: TabRuntime
    init(_ runtime: TabRuntime) { self.runtime = runtime }
    /// Stands in where no session is selected.
    static let none = SessionState(TabRuntime())
}

/// Draws its content again when one session's live state changes. The content reads the state
/// as before, from `store.runtime`; this only says when to look again.
struct WithRuntime<Content: View>: View {
    @ObservedObject private var session: SessionState
    private let content: (TabRuntime) -> Content

    init(_ id: UUID?, @ViewBuilder content: @escaping (TabRuntime) -> Content) {
        session = Store.shared.session(id)
        self.content = content
    }

    var body: some View { content(session.runtime) }
}

@MainActor
final class Store: ObservableObject {
    static let shared = Store()

    @Published var groups: [TabGroup]
    /// Sessions explicitly opened in the workspace composer, without changing the project's default view.
    @Published var composerSessions = Set<UUID>()
    private(set) var gemini: [UUID: GeminiSession] = [:]
    /// The session whose row asks "Close?", or the project whose idle shells' row does.
    @Published var closingID: UUID?
    @Published var selectedTabID: UUID? {
        didSet {
            // Going to another session leaves the question unanswered.
            if closingID != nil, selectedTabID != oldValue { closingID = nil }
            // Deferred: this fires inside the List's selection update.
            guard let id = selectedTabID else { return }
            HomeState.shared.leave()
            if let maximized = maximizedID, maximized != id { maximizedID = nil }
            DispatchQueue.main.async { [weak self] in
                self?.sawPanes()
                self?.refreshBusy(id)
            }
        }
    }
    /// Every session's live state. Not published: a status line changes many times a turn, and
    /// publishing it here redrew every view of every session. A session's own views watch its
    /// `SessionState` (through `WithRuntime`); the store announces only the changes that matter
    /// beyond the session, such as it starting to work or asking for attention. See `update`.
    private(set) var runtime: [UUID: TabRuntime] = [:] {
        didSet {
            let count = runtime.values.filter(\.needsAttention).count
            guard count != attentionCount else { return }
            attentionCount = count
            NSApp.dockTile.badgeLabel = count > 0 ? "\(count)" : nil
        }
    }
    private var attentionCount = 0
    private var sessions: [UUID: SessionState] = [:]
    /// A session went from one state to another; Home listens.
    var onChange: ((UUID, TabRuntime, TabRuntime) -> Void)?

    /// The observable state of one session, for the views that show it.
    func session(_ id: UUID?) -> SessionState {
        guard let id else { return SessionState.none }
        if let state = sessions[id] { return state }
        let state = SessionState(runtime[id] ?? TabRuntime())
        sessions[id] = state
        return state
    }
    @Published var renamingID: UUID?
    @Published var conversationJump: ConversationJump?
    /// A file the user ⌘-clicked in a terminal; the files panel shows it.
    @Published var previewRequest: String?
    /// Local server URLs (localhost, …) in a session's output, newest last, with the session they are from.
    @Published var mentions: (tab: UUID, urls: [String])?
    /// Those of the selected session: another session's are never shown while its own are read.
    var mentionedURLs: [String] { mentions.flatMap { $0.tab == selectedTabID ? $0.urls : nil } ?? [] }
    /// The subagent whose transcript the files panel shows.
    @Published var openAgent: AgentRef?
    @Published var openCodexAgent: CodexAgentRef?
    @Published var openGeminiAgent: (tabID: UUID, id: String)?
    /// A git action in progress per session ("Pushing…"), shown in the Changes tab.
    @Published var gitActivity: [UUID: String] = [:]
    /// One web view per session, kept while the session lives.
    var browsers: [UUID: BrowserSession] = [:]

    var terminals: [UUID: TermView] = [:]
    /// Each project's arrangement of panes, by project id; a project has at most one.
    /// Shown while the selected session is one of its panes.
    @Published var layouts: [UUID: PaneLayout] = [:]
    /// One pane of the layout shown on its own for a while; the layout stays as it was.
    @Published var maximizedID: UUID?
    /// What each pane measures on screen, reported by the view, so a new pane isn't put where it can't fit.
    var paneSizes: [UUID: CGSize] = [:]
    /// Below this, a pane isn't split further; the new pane joins the layout at the top level instead.
    static let comfortablePane = CGSize(width: 360, height: 220)
    /// The sessions in the layout, in reading order.
    var splitIDs: [UUID] { selectedGroup.flatMap { projectLayout(layouts[$0.id], in: $0) }?.ids ?? [] }
    /// Sessions each session started with `omux new`; only those may it steer or close.
    var cliChildren: [UUID: Set<UUID>] = [:]
    /// Projects already told, this launch, that their agent waits for a folder.
    var folderNoticed: Set<UUID> = []
    var codexStarts: [UUID: Task<Void, Never>] = [:]
    /// Sessions whose startup command is about to be typed; Start would type it a second time.
    var pendingCommands: [UUID: UUID] = [:]
    /// A worktree setup command to run before a new Codex session's TUI starts.
    var codexSetup: [UUID: String] = [:]
    /// Sessions to start as a copy of another Codex conversation.
    var codexForks: [UUID: CodexFork] = [:]
    /// Shells ▶ turned into Codex sessions, which go on from the folder's latest conversation.
    var codexContinues: Set<UUID> = []
    /// Tabs whose Codex was started again after it updated itself and quit; cleared once its
    /// TUI is up, so a launch that keeps failing isn't retried forever.
    var codexRelaunched: Set<UUID> = []
    /// Sessions the launch brings back that haven't reported yet. Coming up isn't use of a
    /// project: counted as that, every project would be at work after each launch.
    var resuming: Set<UUID> = []
    /// When a start was last typed into a session's shell: it takes a moment until the agent is there.
    var startTyped: [UUID: Date] = [:]
    /// The last look for servers: in which session, and at what output and which state of its chat.
    var serverScan: (tab: UUID, output: UInt64, chat: Int)?
    /// Whether the window has room for the right panel, as last laid out.
    var panelFits = true
    /// Sessions whose shell is being looked at, and those asked about again meanwhile.
    var busyLooks: Set<UUID> = []
    var busyLooksAgain: Set<UUID> = []
    private var cancellables = Set<AnyCancellable>()

    #if DEBUG
    /// An inert workspace with no persistence, observers or auto-resume.
    init(testing groups: [TabGroup], layouts: [String: PaneLayout] = [:], runtime: [UUID: TabRuntime] = [:]) {
        self.groups = groups
        self.runtime = runtime
        restoreLayouts(layouts)
    }
    #endif

    private init() {
        let loaded = Persistence.loadWorkspace()
        let saved = loaded.workspace
        let workspace = saved ?? Workspace(groups: [TabGroup(name: "Default", tabs: [TabItem(name: "Session 1")])])
        groups = workspace.groups
        let opening = workspace.opening
        selectedTabID = HomeState.shared.shown ? nil : opening.session
        if let project = opening.project { RailState.shared.shownGroupID = project }
        onChange = { [weak self] id, before, now in
            if let self { HomeFeed.shared.changed(id, from: before, to: now, in: self) }
        }

        $groups.dropFirst()
            .debounce(for: .milliseconds(400), scheduler: RunLoop.main)
            .sink { [weak self] _ in self?.save() }
            .store(in: &cancellables)
        // The tiles of projects without a picture: no two show the same letters.
        $groups.map { $0.filter { $0.icon == nil }.map(\.name) }.removeDuplicates()
            .sink { ProjectIcons.share(among: $0) }
            .store(in: &cancellables)
        $selectedTabID.dropFirst()
            .debounce(for: .milliseconds(400), scheduler: RunLoop.main)
            .sink { [weak self] _ in self?.save() }
            .store(in: &cancellables)
        $layouts.dropFirst()
            .debounce(for: .milliseconds(400), scheduler: RunLoop.main)
            .sink { [weak self] _ in self?.save() }
            .store(in: &cancellables)
        restoreLayouts(workspace.layouts)

        NotificationCenter.default.addObserver(forName: NSApplication.didBecomeActiveNotification, object: nil, queue: .main) { _ in
            DispatchQueue.main.async {
                Store.shared.sawPanes()
            }
        }

        // Codex's TUI leaves no trace when it exits (after updating itself, say): the shell
        // takes over without a word to the terminal. Look for ourselves.
        Timer.scheduledTimer(withTimeInterval: 2, repeats: true) { [weak self] _ in
            Task { @MainActor in
                guard let self else { return }
                for (id, rt) in self.runtime where rt.provider == .codex && rt.agentConnected && !rt.exited { self.refreshBusy(id) }
            }
        }
        ClaudeHooks.shared.onRequests = { [weak self] id in
            self?.applyAsk(ClaudeHooks.shared.existing(id)?.shown?.ask, for: id)
            // The agent that asks is marked among the session's agents too.
            AgentMonitor.shared.schedulePoll()
        }
        ClaudeHooks.shared.onGoalLimit = { [weak self] id in self?.interruptTurn(id) }
        ClaudeHooks.shared.onUnconfirmed = { [weak self] id, text in self.map { PromptDelivery.shared.notTaken(text, id, in: $0) } }
        ClaudeHooks.shared.onConversation = { [weak self] id, session, file in self?.claudeMoved(id, to: session, file: file) }
        ClaudeHooks.shared.onBackground = { [weak self] id in self?.backgroundChanged(id) }
        CodexManager.shared.onStatus = { [weak self] id, status in
            guard let self, self.runtime[id]?.provider == .codex, self.terminals[id] != nil else { return }
            self.applyStatus(status.state, kind: status.kind, message: status.detail, children: [], for: id)
            self.update(id) {
                $0.busy = status.state == .working || status.state == .blocked
                if !CodexManager.shared.isConnected(id) { $0.agentConnected = false }
            }
        }
        CodexManager.shared.onUnread = { [weak self] id, messages, certain in self?.returnFromCodex(messages, id, certain: certain) }
        CodexManager.shared.onStep = { id, method, params in HomeFeed.shared.heard(id, method, params) }
        CodexManager.shared.onWarning = { id, text in PromptDelivery.shared.say(text, id, lasts: true) }
        CodexManager.shared.onThreadChange = { [weak self] id, thread in
            self?.updateTab(id) { $0.codexThreadID = thread }
            self?.save()
        }
        if saved == nil { save() }
        if !loaded.kept.isEmpty {
            let paths = loaded.kept.map { ($0.path as NSString).abbreviatingWithTildeInPath }
            Notices.shared.post("omux couldn't read all of its saved projects",
                                detail: "It opened what it could and kept the file as it was: " + paths.joined(separator: ", "),
                                isError: true)
        }
        // Once the window is up: the names of conversations Claude Code has given a title.
        DispatchQueue.main.asyncAfter(deadline: .now() + 3) { [weak self] in self.map { SessionNames.refresh($0) } }
        // Fresh installs (no workspace yet) get the welcome sheet; updates don't. It stays under
        // Help › Welcome to omux. A beat later, so the window is there to present it on.
        if !UserDefaults.standard.bool(forKey: Prefs.welcomed) {
            UserDefaults.standard.set(true, forKey: Prefs.welcomed)
            if saved == nil {
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) { Sheets.shared.welcome = true }
            }
        }
        if UserDefaults.standard.bool(forKey: Prefs.autoResume) {
            startAllSessions()
        } else {
            // Restored tabs stay dormant until selected (shell) or played (claude).
            for entry in allTabs { runtime[entry.tab.id] = TabRuntime(exited: true) }
        }
    }

    func location(of tabID: UUID) -> (group: Int, tab: Int)? {
        for (g, group) in groups.enumerated() {
            if let t = group.tabs.firstIndex(where: { $0.id == tabID }) { return (g, t) }
        }
        return nil
    }

    func tab(_ id: UUID) -> TabItem? {
        location(of: id).map { groups[$0.group].tabs[$0.tab] }
    }

    func group(containing tabID: UUID) -> TabGroup? {
        location(of: tabID).map { groups[$0.group] }
    }

    struct VisibleSelection: Equatable {
        let tab: UUID
        let project: UUID
    }

    /// Moving a session can change the visible project without changing the selected session.
    var visibleSelection: VisibleSelection? {
        guard let id = selectedTabID,
              let project = group(containing: id)?.id else { return nil }
        return VisibleSelection(tab: id, project: project)
    }

    var selectedTab: TabItem? { selectedTabID.flatMap(tab) }

    func provider(of tab: TabItem) -> SessionProvider {
        runtime[tab.id]?.provider ?? group(containing: tab.id).map { tab.resolvedProvider(in: $0) } ?? .shell
    }

    var selectedProvider: SessionProvider { selectedTab.map(provider(of:)) ?? .shell }

    /// The provider the transcript follows: the agent running now, else the one the session is
    /// set up for. A stopped Claude Code session sits in a plain shell, but it is still a Claude
    /// Code session: its history shows, and a message starts it again.
    func transcriptProvider(of tab: TabItem) -> SessionProvider {
        if let live = runtime[tab.id]?.provider, live.isAgent { return live }
        return group(containing: tab.id).map { tab.resolvedProvider(in: $0) } ?? .shell
    }

    /// Who gets the notes and findings sent from Changes. The agent of a stopped session too: it is
    /// started for them.
    func receiver(_ id: UUID?) -> String {
        let provider = id.flatMap(tab).map(transcriptProvider(of:)) ?? .shell
        return provider.isAgent ? provider.label : "the agent"
    }

    /// The selected session's project. With no session selected, the one on show.
    var selectedGroup: TabGroup? {
        selectedTabID.flatMap(group(containing:)) ?? RailState.shared.shownGroup(in: groups)
    }

    /// The folder the Files tab lists: the selected session's own, as for a worktree, else its
    /// project's. A session with neither has the folder its shell is in.
    var filesRoot: URL {
        let path = selectedTab?.directory ?? selectedGroup?.directory
            ?? selectedTabID.flatMap { runtime[$0]?.cwd } ?? NSHomeDirectory()
        return URL(fileURLWithPath: (path as NSString).expandingTildeInPath)
    }

    var allTabs: [(tab: TabItem, group: TabGroup)] {
        groups.flatMap { g in g.tabs.map { ($0, g) } }
    }

    var runningSessionCount: Int {
        terminals.keys.filter { !(runtime[$0]?.exited ?? false) }.count
    }

    /// The live view for a tab; a dormant tab gets a plain shell (no claude) on first show.
    func terminal(for tabID: UUID) -> TermView? {
        if let view = terminals[tabID] { return view }
        guard let loc = location(of: tabID) else { return nil }
        return makeTerminal(tab: groups[loc.group].tabs[loc.tab], group: groups[loc.group],
                            command: UserDefaults.standard.bool(forKey: Prefs.autoResume) ? nil : "")
    }

    /// The live view for a running tab; nil for a dormant or exited one. Starts nothing.
    func terminal(ifRunning tabID: UUID) -> TermView? {
        guard let view = terminals[tabID], !(runtime[tabID]?.exited ?? true) else { return nil }
        return view
    }

    /// The one way a session's live state changes, but for `forget` and `importStopped`.
    func update(_ id: UUID, _ mutate: (inout TabRuntime) -> Void) {
        var value = runtime[id] ?? TabRuntime()
        let before = value
        mutate(&value)
        guard value != before else { return }
        // The sidebar's order, the panes and the dock care about the coarse state only.
        let coarse = value.coarse != before.coarse
        if coarse || runtime[id] == nil { objectWillChange.send() }
        runtime[id] = value
        sessions[id]?.runtime = value
        if coarse { onChange?(id, before, value) }
    }

    /// Sessions about to be added that don't run yet: a view that looks finds them stopped.
    func importStopped(_ ids: [UUID]) {
        for id in ids { runtime[id] = TabRuntime(exited: true) }
    }

    /// A closed session's live state goes with it.
    func forget(_ id: UUID) {
        objectWillChange.send()
        runtime[id] = nil
        sessions[id] = nil
        HomeFeed.shared.forget(id)
    }

    /// Sets a session's Gemini connection, closing the one it had.
    func setGemini(_ session: GeminiSession?, for id: UUID) {
        gemini.removeValue(forKey: id)?.close()
        gemini[id] = session
    }

    func save() {
        Persistence.save(Workspace(groups: groups, selectedTabID: selectedTabID, shownGroupID: selectedTabID == nil ? selectedGroup?.id : nil,
                                   layouts: Dictionary(uniqueKeysWithValues: layouts.map { ($0.key.uuidString, $0.value) })))
    }

    func applyAppearance() {
        let theme = Theme.current
        terminals.values.forEach { $0.apply(theme) }
    }

    /// Saves the layout and kills every session's process tree, running or not.
    func prepareForTermination() {
        CommandServer.shared.stop()
        PhoneServer.shared.stop()
        PromptDelivery.shared.returnAll(in: self)
        save()
        HomeFeed.shared.write(keeping: Set(allTabs.map(\.tab.id)))
        codexStarts.values.forEach { $0.cancel() }
        for session in gemini.values { session.close() }
        gemini.removeAll()
        CodexManager.shared.shutdown()
        terminals.values.forEach(killTree)
    }
}
