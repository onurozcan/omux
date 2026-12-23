import AppKit
import Combine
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
    /// A private conversation outside the list of projects and launch-time session restore.
    @Published private(set) var headquarters: Headquarters?
    let hqDelivery = HQDelivery()
    /// Sessions explicitly opened in the workspace composer, without changing the project's default view.
    @Published var composerSessions = Set<UUID>()
    private(set) var gemini: [UUID: GeminiSession] = [:]
    let homeState: HomeState
    private var replacingSelection = false
    @Published var selectedTabID: UUID? {
        didSet {
            // Deferred: this fires inside the List's selection update.
            guard let id = selectedTabID else { return }
            if let maximized = maximizedID, maximized != id { maximizedID = nil }
            // Replacing a closed pane behind Home or HQ isn't a visit to the next session.
            if replacingSelection && (homeState.shown || showStats) { return }
            if showStats { showStats = false }
            // Going to a session leaves Home, also when it is the session that was selected already.
            if homeState.shown { homeState.shown = false }
            DispatchQueue.main.async { [weak self] in
                self?.clearAttention(id)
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

    /// The observable state of one session, for the views that show it.
    func session(_ id: UUID?) -> SessionState {
        guard let id else { return SessionState.none }
        if let state = sessions[id] { return state }
        let state = SessionState(runtime[id] ?? TabRuntime())
        sessions[id] = state
        return state
    }
    @Published var renamingID: UUID?
    @Published var editingTabID: UUID?
    @Published var coordinatingID: UUID?
    var coordinatorActivityID: UUID?
    @Published var editingGroupID: UUID?
    @Published var showQuickSwitcher = false
    @Published var showConversationSearch = false
    @Published var conversationJump: ConversationJump?
    @Published var showRecentSessions = false
    /// The statistics page is in place of the session.
    @Published var showStats = false
    @Published var showRemoteProject = false
    /// What the New Remote Project sheet starts with, when asked for with a machine and folder.
    var remoteDraft: (host: String, folder: String) = ("", "")
    @Published var showWelcome = false
    /// A file the user ⌘-clicked in a terminal; the files panel shows it.
    @Published var previewRequest: String?
    /// File paths mentioned in the selected session's output, newest last.
    @Published private(set) var mentionedPaths: [String] = []
    /// Local server URLs (localhost, …) in the selected session's output, newest last.
    @Published private(set) var mentionedURLs: [String] = []
    /// The project a "New Session in Worktree" sheet is open for.
    @Published var newWorktreeGroupID: UUID?
    var newWorktreeProvider: SessionProvider?
    var newWorktreeDraft: WorkspaceSessionDraft?
    /// The subagent whose transcript the files panel shows.
    @Published var openAgent: AgentRef?
    @Published var openCodexAgent: CodexAgentRef?
    @Published var openGeminiAgent: (tabID: UUID, id: String)?
    /// A git action in progress per session ("Pushing…"), shown in the Changes tab.
    @Published var gitActivity: [UUID: String] = [:]
    /// One web view per session, kept while the session lives.
    private var browsers: [UUID: BrowserSession] = [:]

    private var terminals: [UUID: TermView] = [:]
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
    private var folderNoticed: Set<UUID> = []
    private var codexStarts: [UUID: Task<Void, Never>] = [:]
    /// Sessions whose startup command is about to be typed; Start would type it a second time.
    private var pendingCommands: [UUID: UUID] = [:]
    /// A worktree setup command to run before a new Codex session's TUI starts.
    private var codexSetup: [UUID: String] = [:]
    /// Shells ▶ turned into Codex sessions, which go on from the folder's latest conversation.
    private var codexContinues: Set<UUID> = []
    /// Tabs whose Codex was started again after it updated itself and quit; cleared once its
    /// TUI is up, so a launch that keeps failing isn't retried forever.
    private var codexRelaunched: Set<UUID> = []
    private var cancellables = Set<AnyCancellable>()

    #if DEBUG
    /// An inert workspace with no persistence, observers or auto-resume.
    init(testing groups: [TabGroup], layouts: [String: PaneLayout] = [:], home: HomeState? = nil) {
        self.groups = groups
        homeState = home ?? HomeState()
        restoreLayouts(layouts)
    }
    #endif

    private init() {
        homeState = .shared
        let loaded = Persistence.loadWorkspace()
        let saved = loaded.workspace
        var groups = saved?.groups ?? []
        if groups.isEmpty {
            groups = [TabGroup(name: "Default", tabs: [TabItem(name: "Session 1")])]
        }
        self.groups = groups
        headquarters = saved?.headquarters
        let allIDs = Set(groups.flatMap { $0.tabs.map(\.id) })
        if let sel = saved?.selectedTabID, allIDs.contains(sel) {
            selectedTabID = sel
        } else {
            selectedTabID = groups.first(where: { !$0.tabs.isEmpty })?.tabs.first?.id
        }

        $groups.dropFirst()
            .debounce(for: .milliseconds(400), scheduler: RunLoop.main)
            .sink { [weak self] _ in self?.save() }
            .store(in: &cancellables)
        $selectedTabID.dropFirst()
            .debounce(for: .milliseconds(400), scheduler: RunLoop.main)
            .sink { [weak self] _ in self?.save() }
            .store(in: &cancellables)
        $layouts.dropFirst()
            .debounce(for: .milliseconds(400), scheduler: RunLoop.main)
            .sink { [weak self] _ in self?.save() }
            .store(in: &cancellables)
        restoreLayouts(saved?.layouts ?? [:])

        NotificationCenter.default.addObserver(forName: NSApplication.didBecomeActiveNotification, object: nil, queue: .main) { _ in
            DispatchQueue.main.async {
                if let id = Store.shared.foregroundSessionID { Store.shared.clearAttention(id) }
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
        CodexManager.shared.onStatus = { [weak self] id, status in
            guard let self, self.runtime[id]?.provider == .codex, self.terminals[id] != nil else { return }
            self.applyStatus(status.state, kind: status.kind, message: status.detail, children: [], for: id)
            self.update(id) {
                $0.busy = status.state == .working || status.state == .blocked
                if !CodexManager.shared.isConnected(id) { $0.agentConnected = false }
            }
        }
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
        // Fresh installs (no workspace yet) get the welcome sheet; updates don't. It stays under
        // Help › Welcome to omux. A beat later, so the window is there to present it on.
        if !UserDefaults.standard.bool(forKey: Prefs.welcomed) {
            UserDefaults.standard.set(true, forKey: Prefs.welcomed)
            if saved == nil {
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) { [weak self] in self?.showWelcome = true }
            }
        }
        if UserDefaults.standard.bool(forKey: Prefs.autoResume) {
            startAllSessions()
        } else {
            // Restored tabs stay dormant until selected (shell) or played (claude).
            for entry in allTabs { runtime[entry.tab.id] = TabRuntime(exited: true) }
        }
    }

    // MARK: Lookup

    func location(of tabID: UUID) -> (group: Int, tab: Int)? {
        for (g, group) in groups.enumerated() {
            if let t = group.tabs.firstIndex(where: { $0.id == tabID }) { return (g, t) }
        }
        return nil
    }

    func tab(_ id: UUID) -> TabItem? {
        if headquarters?.tab.id == id { return headquarters?.tab }
        return location(of: id).map { groups[$0.group].tabs[$0.tab] }
    }

    func group(containing tabID: UUID) -> TabGroup? {
        if headquarters?.tab.id == tabID { return headquarters?.group }
        return location(of: tabID).map { groups[$0.group] }
    }

    var viewingHQ: Bool { homeState.shown && homeState.page == .hq && !showStats }
    var foregroundSessionID: UUID? { viewingHQ ? headquarters?.tab.id : selectedTabID }

    func showConversation(_ id: UUID) {
        if headquarters?.tab.id == id { browse(.hq) }
        else { selectedTabID = id }
    }

    func configureHQ(_ proposed: Headquarters, access: CoordinatorAccess) throws {
        if let old = headquarters {
            guard CoordinatorHub.shared.state.access[old.tab.id] == nil,
                  terminal(ifRunning: old.tab.id) == nil else { throw CocoaError(.fileWriteNoPermission) }
        }
        guard proposed.valid(in: groups), access.matches(proposed.tab, in: proposed.group) else {
            throw CocoaError(.fileWriteInvalidFileName)
        }
        try CoordinatorHub.shared.configure(proposed.tab.id, access)
        headquarters = proposed
        save()
    }

    func focusHQ() {
        if let id = headquarters?.tab.id { clearAttention(id) }
    }

    struct VisibleSelection: Equatable {
        let tab: UUID
        let project: UUID
    }

    /// A background replacement never visits a session. A move can change the
    /// visible project without changing the selected session's identifier.
    var visibleSelection: VisibleSelection? {
        guard !homeState.shown, !showStats, let id = selectedTabID,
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

    var selectedGroup: TabGroup? {
        selectedTabID.flatMap(group(containing:)) ?? groups.first
    }

    var allTabs: [(tab: TabItem, group: TabGroup)] {
        groups.flatMap { g in g.tabs.map { ($0, g) } }
    }

    var runningSessionCount: Int {
        terminals.keys.filter { !(runtime[$0]?.exited ?? false) }.count
    }

    // MARK: Terminal lifecycle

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

    // MARK: Split view

    /// What the main area shows: the split while the selected session is in it, else the selected one.
    var shownIDs: [UUID] {
        guard let shown = shownLayout else { return selectedTabID.map { [$0] } ?? [] }
        return shown.ids
    }

    // Older workspaces could retain a pane after its session moved to another
    // project. Keep only this project's sessions, once each, in reading order.
    private func projectLayout(_ saved: PaneLayout?, in group: TabGroup) -> PaneLayout? {
        guard let saved else { return nil }
        var members = Set(group.tabs.map(\.id))
        guard let live = saved.keeping({ members.remove($0) != nil }), live.ids.count > 1 else { return nil }
        return live
    }

    private func restoreLayouts(_ saved: [String: PaneLayout]) {
        for (key, layout) in saved {
            guard let gid = UUID(uuidString: key), let group = groups.first(where: { $0.id == gid }),
                  let live = projectLayout(layout, in: group) else { continue }
            layouts[gid] = live
        }
    }

    /// The project's layout, even when this particular session is shown alone.
    func layout(near id: UUID) -> PaneLayout? {
        guard let group = group(containing: id) else { return nil }
        return projectLayout(layouts[group.id], in: group)
    }

    private func setLayout(_ new: PaneLayout?, near id: UUID) {
        guard let gid = group(containing: id)?.id else { return }
        if let new, new.ids.count > 1 {
            layouts[gid] = new
        } else {
            if let maximizedID, layouts[gid]?.contains(maximizedID) == true { self.maximizedID = nil }
            layouts[gid] = nil
        }
    }

    /// The arrangement on screen, or nil for the selected session alone.
    var shownLayout: PaneLayout? {
        guard let selected = selectedTabID, let live = layout(near: selected),
              live.ids.count > 1, live.contains(selected), maximizedID != selected else { return nil }
        return live
    }

    /// Whether the single pane on screen is a maximized member of its project's panes.
    var isMaximized: Bool {
        guard let selected = selectedTabID, maximizedID == selected, let live = layout(near: selected) else { return false }
        return live.ids.count > 1 && live.contains(selected)
    }

    /// Splits `id`'s pane and puts `other` beside (horizontal) or below it (vertical), or
    /// before it (left, above) with `before`. Both must be sessions of the same project; the
    /// project's existing panes are kept, and `id` joins them first if it wasn't among them.
    func splitPane(_ id: UUID, with other: UUID, axis: Axis, before: Bool = false) {
        guard id != other, let gid = group(containing: id)?.id, group(containing: other)?.id == gid else { return }
        var current = layout(near: id) ?? .session(id)
        if current.contains(other) { current = current.removing(other) ?? .session(id) }
        if !current.contains(id) {
            // A session shown on its own joins the project's panes as a new column.
            let share = min(max(1 / Double(current.ids.count + 1), 0.25), 0.5)
            current = .split(axis: .horizontal, fraction: 1 - share, first: current, second: .session(id))
        }
        guard current.ids.count < PaneLayout.maxPanes else {
            Self.showError("Up to \(PaneLayout.maxPanes) sessions in the window", "Close a pane first.")
            return
        }
        // Halving a pane that is already small gives two unusable ones: then the new pane
        // becomes a column or row of the whole layout, with a fair share of it.
        let size = paneSizes[id] ?? CGSize(width: CGFloat.greatestFiniteMagnitude, height: CGFloat.greatestFiniteMagnitude)
        let room = axis == .horizontal ? size.width : size.height
        let needed = 2 * (axis == .horizontal ? Self.comfortablePane.width : Self.comfortablePane.height)
        let new: PaneLayout
        if room < needed, current.ids.count > 1 {
            let share = min(max(1 / Double(current.ids.count + 1), 0.25), 0.5)
            new = before ? .split(axis: axis, fraction: share, first: .session(other), second: current)
                         : .split(axis: axis, fraction: 1 - share, first: current, second: .session(other))
        } else {
            new = current.splitting(id, with: other, axis: axis, before: before)
        }
        setLayout(new, near: id)
        maximizedID = nil
        selectedTabID = other
    }

    /// A session dropped on `edge` of `target`'s pane: moved there if it's among the panes,
    /// otherwise added there from the sidebar. Only within one project.
    func dropSession(_ id: UUID, on target: UUID, edge: Edge) {
        guard let gid = group(containing: id)?.id, group(containing: target)?.id == gid else {
            Self.showError("Panes hold one project", "Sessions of different projects can't share the window.")
            return
        }
        if id == target {
            // Picking a session up in the sidebar selects it, so the main area shows it alone and
            // the drop lands on itself: that means "put me on the project's canvas", on that side.
            guard let canvas = layout(near: id), !canvas.contains(id) else { return }
            let axis: Axis = (edge == .leading || edge == .trailing) ? .horizontal : .vertical
            let share = min(max(1 / Double(canvas.ids.count + 1), 0.25), 0.5)
            guard canvas.ids.count < PaneLayout.maxPanes else {
                Self.showError("Up to \(PaneLayout.maxPanes) sessions in the window", "Close a pane first.")
                return
            }
            let before = edge == .leading || edge == .top
            setLayout(before ? .split(axis: axis, fraction: share, first: .session(id), second: canvas)
                             : .split(axis: axis, fraction: 1 - share, first: canvas, second: .session(id)), near: id)
            maximizedID = nil
            selectedTabID = id
            return
        }
        if layout(near: id)?.contains(id) == true { movePane(id, to: target, edge: edge); return }
        let axis: Axis = (edge == .leading || edge == .trailing) ? .horizontal : .vertical
        splitPane(target, with: id, axis: axis, before: edge == .leading || edge == .top)
    }

    func resizePane(path: [Bool], fraction: Double) {
        guard let selected = selectedTabID, let current = layout(near: selected) else { return }
        setLayout(current.resizing(path, to: fraction), near: selected)
    }

    /// A new shell in the same folder as `id`'s session, placed beside or below it.
    func splitWithShell(_ id: UUID, axis: Axis) {
        guard let tab = tab(id), let group = group(containing: id) else { return }
        var shell = TabItem(name: "Shell", directory: directory(of: tab), command: "")
        shell.provider = .shell
        addSession(shell, to: group.id, select: false)
        splitPane(id, with: shell.id, axis: axis)
    }

    /// Moves `id` to `edge` of `target`'s pane.
    func movePane(_ id: UUID, to target: UUID, edge: Edge) {
        guard let current = layout(near: id), current.contains(id), current.contains(target) else { return }
        setLayout(current.moving(id, to: target, edge: edge), near: id)
        maximizedID = nil
        selectedTabID = id
    }

    /// Selects the pane across `edge` of the selected one; it takes keyboard focus as on a click.
    /// Nothing happens with one pane on screen, a maximized one included, since there is no
    /// neighbour in sight to go to.
    func focusPane(toward edge: Edge) {
        guard let selected = selectedTabID, let next = shownLayout?.neighbour(of: selected, toward: edge) else { return }
        selectedTabID = next
    }

    func maximize(_ id: UUID) {
        selectedTabID = id
        maximizedID = id
    }

    func restoreSplit() { maximizedID = nil }

    /// The project's sessions that aren't among its panes yet, for "add beside".
    func splitCandidates(near id: UUID) -> [TabItem] {
        let shown = layout(near: id)?.ids ?? []
        return (group(containing: id)?.tabs ?? []).filter { !shown.contains($0.id) }
    }

    func toggleSplit(_ id: UUID) {
        if layout(near: id)?.contains(id) == true { removeFromSplit(id) } else { addToSplit(id) }
    }

    /// Shows `id` beside the selected session (to its right), within the same project.
    func addToSplit(_ id: UUID) {
        guard let selected = selectedTabID, selected != id else { return }
        splitPane(selected, with: id, axis: .horizontal)
    }

    /// A click in a pane selects it. The terminal reports its clicks a moment late, and the pane
    /// may be gone by then: selecting it would bring back the session just removed.
    func selectPane(_ id: UUID) {
        guard selectedTabID != id, shownIDs.contains(id) else { return }
        selectedTabID = id
    }

    func removeFromSplit(_ id: UUID) {
        guard let next = detachPane(id), selectedTabID == id else { return }
        selectAfterRemoval(next)
    }

    /// Moving a session also detaches its pane, but keeps the moved session selected.
    @discardableResult private func detachPane(_ id: UUID) -> UUID? {
        guard let current = layout(near: id), current.contains(id) else { return nil }
        let remaining = current.removing(id)
        setLayout(remaining, near: id)
        if maximizedID == id { maximizedID = nil }
        // Capture the sole survivor even when setLayout discarded the collapsed split.
        return remaining?.ids.first
    }

    private func selectAfterRemoval(_ id: UUID?) {
        guard selectedTabID != id else { return }
        replacingSelection = true
        defer { replacingSelection = false }
        selectedTabID = id
    }

    /// Evens out the selected project's panes.
    func tidyPanes() {
        guard let gid = selectedGroup?.id, let current = layouts[gid] else { return }
        layouts[gid] = current.balanced
    }

    /// Clears the selected project's panes.
    func clearSplit() {
        if let gid = selectedGroup?.id { layouts[gid] = nil }
        maximizedID = nil
    }

    private func startAllSessions() {
        let all = allTabs
        let ordered = all.filter { $0.tab.id == selectedTabID } + all.filter { $0.tab.id != selectedTabID }
        var delay: TimeInterval = 0
        for entry in ordered {
            let id = entry.tab.id
            DispatchQueue.main.asyncAfter(deadline: .now() + delay) { [weak self] in
                guard let self, self.terminals[id] == nil, let loc = self.location(of: id) else { return }
                _ = self.makeTerminal(tab: self.groups[loc.group].tabs[loc.tab], group: self.groups[loc.group])
            }
            delay += 0.25
        }
    }

    @discardableResult
    private func makeTerminal(tab: TabItem, group: TabGroup, command: String? = nil, fresh: Bool = false) -> TermView {
        let view = TermView(tabID: tab.id)
        terminals[tab.id] = view
        // A replaced view (restart) still reports its exit; only the current one may update the tab.
        view.onEvent = { [weak self, weak view] event in
            guard let self, let view, self.terminals[tab.id] === view else { return }
            self.handle(event, for: tab.id)
        }
        launch(view, tab: tab, group: group, command: command, fresh: fresh)
        return view
    }

    private func launch(_ view: TermView, tab: TabItem, group: TabGroup, command: String?, fresh: Bool) {
        if let host = group.host, group.isRemote { launchRemote(view, tab: tab, group: group, host: host, command: command); return }
        let home = NSHomeDirectory()
        var dir = ((tab.directory ?? group.directory) as NSString?)?.expandingTildeInPath ?? home
        var isDir: ObjCBool = false
        if !FileManager.default.fileExists(atPath: dir, isDirectory: &isDir) || !isDir.boolValue { dir = home }

        let inherited = ProcessInfo.processInfo.environment
        let shell = inherited["SHELL"] ?? "/bin/zsh"
        // A clean login environment, like Terminal.app: nothing leaks in from whoever
        // launched omux (e.g. a Claude session's CLAUDE_CODE_* markers).
        var env: [String: String] = [
            "HOME": home,
            "USER": inherited["USER"] ?? NSUserName(),
            "LOGNAME": inherited["LOGNAME"] ?? NSUserName(),
            "SHELL": shell,
            "TMPDIR": inherited["TMPDIR"] ?? NSTemporaryDirectory(),
            "LANG": inherited["LANG"] ?? "en_US.UTF-8",
            "TERM": "xterm-256color",
            "COLORTERM": "truecolor",
            "TERM_PROGRAM": "omux",
        ]
        if let enc = inherited["__CF_USER_TEXT_ENCODING"] { env["__CF_USER_TEXT_ENCODING"] = enc }
        env.merge(cliEnvironment(for: tab.id, path: "/opt/homebrew/bin:/usr/local/bin:/usr/bin:/bin:/usr/sbin:/sbin")) { $1 }
        if let codexHome = inherited["CODEX_HOME"] { env["CODEX_HOME"] = codexHome }
        if let geminiHome = inherited["GEMINI_CLI_HOME"] { env["GEMINI_CLI_HOME"] = geminiHome }
        let provider = tab.resolvedProvider(in: group)
        if provider == .codex {
            env["OMUX_CODEX_TOKEN"] = CodexManager.shared.connection(for: tab.id).token
        }
        // Lets a worktree's setup reach the main checkout, e.g. `cp "$OMUX_REPO/.env" .`.
        if let worktree = tab.worktree { env["OMUX_REPO"] = worktree.repo }

        view.startProcess(
            executable: shell,
            args: ["-l"],
            environment: env.map { "\($0.key)=\($0.value)" },
            execName: "-" + (shell as NSString).lastPathComponent,
            currentDirectory: dir
        )
        update(tab.id) {
            $0.provider = provider; $0.agentConnected = false; $0.agentConnectedAt = nil; $0.tuiReady = false
            $0.exited = false; $0.cwd = dir; $0.title = ""
            $0.statusState = nil; $0.statusKind = nil; $0.statusDetail = nil; $0.statusChildren = []
        }

        // A tab without a project folder (or whose folder is gone) opens in the home folder;
        // there the agent waits until the user starts it.
        if command == nil, !provider.startsAutomatically(in: dir, home: home) {
            // Once per project, and quietly: the shell is open, only the agent waits.
            if !folderNoticed.contains(group.id) {
                folderNoticed.insert(group.id)
                Notices.shared.post("Pick a folder for \(group.name)",
                                    detail: "\(provider.label) starts only in a project folder. Right-click the project › Edit Project… to set one, or press ▶ to start it in your home folder anyway.",
                                    isError: false)
            }
            return
        }

        if provider == .gemini && Persistence.workspaceEnabled {
            // Setup runs in the visible shell with OMUX_REPO. The separate ACP
            // process must wait for that shell to report success.
            if let command, !command.isEmpty {
                let token = UUID()
                pendingCommands[tab.id] = token
                applyStatus(.working, kind: "setup", message: "Setting up the worktree…", children: [], for: tab.id)
                view.send(txt: Self.geminiSetup(command, token: token) + "\n")
            } else if selectedTabID == tab.id { prepareGemini(tab.id) }
        } else if provider == .codex, command == nil {
            startCodex(view, tab: tab, cwd: dir, fresh: fresh)
        } else if let command = command ?? startupCommand(tab: tab, group: group, fresh: fresh), !command.isEmpty {
            let token = UUID()
            pendingCommands[tab.id] = token
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) { [weak self, weak view] in
                guard let self, self.pendingCommands[tab.id] == token else { return }
                self.pendingCommands[tab.id] = nil
                guard let view, self.terminal(ifRunning: tab.id) === view else { return }
                view.send(txt: command + "\n")
                if self.headquarters?.tab.id == tab.id && provider == .claude {
                    DispatchQueue.main.asyncAfter(deadline: .now() + 3) { [weak self, weak view] in
                        guard let self, let view, self.terminal(ifRunning: tab.id) === view,
                              self.terminalAtShell(tab.id) else { return }
                        self.hqDelivery.stopped(tab.id, provider: provider)
                    }
                }
            }
        }
    }

    /// A session of a project on another machine: the terminal runs SSH attached to the session
    /// there. The host starts the agent, once, when it starts the session; attached again after
    /// a restart of omux or a dropped connection, the session is as it was left.
    private func launchRemote(_ view: TermView, tab: TabItem, group: TabGroup, host: String, command: String?) {
        let inherited = ProcessInfo.processInfo.environment
        let home = NSHomeDirectory()
        var env: [String: String] = [
            "HOME": home, "USER": inherited["USER"] ?? NSUserName(), "LOGNAME": inherited["LOGNAME"] ?? NSUserName(),
            "PATH": "/usr/bin:/bin:/usr/sbin:/sbin:/opt/homebrew/bin:/usr/local/bin",
            "LANG": inherited["LANG"] ?? "en_US.UTF-8", "TERM": "xterm-256color", "COLORTERM": "truecolor", "TERM_PROGRAM": "omux",
        ]
        // The user's keys, and whatever asks for a passphrase in a window.
        for key in ["SSH_AUTH_SOCK", "SSH_ASKPASS", "DISPLAY"] { if let value = inherited[key] { env[key] = value } }
        let directory = tab.directory ?? group.directory
        let provider = tab.resolvedProvider(in: group)
        let run = command ?? remoteStartupCommand(tab: tab, group: group)
        let script = RemoteHost.script(host: host, tab: tab.id, name: tab.name, directory: directory, run: run)
        view.startProcess(executable: "/bin/sh", args: ["-c", script], environment: env.map { "\($0.key)=\($0.value)" },
                          execName: "sh", currentDirectory: home)
        update(tab.id) {
            $0.provider = provider; $0.agentConnected = false; $0.agentConnectedAt = nil; $0.tuiReady = false
            $0.exited = false; $0.cwd = directory; $0.title = ""
            $0.statusState = nil; $0.statusKind = nil; $0.statusDetail = nil; $0.statusChildren = []
        }
        if provider == .claude {
            RemoteMirrors.shared.follow(tab: tab.id, host: host, directory: directory ?? "~", session: tab.claudeSessionID.uuidString.lowercased())
        }
        // Codex is driven through its app-server, started on the machine and reached through a
        // tunnel; its TUI is then typed into the session's shell, as it is locally.
        if provider == .codex, command == nil { startCodex(view, tab: tab, cwd: directory ?? "~") }
    }

    /// What the host types into a new remote session's shell. For Claude Code, the session's
    /// own conversation: resumed when its copy here shows it exists, and when there is no copy
    /// to tell by, resumed if it can be and started if it can't.
    private func remoteStartupCommand(tab: TabItem, group: TabGroup) -> String? {
        let provider = tab.resolvedProvider(in: group)
        let raw = (tab.command ?? group.command ?? "").trimmingCharacters(in: .whitespaces)
        // Codex is started through its app-server, not by typing its name.
        guard provider != .shell, provider != .codex, !raw.isEmpty else { return nil }
        guard provider == .claude else { return raw }
        var flags = ""
        if let model = (tab.model ?? group.model)?.trimmingCharacters(in: .whitespaces), !model.isEmpty, model != "default", !raw.contains("--model") {
            flags += " --model \(Git.quote(model))"
        }
        if let effort = tab.effort ?? group.effort, !effort.isEmpty, effort != "default", effort != "auto", !raw.contains("--effort") {
            flags += " --effort \(effort)"
        }
        // The project's own switch first; Settings' switch then leaves a command that has a mode alone.
        if tab.skipsPermissions(in: group) { flags += " --dangerously-skip-permissions" }
        let resume = Self.bypassIfEnabled(SessionProvider.claudeCommand(raw, sessionID: tab.claudeSessionID, conversationExists: true) + flags)
        let fresh = Self.bypassIfEnabled(SessionProvider.claudeCommand(raw, sessionID: tab.claudeSessionID, conversationExists: false) + flags)
        if RemoteHost.mirroredTranscript(tab.claudeSessionID.uuidString.lowercased()) != nil || resume == fresh { return resume }
        return "\(resume) || \(fresh)"
    }

    func usesGemini(_ id: UUID) -> Bool {
        guard Persistence.workspaceEnabled, let tab = tab(id), let group = group(containing: id), !group.isRemote else { return false }
        return tab.resolvedProvider(in: group) == .gemini
    }

    func releaseIdleGemini(_ id: UUID) -> Bool {
        guard let session = gemini[id], !session.working, !session.changing, !session.connecting,
              !isWatching(id) else { return false }
        gemini.removeValue(forKey: id)?.close()
        update(id) { $0.agentConnected = false }
        return true
    }

    /// Connect only a visible tab. Restoring a workspace must not start a CLI for
    /// every dormant conversation, or run the provider in a missing project's place.
    func prepareGemini(_ id: UUID) {
        guard usesGemini(id), pendingCommands[id] == nil, runtime[id]?.statusKind != "setup", runtime[id]?.exited != true,
              let tab = tab(id), let group = group(containing: id) else { return }
        if let existing = gemini[id] {
            Task { await existing.connect() }
            return
        }
        let folder = configurationFolder(id)
        guard SessionProvider.gemini.startsAutomatically(in: folder),
              FileManager.default.fileExists(atPath: folder) else {
            applyStatus(.error, kind: nil, message: "Choose an existing project folder for Gemini.", children: [], for: id)
            return
        }
        let model = TranscriptModels.shared.model(for: tab, provider: .gemini,
            claudeFile: { [weak self] in self?.claudeTranscriptURL(for: id) },
            claudeFolder: { [weak self] in self?.claudeProjectFolderURL(for: id) },
            codexThread: { [weak self] in self?.tab(id)?.codexThreadID })
        let preferred = tab.model ?? (group.provider == .gemini ? group.model : nil)
        let session = GeminiSession(folder: folder, sessionID: tab.geminiSessionID, model: preferred, transcript: model)
        session.sharedServers = { [weak self] in
            guard let project = self?.group(containing: id) else { return [] }
            return self?.sessionServers(for: id, provider: .gemini, group: project) ?? []
        }
        session.onStatus = { [weak self, weak session] state, text in
            guard let self, let session, self.gemini[id] === session else { return }
            self.update(id) {
                $0.provider = .gemini; $0.agentConnected = session.ready; $0.busy = session.working
            }
            let kind = state == .blocked ? "permission" : state == .idle && model.endsWithInterruption ? "interrupted" : nil
            self.applyStatus(state, kind: kind, message: text, children: [], for: id)
        }
        session.onConversation = { [weak self] conversation, prompt in
            self?.updateTab(id) {
                $0.geminiSessionID = conversation
                if $0.autoName { $0.name = String(prompt.split(whereSeparator: \.isWhitespace).prefix(6).joined(separator: " ").prefix(45)) }
            }
        }
        session.onModel = { [weak self] value in self?.updateTab(id) { $0.model = value } }
        gemini[id] = session
        objectWillChange.send()
        Task { await session.connect() }
    }

    func openGeminiSession(_ recent: RecentSession) {
        if let existing = allTabs.first(where: { $0.tab.geminiSessionID == recent.id && usesGemini($0.tab.id) }) {
            selectedTabID = existing.tab.id
            return
        }
        let project: UUID
        if let group = groups.first(where: { !$0.isRemote && Self.samePath($0.directory, recent.cwd) }) { project = group.id }
        else {
            var group = TabGroup(name: (recent.cwd as NSString).lastPathComponent, directory: recent.cwd)
            group.provider = .gemini; group.command = "gemini"
            groups.append(group)
            project = group.id
        }
        var tab = TabItem(name: recent.tabName, command: "gemini")
        tab.provider = .gemini; tab.geminiSessionID = recent.id
        addSession(tab, to: project)
    }

    /// Keep interactive sign-in in Gemini CLI, away from transcript storage.
    func openGeminiCLI(for id: UUID) {
        guard usesGemini(id), let group = group(containing: id) else { return }
        if headquarters?.tab.id == id {
            Self.showError("Connect Gemini", "Sign in with the gemini command in a separate terminal, then return to HQ and click Retry.")
            return
        }
        var tab = TabItem(name: "Gemini CLI", directory: configurationFolder(id), command: "")
        tab.provider = .shell
        addSession(tab, to: group.id, setup: "gemini")
        TerminalPeek.shared.show(tab.id, store: self)
    }

    private func startCodex(_ view: TermView, tab: TabItem, cwd: String, fresh: Bool = false) {
        guard codexStarts[tab.id] == nil else { return }
        let host = group(containing: tab.id).flatMap { $0.isRemote ? $0.host : nil }
        update(tab.id) { $0.busy = true; $0.statusState = .working; $0.statusDetail = "Connecting to Codex…" }
        // As for Claude Code: ▶ in a shell continues what the folder has, and so does any session
        // without a conversation when Settings say so. One that another session holds stays with it.
        let continues = !fresh && (codexContinues.remove(tab.id) != nil || UserDefaults.standard.string(forKey: Prefs.startWithoutHistory) == "continue")
        let taken = Set(groups.flatMap(\.tabs).filter { $0.id != tab.id }.compactMap(\.codexThreadID))
        codexStarts[tab.id] = Task { [weak self, weak view] in
            defer {
                if let self, let view, self.terminals[tab.id] === view { self.codexStarts[tab.id] = nil }
            }
            do {
                let choice = self?.codexChoice(tabID: tab.id) ?? (model: nil, effort: nil)
                var cwd = cwd
                // Codex wants the folder's real path: on another machine, "~" is worked out there.
                if let host, let resolved = try? await RemoteMachines.folders(on: host, in: cwd).get().path { cwd = resolved }
                let shared = Persistence.workspaceEnabled && host == nil ? self?.group(containing: tab.id).flatMap { self?.sessionServers(for: tab.id, provider: .codex, group: $0) } : nil
                let launch = try await CodexManager.shared.prepare(tabID: tab.id, threadID: tab.codexThreadID, cwd: cwd, name: tab.name, model: choice.model, effort: choice.effort, host: host,
                                                                           continuing: continues, taken: taken, sharedServers: shared ?? [])
                try Task.checkCancellation()
                guard let self, let view, self.terminals[tab.id] === view else { return }
                self.updateTab(tab.id) { $0.codexThreadID = launch.threadID }
                CodexManager.shared.refreshTranscript(tab.id)
                self.save()
                self.update(tab.id) { $0.agentConnected = true; $0.agentConnectedAt = Date(); $0.busy = false }
                let setup = self.codexSetup.removeValue(forKey: tab.id)
                let command = self.codexFlags(launch.command, tabID: tab.id)
                view.send(txt: (setup.map { Self.afterSetup($0, command) } ?? command) + "\n")
            } catch {
                guard !Task.isCancelled, let self, let view, self.terminals[tab.id] === view else { return }
                self.update(tab.id) { $0.busy = false; $0.statusState = .error; $0.statusDetail = Self.codexStartFailure(error) }
            }
        }
    }

    private func closeAgent(_ id: UUID) {
        pendingCommands[id] = nil
        gemini.removeValue(forKey: id)?.close()
        codexStarts.removeValue(forKey: id)?.cancel()
        CodexManager.shared.close(id)
    }

    /// Kills the shell and everything it spawned (claude, node, …), not just the shell.
    private func killTree(_ view: TermView) {
        let pid = view.process.shellPid
        if pid > 0 { Darwin.kill(-pid, SIGHUP) }
        view.terminate()
        view.keepUntilExit()
    }

    /// Stop the active reply. Escape in a menu or an approval is a different
    /// action and must not mark the conversation as interrupted.
    func interruptTurn(_ id: UUID) {
        guard let rt = runtime[id], !rt.exited, rt.statusState == .working else { return }
        if let session = gemini[id] { session.cancel(); return }
        guard let view = terminals[id] else { return }
        view.interruptGeneration &+= 1
        if rt.provider == .claude { update(id) { $0.statusKind = "interrupting" } }
        view.send(txt: "\u{1b}")
    }

    /// Interrupts whatever runs in the shell, like Ctrl-C. Sent twice because Claude Code
    /// asks for a second Ctrl-C to exit. The shell itself stays at its prompt.
    func stop(_ id: UUID) {
        if let session = gemini[id] { session.cancel(); return }
        terminals[id]?.interruptGeneration &+= 1
        if runtime[id]?.provider == .codex {
            if codexStarts[id] != nil { kill(id); return }
            Task {
                do { try await CodexManager.shared.interrupt(id) }
                catch { Self.showError("Couldn't interrupt Codex", error.localizedDescription) }
            }
            return
        }
        guard let view = terminals[id], !(runtime[id]?.exited ?? true) else { return }
        view.send(txt: "\u{03}")
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.35) { view.send(txt: "\u{03}") }
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) { [weak self] in self?.refreshBusy(id) }
    }

    /// Force-kills the session's whole process tree; the tab shows as exited.
    func kill(_ id: UUID) {
        closeAgent(id)
        if headquarters?.tab.id == id {
            TerminalPeek.shared.hide(id)
            clearAttention(id)
            if let view = terminals.removeValue(forKey: id) {
                killTree(view)
                view.removeFromSuperview()
            }
            update(id) { $0 = TabRuntime(exited: true) }
            return
        }
        guard let view = terminals[id] else { return }
        killTree(view)
        update(id) { $0.exited = true; $0.statusState = nil; $0.busy = false; $0.agentConnected = false }
    }

    /// The last scan of mentioned paths: which session, at what output, and when.
    private var mentionScan: (tab: UUID, output: UInt64, at: Date)?

    /// Rescans the selected session's scrollback for file paths and local URLs (background, cheap).
    func scanMentionedPaths() {
        guard let id = selectedTabID, let view = terminals[id] else { mentionedPaths = []; mentionedURLs = []; mentionScan = nil; return }
        // Copying the whole scrollback is the dear part, so skip it while the screen has had no
        // new output since the last scan of this session. Every 30 seconds it runs anyway, for
        // a file that appeared or went away without a word on the screen.
        let output = view.outputGeneration
        if let last = mentionScan, last.tab == id, last.output == output, Date().timeIntervalSince(last.at) < 30 { return }
        mentionScan = (id, output, Date())
        // Read the buffer on the main actor; match and check files off it.
        let text = view.scrollbackText()
        Task { [weak self] in
            let (paths, urls) = await Task.detached {
                (TermView.mentionedPaths(in: text), TermView.mentionedLocalURLs(in: text))
            }.value
            guard let self, self.selectedTabID == id else { return }
            if self.mentionedPaths != paths { self.mentionedPaths = paths }
            if self.mentionedURLs != urls { self.mentionedURLs = urls }
        }
    }

    /// Types text into a session's prompt as a paste; `submit` presses Return after it.
    /// false when the session isn't running, so nothing was typed.
    @discardableResult
    func sendText(_ text: String, to id: UUID, submit: Bool) -> Bool {
        if usesGemini(id), !TerminalPeek.shared.tabs.contains(id) {
            return submit && gemini[id]?.send(text) == true
        }
        guard let view = terminals[id], !(runtime[id]?.exited ?? true), !inputDialogOpen(id) else { return false }
        // A terminal can outlive the HQ agent. Pin both the paste and each
        // delayed Return to the same foreground job, never the login shell.
        let hq = headquarters?.tab.id == id
        let recipient = hq ? hqAgentPID(id) : nil
        if hq && (recipient == nil || Self.showsChoice(screenLines(id))) { return false }
        if submit, runtime[id]?.statusKind == "interrupted" {
            // Let a new prompt open immediately, before turn/started arrives.
            update(id) { $0.statusKind = nil }
        }
        view.paste(text)
        if submit {
            let generation = view.interruptGeneration
            let stillReady = { [weak self, weak view] in
                guard let self, let view, self.terminal(ifRunning: id) === view,
                      view.interruptGeneration == generation, !self.inputDialogOpen(id) else { return false }
                return !hq || (self.hqAgentPID(id) == recipient && !Self.showsChoice(view.lastLines(12)))
            }
            // A beat later, so the program has taken the paste before Return arrives.
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.15) { [weak view] in
                guard let view, stillReady() else { return }
                view.send(txt: "\r")
                Timing.mark("return", id)
            }
            // An agent's TUI that was busy and read the paste and the Return together takes the
            // Return as a line break inside the paste, and the prompt sits in its input box; the
            // next prompt would then be typed onto it. If it's still there a moment later, press
            // Return again. The box is the last line starting with the agent's prompt mark.
            if runtime[id]?.provider == .claude || runtime[id]?.provider == .codex {
                let head = Self.inputHead(of: text)
                DispatchQueue.main.asyncAfter(deadline: .now() + 1.0) { [weak view] in
                    guard let view, stillReady(), Self.inputHolds(head, in: view.lastLines(12)) else { return }
                    view.send(txt: "\r")
                }
            }
        }
        return true
    }

    func inputDialogOpen(_ id: UUID) -> Bool {
        guard let rt = runtime[id] else { return false }
        if rt.hasInputDialog { return true }
        if rt.provider == .codex {
            return CodexManager.shared.question(for: id)?.blocking == true || CodexManager.shared.approval(for: id) != nil
        }
        return rt.provider == .claude && dialogOnScreen(id)
    }

    /// The start of a prompt's first line, enough to recognise it on the screen.
    nonisolated static func inputHead(of text: String) -> String {
        String((text.split(whereSeparator: \.isNewline).first ?? "").prefix(24)).trimmingCharacters(in: .whitespaces)
    }

    /// Whether the agent's input box, the last screen line starting with Claude Code's ❯ or
    /// Codex's ›, still holds the prompt.
    nonisolated static func inputHolds(_ head: String, in lines: [String]) -> Bool {
        guard head.count >= 3, let box = lines.last(where: { $0.hasPrefix("❯") || $0.hasPrefix("›") }) else { return false }
        return box.contains(head)
    }

    /// The last lines on the session's screen, for views that need to see what the program asks.
    func screenLines(_ id: UUID, count: Int = 12) -> [String] {
        terminals[id]?.lastLines(count) ?? []
    }

    /// How much output the session has had; it changes whenever something new reached the
    /// screen. Pollers compare it with the value they last read at. nil without a terminal.
    func outputGeneration(_ id: UUID) -> UInt64? {
        terminals[id]?.outputGeneration
    }

    /// Raw keys to the program in the session, such as an arrow key or Return.
    func sendKeys(_ keys: String, to id: UUID) {
        if usesGemini(id), keys == "\u{1b}", !TerminalPeek.shared.tabs.contains(id) { gemini[id]?.cancel(); return }
        guard let view = terminals[id], !(runtime[id]?.exited ?? true) else { return }
        view.send(txt: keys)
    }

    /// Whether the program in the session takes a paste as one block, without acting on its newlines.
    func acceptsBracketedPaste(_ id: UUID) -> Bool {
        terminals[id]?.terminalInputStateSnapshot()?.bracketedPasteMode == true
    }

    /// Only inspect a live, blocked tool dialog. The agent may finish drawing it
    /// after reporting the blocked state. Typed Codex requests always win.
    func screenPermission(_ id: UUID) -> PermissionRequest? {
        guard let rt = runtime[id], !rt.exited, rt.awaitsPermission, let view = terminals[id] else { return nil }
        let snapshot = PermissionSnapshot(terminal: ObjectIdentifier(view), generation: view.outputGeneration, stamp: rt.lastActivity)
        let lines = view.permissionLines()
        guard view.outputGeneration == snapshot.generation else { return nil }
        switch rt.provider {
        case .claude:
            return .claude(detail: rt.statusDetail, snapshot: snapshot, once: Self.allowKeys(for: lines),
                           extended: ClaudePermissionMenu.additional(lines))
        case .codex:
            let manager = CodexManager.shared
            guard rt.statusKind == "approval", rt.agentConnected, manager.isConnected(id),
                  manager.approval(for: id) == nil, manager.question(for: id) == nil,
                  let menu = CodexPermissionMenu(lines: lines) else { return nil }
            return .codexMenu(menu, snapshot)
        default: return nil
        }
    }

    /// Use the exact request which supplied the visible buttons. An agent may
    /// advance, disconnect or switch providers while the user is reviewing the choices.
    func answerPermission(_ id: UUID, request: PermissionRequest, choice: PermissionChoice) -> Bool {
        guard let rt = runtime[id], !rt.exited, rt.awaitsPermission else { return false }
        switch request {
        case let .gemini(approval):
            guard rt.provider == .gemini, let session = gemini[id], session.approvals.first?.id == approval.id else { return false }
            switch choice {
            case .allow, .deny:
                let option = approval.single(choice == .allow ? "allow_once" : "reject_once")
                if choice == .deny || option != nil { session.answer(approval.id, option: option?.id) }
            case .other(let option): session.answer(approval.id, option: option)
            }
        case let .codex(approval):
            guard rt.provider == .codex, CodexManager.shared.approval(for: id) == approval else { return false }
            Task {
                do { try await CodexManager.shared.answer(approval, tabID: id, choice: choice) }
                catch { Self.showError("Couldn't answer Codex", error.localizedDescription) }
            }
        case let .codexMenu(menu, snapshot):
            guard case let .codexMenu(current, live) = screenPermission(id), snapshot == live, menu == current,
                  case let .other(option) = choice, let key = current.options.first(where: { $0.id == option })?.keys,
                  let view = terminals[id], view.outputGeneration == live.generation else { return false }
            view.send(txt: key)
        case let .claude(detail, snapshot, once, extended):
            guard rt.provider == .claude, rt.statusDetail == detail, rt.lastActivity == snapshot.stamp,
                  let view = terminals[id], ObjectIdentifier(view) == snapshot.terminal,
                  view.outputGeneration == snapshot.generation else { return false }
            let lines = view.permissionLines()
            let keys: String
            switch choice {
            case .allow:
                guard let once, Self.allowKeys(for: lines) == once else { return false }
                keys = once
            case .deny: keys = "\u{1b}"
            case .other(let id):
                guard extended.contains(where: { $0.id == id }),
                      let digit = ClaudePermissionMenu.keys(for: id, in: lines) else { return false }
                keys = digit
            }
            guard view.outputGeneration == snapshot.generation else { return false }
            view.send(txt: keys)
        }
        return true
    }

    /// Never choose a highlighted rule such as "Always allow" for a one-time approval.
    /// Leave unfamiliar prompts in the terminal for the user to review.
    nonisolated static func allowKeys(for lines: [String]) -> String? {
        ClaudePermissionMenu.once(lines)
    }

    /// Keep the latest measurement even on Home and Statistics. A shortcut can leave
    /// either screen and open Notes before the window has laid out the session again.
    var panelFits = true
    private var panelCrowded: Bool { !panelFits && !HomeState.shared.shown && !showStats }

    private func returnToSession() {
        if Persistence.workspaceEnabled, HomeState.shared.shown { RailState.shared.noteSelection(in: self) }
        HomeState.shared.shown = false
        showStats = false
    }

    /// Shows the right panel on the given tab.
    func showPanel(_ tab: PanelTab) {
        if Persistence.workspaceEnabled || tab == .notes { returnToSession() }
        if Persistence.workspaceEnabled {
            let inspector = SessionInspector.shared
            if tab == .changes { inspector.turn = nil }
            inspector.show(tab)
        }
        UserDefaults.standard.set(tab.rawValue, forKey: Prefs.panelTab)
        showPanel()
    }

    /// Shows the right panel. In a window with no room for it the session list closes, which
    /// makes the room: asked for by name, the panel is not left out of sight.
    func showPanel() {
        if Persistence.workspaceEnabled { SessionInspector.shared.show() }
        else { UserDefaults.standard.set(true, forKey: Prefs.showFiles) }
        if panelCrowded { UserDefaults.standard.set(false, forKey: Prefs.showSidebar) }
    }

    /// The header's button and ⌥⌘F: closes the panel when it is on screen, shows it otherwise.
    /// Switched on but left out of a narrow window counts as not shown.
    func togglePanel() {
        if Persistence.workspaceEnabled {
            let inspector = SessionInspector.shared
            let open = inspector.layout.shown(transcript: promptTarget != nil, terminalDefault: UserDefaults.standard.bool(forKey: Prefs.showFiles))
            if open, !panelCrowded, !HomeState.shared.shown, !showStats { inspector.hide() }
            else {
                returnToSession()
                showPanel()
            }
            return
        }
        if UserDefaults.standard.bool(forKey: Prefs.showFiles), !panelCrowded {
            UserDefaults.standard.set(false, forKey: Prefs.showFiles)
        } else {
            showPanel()
        }
    }

    private func selectAgentSession(_ tabID: UUID) -> Bool {
        guard headquarters?.tab.id != tabID else { return false }
        guard let group = group(containing: tabID) else { return false }
        openGeminiAgent = nil
        if selectedTabID != tabID || HomeState.shared.shown { selectedTabID = tabID }
        if Persistence.workspaceEnabled {
            RailState.shared.noteSelection(in: self)
            SessionInspector.shared.select(group.id)
        }
        return true
    }

    func openAgentTranscript(_ agent: SubAgent, in tabID: UUID) {
        guard selectAgentSession(tabID) else { return }
        openCodexAgent = nil
        openAgent = AgentRef(tabID: tabID, agent: agent)
        showPanel(.agents)
    }

    func openAgentTranscript(_ agent: BackgroundAgent, in tabID: UUID) {
        switch agent {
        case .claude(let child): openAgentTranscript(child, in: tabID)
        case .codex(let child): openAgentTranscript(child, in: tabID)
        case .gemini(let child):
            guard selectAgentSession(tabID) else { return }
            openAgent = nil
            openCodexAgent = nil
            openGeminiAgent = (tabID, child.id)
            showPanel(.agents)
        }
    }

    func openAgentTranscript(_ agent: CodexAgent, in tabID: UUID) {
        guard selectAgentSession(tabID) else { return }
        openAgent = nil
        openCodexAgent = CodexAgentRef(tabID: tabID, agent: agent)
        showPanel(.agents)
    }

    /// Shows a file in the right panel: a web page in the Browser tab, anything else in Files.
    func preview(_ path: String) {
        let url = URL(fileURLWithPath: path)
        if Self.opensInBrowser(url) { showInBrowser(url) } else { previewRequest = path }
    }

    /// Pages belong in the browser, rendered, not in the editor as markup.
    nonisolated static func opensInBrowser(_ url: URL) -> Bool {
        ["html", "htm", "xhtml"].contains(url.pathExtension.lowercased())
    }

    /// Opens a local page in the selected session's browser. The project folder is readable to
    /// it, so the page's own stylesheets, scripts and images load; a page outside the project
    /// gets its own folder.
    func showInBrowser(_ url: URL) {
        guard let id = selectedTabID else { return }
        var folder = url.deletingLastPathComponent()
        if let dir = group(containing: id)?.directory.map({ URL(fileURLWithPath: $0) }),
           url.standardizedFileURL.path.hasPrefix(dir.standardizedFileURL.path + "/") {
            folder = dir
        }
        browser(for: id).load(file: url, within: folder)
        showPanel(.browser)
    }

    /// Opens a link from a session, clicked in its terminal or its transcript. A web address
    /// shows in that session's own browser, beside the conversation it came from; the Browser
    /// tab has a button to take the page to the default browser. Anything else, such as a
    /// mail address, is the system's to open, and so is every link when Settings says so.
    func openLink(_ url: URL, in id: UUID?) {
        guard UserDefaults.standard.string(forKey: Prefs.openLinksIn) != "system",
              let id = id ?? selectedTabID, headquarters?.tab.id != id, TermView.webURL(from: url.absoluteString) != nil else {
            NSWorkspace.shared.open(url)
            return
        }
        browser(for: id).load(url.absoluteString)
        // The panel shows the selected session's browser: bring the link's session forward.
        if selectedTabID != id { selectedTabID = id }
        showPanel(.browser)
    }

    func browser(for id: UUID) -> BrowserSession {
        if let browser = browsers[id] { return browser }
        let browser = BrowserSession(tabID: id)
        browsers[id] = browser
        return browser
    }

    /// Re-checks whether the shell has a child process (claude, a build, …).
    func refreshBusy(_ id: UUID) {
        if usesGemini(id) { return }
        guard let view = terminals[id], !(runtime[id]?.exited ?? true) else { return }
        // A remote session's shell isn't a process here: its agent says so itself when it runs.
        if group(containing: id)?.isRemote == true {
            update(id) { $0.busy = $0.statusState != nil }
            return
        }
        let pid = view.process.shellPid
        let busy = pid > 0 && Self.hasChildProcess(of: pid)
        if runtime[id]?.provider == .codex {
            guard codexStarts[id] == nil else { return }
            // Just connected: the shell hasn't spawned the TUI yet.
            if !busy, let since = runtime[id]?.agentConnectedAt, Date().timeIntervalSince(since) < 4 { return }
            if !busy {
                let lostHQ = headquarters?.tab.id == id && runtime[id]?.agentConnected == true
                update(id) { $0.agentConnected = false; $0.busy = false; $0.tuiReady = false }
                // Codex updates itself on launch when a new version is out, then quits with
                // "Please restart Codex." Do that once, so the session doesn't sit in a shell.
                if Self.asksForRestart(view.lastLines(8)), !codexRelaunched.contains(id) {
                    codexRelaunched.insert(id)
                    // In the background: the session the user is in keeps the window.
                    launch(id)
                } else if lostHQ { hqDelivery.stopped(id, provider: .codex) }
            }
            return
        }
        update(id) { $0.busy = busy }
    }

    /// A terminal title without the spinner the agents animate in front of it.
    nonisolated static func cleanTitle(_ title: String) -> String {
        let spinners: Set<Character> = ["✢", "✳", "✶", "✻", "✽", "·", "⏺", "◐", "◓", "◑", "◒", "⋮"]
        return String(title.drop { character in
            character == " " || spinners.contains(character)
                || character.unicodeScalars.first.map { (0x2800...0x28FF).contains($0.value) } == true
        })
    }

    /// Whether the session's shell runs a child process right now (the agent, a build, …).
    func shellHasChild(_ id: UUID) -> Bool {
        guard let view = terminals[id], !(runtime[id]?.exited ?? true) else { return false }
        let pid = view.process.shellPid
        return pid > 0 && Self.hasChildProcess(of: pid)
    }

    /// A prompt in the foreground shell is different from a background job
    /// being present somewhere in the process tree.
    func terminalAtShell(_ id: UUID) -> Bool {
        guard let view = terminal(ifRunning: id), view.process.shellPid > 0,
              group(containing: id)?.isRemote == false else { return false }
        return tcgetpgrp(view.process.childfd) == view.process.shellPid
    }

    func hqAgentPID(_ id: UUID) -> pid_t? {
        guard let hq = headquarters, hq.tab.id == id, let provider = hq.tab.provider,
              let view = terminal(ifRunning: id), !isStarting(id) else { return nil }
        let pid = tcgetpgrp(view.process.childfd)
        guard pid > 0, pid != view.process.shellPid else { return nil }
        var info = kinfo_proc()
        var size = MemoryLayout<kinfo_proc>.stride
        var mib: [Int32] = [CTL_KERN, KERN_PROC, KERN_PROC_PID, pid]
        guard sysctl(&mib, 4, &info, &size, nil, 0) == 0, size > 0 else { return nil }
        let name = withUnsafePointer(to: info.kp_proc.p_comm) {
            $0.withMemoryRebound(to: CChar.self, capacity: 17) { String(cString: $0) }
        }
        if provider == .codex && !CodexManager.shared.isConnected(id) { return nil }
        if name != provider.command {
            // A generic runtime by itself could be an unrelated foreground job.
            guard name == "node" || name == "bun",
                  (provider == .claude && foregroundClaude(id) == pid) ||
                  (view.terminalInputStateSnapshot()?.bracketedPasteMode == true && Self.showsComposer(view.lastLines(14)))
            else { return nil }
        }
        return pid
    }

    /// Whether an agent runs under the session's shell: `claude` or `codex` themselves, or the
    /// node that runs them. Not the helpers a login shell spawns while it starts up.
    func shellRunsAgent(_ id: UUID) -> Bool {
        guard let view = terminals[id], !(runtime[id]?.exited ?? true) else { return false }
        let pid = view.process.shellPid
        guard pid > 0 else { return false }
        return Self.descendantNames(of: pid).contains { Self.isAgentProcess($0) }
    }

    nonisolated static func isAgentProcess(_ name: String) -> Bool {
        ["claude", "codex", "node", "bun"].contains(name)
    }

    /// The short names (`p_comm`) of every process under `pid`.
    private static func descendantNames(of pid: pid_t) -> [String] {
        var mib: [Int32] = [CTL_KERN, KERN_PROC, KERN_PROC_ALL, 0]
        var size = 0
        guard sysctl(&mib, 4, nil, &size, nil, 0) == 0, size > 0 else { return [] }
        var procs = [kinfo_proc](repeating: kinfo_proc(), count: size / MemoryLayout<kinfo_proc>.stride + 8)
        size = procs.count * MemoryLayout<kinfo_proc>.stride
        guard sysctl(&mib, 4, &procs, &size, nil, 0) == 0 else { return [] }
        let all = Array(procs.prefix(size / MemoryLayout<kinfo_proc>.stride))
        let under = Set(descendants(of: pid))
        return all.filter { under.contains($0.kp_proc.p_pid) }.map { proc in
            withUnsafePointer(to: proc.kp_proc.p_comm) { $0.withMemoryRebound(to: CChar.self, capacity: 17) { String(cString: $0) } }
        }
    }

    /// Whether omux is still bringing the session's agent up: its command not yet typed, or
    /// Codex not yet connected.
    func isStarting(_ id: UUID) -> Bool {
        codexStarts[id] != nil || pendingCommands[id] != nil
    }

    /// The Codex server connects just before the terminal client is spawned.
    /// Let that command reach the shell before considering a restart.
    func hqLaunching(_ id: UUID) -> Bool {
        if isStarting(id) { return true }
        guard let rt = runtime[id], rt.agentConnected, !rt.tuiReady, let since = rt.agentConnectedAt else { return false }
        return Date().timeIntervalSince(since) < 4
    }

    /// Whether Claude Code has a dialog on the screen that takes Return as its answer: the
    /// model or effort switch, or the trust question. Its status doesn't say so.
    func dialogOnScreen(_ id: UUID) -> Bool {
        Self.showsDialog(screenLines(id, count: 14))
    }

    nonisolated static func showsDialog(_ lines: [String]) -> Bool {
        let text = lines.joined(separator: "\n")
        return text.contains(ClaudeScreen.switchModel) || text.contains(ClaudeScreen.changeEffort) || text.localizedCaseInsensitiveContains(ClaudeScreen.trustFolder)
    }

    /// Whether the agent's input box is drawn on the session's screen.
    func composerVisible(_ id: UUID) -> Bool {
        Self.showsComposer(screenLines(id))
    }

    /// Codex's own words for a thread another Codex holds open, made actionable.
    nonisolated static func codexStartFailure(_ error: Error) -> String {
        let text = error.localizedDescription
        guard text.contains("already has an active writer") else { return text }
        return "Another Codex has this conversation open: a terminal, another omux, or an app-server left from a crash. Close it there, or start a new session."
    }

    /// Codex's "Update ran successfully! Please restart Codex." on its way out.
    nonisolated static func asksForRestart(_ lines: [String]) -> Bool {
        lines.contains { $0.localizedCaseInsensitiveContains("restart Codex") }
    }

    /// Claude Code's `❯` or Codex's `›` input box, at the start of a line.
    nonisolated static func showsComposer(_ lines: [String]) -> Bool {
        lines.contains { line in
            let text = line.drop { $0 == " " || $0 == "\u{a0}" }
            return (text.hasPrefix("❯") || text.hasPrefix("›")) && !isChoice(text)
        }
    }

    /// A numbered choice with the cursor on it, "› 1. Try new model": a question Codex asks
    /// before its input box is there. Text typed at it is lost, and its Return answers.
    nonisolated static func showsChoice(_ lines: [String]) -> Bool {
        lines.contains { isChoice($0.drop { $0 == " " || $0 == "\u{a0}" }) }
    }

    private nonisolated static func isChoice(_ text: Substring) -> Bool {
        text.range(of: #"^[›❯][ \u{a0}]*\d+\. "#, options: .regularExpression) != nil
    }

    private static func hasChildProcess(of pid: pid_t) -> Bool {
        !descendants(of: pid).isEmpty
    }

    /// Every process under `pid`: the shell's child, its children, and so on.
    private static func descendants(of pid: pid_t) -> [pid_t] {
        var mib: [Int32] = [CTL_KERN, KERN_PROC, KERN_PROC_ALL, 0]
        var size = 0
        guard sysctl(&mib, 4, nil, &size, nil, 0) == 0, size > 0 else { return [] }
        var procs = [kinfo_proc](repeating: kinfo_proc(), count: size / MemoryLayout<kinfo_proc>.stride + 8)
        size = procs.count * MemoryLayout<kinfo_proc>.stride
        guard sysctl(&mib, 4, &procs, &size, nil, 0) == 0 else { return [] }
        let parents = procs.prefix(size / MemoryLayout<kinfo_proc>.stride).map { ($0.kp_proc.p_pid, $0.kp_eproc.e_ppid) }
        var found: [pid_t] = []
        var frontier: Set<pid_t> = [pid]
        while !frontier.isEmpty {
            let children = parents.filter { frontier.contains($0.1) }.map(\.0)
            frontier = Set(children).subtracting(found)
            found.append(contentsOf: frontier)
        }
        return found
    }

    /// The ~/.claude/projects folder for the session's working directory, where its transcript
    /// and subagent folders appear. nil for a session without a folder.
    func claudeProjectFolderURL(for id: UUID) -> URL? {
        guard let tab = tab(id) else { return nil }
        // A remote session's files are copied to a folder of its own here.
        if let host = group(containing: id)?.host, !host.isEmpty { return RemoteHost.mirrorFolder(host: host, tab: id) }
        guard let folder = runtime[id]?.cwd ?? directory(of: tab) else { return nil }
        return URL(fileURLWithPath: NSHomeDirectory() + "/.claude/projects/" + Self.claudeProjectFolder(for: folder))
    }

    /// The transcript of the session's Claude Code conversation. The `claude` running in the
    /// terminal first (see `liveClaudeSessions`): that follows a /clear, a `claude` typed into a
    /// shell, or `claude --continue`. Else the tab's own id.
    func claudeTranscriptURL(for id: UUID) -> URL? {
        guard let tab = tab(id) else { return nil }
        return Self.claudeTranscriptURL(pinned: tab.claudeSessionID.uuidString.lowercased(), live: liveClaudeSessions(for: id),
                                        lookup: Self.claudeTranscriptURL)
    }

    /// The conversation whose subagents the session lists: the one its `claude` is on, as for the
    /// transcript, else the session's own, in its project folder.
    func claudeConversation(for id: UUID) -> (session: String, project: URL?) {
        Self.claudeConversation(pinned: tab(id)?.claudeSessionID.uuidString.lowercased() ?? "", live: liveClaudeSessions(for: id),
                                project: claudeProjectFolderURL(for: id), lookup: Self.claudeTranscriptURL)
    }

    /// A live conversation with a transcript, in the folder that transcript is in; else the
    /// session's own id in its project folder.
    nonisolated static func claudeConversation(pinned: String, live: [String], project: URL?,
                                               lookup: (String) -> URL?) -> (session: String, project: URL?) {
        for session in live where session != pinned {
            if let url = lookup(session) { return (session, url.deletingLastPathComponent()) }
        }
        return (pinned, project)
    }

    /// The conversations the `claude` processes in the session's terminal are on. Claude Code
    /// records each in <config>/sessions/<pid>.json and keeps it current through /clear and
    /// /resume. <config> is the process's CLAUDE_CONFIG_DIR when it runs with one, else ~/.claude.
    func liveClaudeSessions(for id: UUID) -> [String] {
        guard let view = terminals[id], !(runtime[id]?.exited ?? true) else { return [] }
        let home = NSHomeDirectory()
        return Self.descendants(of: view.process.shellPid).compactMap { pid in
            Self.claudeSessionID(pidFile: Self.claudePidFile(pid, configDirectory: claudeConfigDirectory(of: pid), home: home))
        }
    }

    /// A background agent or a prompt left in scrollback must never authorize
    /// input to the shell. Require a live Claude record for the PTY foreground job.
    func foregroundClaude(_ id: UUID) -> pid_t? {
        guard let view = terminals[id], runtime[id]?.exited == false else { return nil }
        let pid = tcgetpgrp(view.process.childfd)
        guard pid > 0, pid != view.process.shellPid else { return nil }
        let file = Self.claudePidFile(pid, configDirectory: claudeConfigDirectory(of: pid), home: NSHomeDirectory())
        return Self.claudeSessionID(pidFile: file) == nil ? nil : pid
    }

    /// The CLAUDE_CONFIG_DIR each process was started with, "" for none, by pid and start time:
    /// read once per process, since the sessions are looked up many times a minute.
    private var claudeConfigDirectories: [String: String] = [:]

    private func claudeConfigDirectory(of pid: pid_t) -> String {
        guard let started = Self.startTime(of: pid) else { return "" }
        let key = "\(pid)@\(started)"
        if let known = claudeConfigDirectories[key] { return known }
        // A build starts thousands of processes that are gone in a moment, and each read takes
        // a megabyte of buffer: only a process that has stayed a few seconds is asked. `claude`
        // has, by the time its conversation matters; until then it is looked for in ~/.claude.
        guard let since = Double(started), Date().timeIntervalSince1970 - since > 3 else { return "" }
        if claudeConfigDirectories.count > 512 { claudeConfigDirectories.removeAll() }
        let directory = Self.environment(of: pid)["CLAUDE_CONFIG_DIR"] ?? ""
        claudeConfigDirectories[key] = directory
        return directory
    }

    /// When the process started, which tells a pid's process from a later one with the same pid.
    private static func startTime(of pid: pid_t) -> String? {
        var info = kinfo_proc()
        var size = MemoryLayout<kinfo_proc>.stride
        var mib: [Int32] = [CTL_KERN, KERN_PROC, KERN_PROC_PID, pid]
        guard sysctl(&mib, 4, &info, &size, nil, 0) == 0, size > 0 else { return nil }
        let start = info.kp_proc.p_starttime
        return "\(start.tv_sec).\(start.tv_usec)"
    }

    /// Where Claude Code records the conversation of the process `pid`.
    nonisolated static func claudePidFile(_ pid: pid_t, configDirectory: String?, home: String) -> String {
        let config = configDirectory.flatMap { $0.isEmpty ? nil : ($0 as NSString).expandingTildeInPath } ?? home + "/.claude"
        return "\(config)/sessions/\(pid).json"
    }

    /// The session id in a Claude Code process record.
    nonisolated static func claudeSessionID(pidFile path: String) -> String? {
        guard let data = FileManager.default.contents(atPath: path),
              let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return nil }
        // The id becomes part of a file path, and the record is whatever a process in the
        // session wrote: only a real session id is taken.
        guard let id = object["sessionId"] as? String, UUID(uuidString: id) != nil else { return nil }
        return id.lowercased()
    }

    /// The environment one of the user's own processes was started with.
    private static func environment(of pid: pid_t) -> [String: String] {
        var argmax: Int32 = 0
        var length = MemoryLayout<Int32>.size
        var limit: [Int32] = [CTL_KERN, KERN_ARGMAX]
        guard sysctl(&limit, 2, &argmax, &length, nil, 0) == 0, argmax > 0 else { return [:] }
        var bytes = [UInt8](repeating: 0, count: Int(argmax))
        var size = bytes.count
        var mib: [Int32] = [CTL_KERN, KERN_PROCARGS2, pid]
        guard sysctl(&mib, 3, &bytes, &size, nil, 0) == 0 else { return [:] }
        return processArguments(Array(bytes.prefix(size))).environment
    }

    /// Reads KERN_PROCARGS2: the argument count, the executable's path and the NULs after it,
    /// the arguments, then the environment up to an empty string.
    nonisolated static func processArguments(_ bytes: [UInt8]) -> (arguments: [String], environment: [String: String]) {
        guard bytes.count >= 4 else { return ([], [:]) }
        let argc = Int(bytes.withUnsafeBytes { $0.loadUnaligned(as: Int32.self) })
        var index = 4
        func next() -> String? {
            guard index < bytes.count else { return nil }
            let start = index
            while index < bytes.count, bytes[index] != 0 { index += 1 }
            defer { index += 1 }
            return String(decoding: bytes[start..<index], as: UTF8.self)
        }
        _ = next()
        while index < bytes.count, bytes[index] == 0 { index += 1 }
        var arguments: [String] = []
        while arguments.count < argc, let argument = next() { arguments.append(argument) }
        var environment: [String: String] = [:]
        while let entry = next(), !entry.isEmpty {
            guard let equals = entry.firstIndex(of: "=") else { continue }
            environment[String(entry[..<equals])] = String(entry[entry.index(after: equals)...])
        }
        return (arguments, environment)
    }

    /// The tab's own conversation, unless the running `claude` is on another one with a transcript.
    static func claudeTranscriptURL(pinned: String, live: [String], lookup: (String) -> URL?) -> URL? {
        for session in live { if let url = lookup(session) { return url } }
        return lookup(pinned)
    }

    /// ▶: brings the session forward, so what it starts is what you're looking at, and starts it.
    func start(_ id: UUID) {
        if headquarters?.tab.id == id {
            if terminal(ifRunning: id) == nil { restartHQ(id, reconnect: true) }
            else if terminalAtShell(id), !hqLaunching(id), !shellHasChild(id), !usesGemini(id) {
                restartHQ(id, reconnect: true)
            }
            return
        }
        guard location(of: id) != nil, pendingCommands[id] == nil else { return }
        selectedTabID = id
        if let view = terminals[id] { view.window?.makeFirstResponder(view) }
        launch(id)
    }

    /// Starts the selected provider in an idle shell or resumes its exact saved chat, leaving
    /// the selection alone.
    func launch(_ id: UUID) {
        if headquarters?.tab.id == id {
            if !isStarting(id), !shellHasChild(id), !usesGemini(id) { restart(id) }
            return
        }
        // Claude Code updates itself in place: a start is a good moment to learn its new models.
        ClaudeModels.shared.refresh()
        guard let loc = location(of: id), pendingCommands[id] == nil else { return }
        if usesGemini(id) {
            if runtime[id]?.provider != .gemini || runtime[id]?.exited != false { restart(id) }
            prepareGemini(id)
            return
        }
        // ▶ in a plain shell turns it into an agent session, the one chosen in Settings.
        if groups[loc.group].tabs[loc.tab].resolvedProvider(in: groups[loc.group]) == .shell {
            let agent: SessionProvider = UserDefaults.standard.string(forKey: Prefs.playAgent) == "codex" ? .codex : .claude
            groups[loc.group].tabs[loc.tab].provider = agent
            groups[loc.group].tabs[loc.tab].command = agent.command
            // A folder that already has conversations goes on from its latest one, not from
            // nothing: the project's history outlives the sessions that were closed. One that
            // another session holds stays with it. Codex's are looked up as it starts.
            if agent == .codex { codexContinues.insert(id) }
            if agent == .claude, let folder = runtime[id]?.cwd ?? directory(of: groups[loc.group].tabs[loc.tab]) {
                let taken = Set(groups.flatMap(\.tabs).filter { $0.id != id }.map(\.claudeSessionID))
                if let latest = Self.latestClaudeConversation(in: folder, taken: taken) {
                    groups[loc.group].tabs[loc.tab].claudeSessionID = latest
                }
            }
        }
        let tab = groups[loc.group].tabs[loc.tab]
        if let view = terminals[id], !(runtime[id]?.exited ?? true) {
            if runtime[id]?.provider == .codex, runtime[id]?.statusState == .error,
               !CodexManager.shared.isConnected(id) {
                restart(id)
                return
            }
            let remote = groups[loc.group].isRemote
            guard remote || !Self.hasChildProcess(of: view.process.shellPid), codexStarts[id] == nil else { return }
            if remote, runtime[id]?.statusState != nil { return }
            if runtime[id]?.provider != tab.resolvedProvider(in: groups[loc.group]) { restart(id); return }
        }
        if tab.resolvedProvider(in: groups[loc.group]) != .claude {
            if let view = terminals[id], !(runtime[id]?.exited ?? true) {
                // A live Codex TUI is not an idle shell, even when its agent is idle.
                if provider(of: tab) == .codex {
                    startCodex(view, tab: tab, cwd: runtime[id]?.cwd ?? directory(of: tab) ?? NSHomeDirectory())
                } else if let command = startupCommand(tab: tab, group: groups[loc.group]), !command.isEmpty {
                    view.send(txt: command + "\n")
                }
            } else {
                restart(id)
            }
            return
        }
        let session = tab.claudeSessionID.uuidString.lowercased()
        let command = startupCommand(tab: tab, group: groups[loc.group]) ?? Self.bypassIfEnabled("claude --session-id \(session)")
        if let view = terminals[id], !(runtime[id]?.exited ?? true) {
            // Asked now, not remembered: the flag is last set while the login shell was still
            // running its start-up helpers, and nothing refreshes it once the shell is idle.
            refreshBusy(id)
            guard !(runtime[id]?.busy ?? false) else { return }
            view.send(txt: command + "\n")
        } else {
            terminals.removeValue(forKey: id)?.removeFromSuperview()
            makeTerminal(tab: tab, group: groups[loc.group], command: command)
            objectWillChange.send()
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) { [weak self] in self?.refreshBusy(id) }
    }

    /// Resolves the tab's command and, for `claude`, pins it to the tab's session id so the
    /// conversation resumes on relaunch.
    func startupCommand(tab: TabItem, group: TabGroup, fresh: Bool = false) -> String? {
        let raw = (tab.command ?? group.command ?? "").trimmingCharacters(in: .whitespaces)
        if tab.resolvedProvider(in: group) == .shell { return nil }
        guard !raw.isEmpty else { return nil }
        if Persistence.workspaceEnabled && !group.isRemote && tab.resolvedProvider(in: group) == .gemini { return nil }
        guard tab.resolvedProvider(in: group) == .claude else { return raw }
        let session = tab.claudeSessionID.uuidString.lowercased()
        let exists = Self.claudeSessionExists(session)
        // No saved conversation: start fresh, or pick up the folder's latest if Settings say so.
        let continueLatest = !fresh && !exists && UserDefaults.standard.string(forKey: Prefs.startWithoutHistory) == "continue"
        var command = SessionProvider.claudeCommand(raw, sessionID: tab.claudeSessionID, conversationExists: exists, continueLatest: continueLatest)
        // The session's own model and effort, else the project's, unless the command names its own.
        if let model = (tab.model ?? group.model)?.trimmingCharacters(in: .whitespaces), !model.isEmpty, model != "default", !raw.contains("--model") {
            command += " --model \(Git.quote(model))"
        }
        if let effort = tab.effort ?? group.effort, !effort.isEmpty, effort != "default", effort != "auto", !raw.contains("--effort") {
            command += " --effort \(effort)"
        }
        if tab.skipsPermissions(in: group) { command += " --dangerously-skip-permissions" }
        if Persistence.workspaceEnabled, !group.isRemote, !raw.contains("--strict-mcp-config") {
            do {
                let servers = sessionServers(for: tab.id, provider: .claude, group: group)
                if let argument = try SharedMCP.shared.claudeArgument(tab: tab.id, group: group, servers: servers) { command += " " + argument }
                return SharedMCPServer.guardClaudeTokens(headquarters?.tab.id == tab.id ? command : Self.bypassIfEnabled(command), servers: servers)
            } catch {
                Notices.shared.post("Shared MCP unavailable", detail: error.localizedDescription, isError: true)
            }
        }
        return headquarters?.tab.id == tab.id ? command : Self.bypassIfEnabled(command)
    }

    /// Adds bypass permissions mode to a Claude Code command when Settings ask for it.
    static func bypassIfEnabled(_ command: String) -> String {
        UserDefaults.standard.bool(forKey: Prefs.bypassPermissions) ? SessionProvider.withBypassPermissions(command) : command
    }

    /// Codex takes the project's model and effort as config overrides on its command line.
    /// The session's model and effort for Codex, else the project's; nil for the defaults.
    private func codexChoice(tabID: UUID) -> (model: String?, effort: String?) {
        guard let group = group(containing: tabID) else { return (nil, nil) }
        let item = tab(tabID)
        var model = (item?.model ?? group.model)?.trimmingCharacters(in: .whitespaces)
        if model?.isEmpty == true || model == "default" { model = nil }
        var effort = item?.effort ?? group.effort
        if effort?.isEmpty == true || effort == "default" || effort == "auto" { effort = nil }
        return (model, effort)
    }

    /// The same choice on the TUI's command line, for what it shows in its status line.
    private func codexFlags(_ command: String, tabID: UUID) -> String {
        let choice = codexChoice(tabID: tabID)
        var flags: [String] = []
        if let model = choice.model { flags.append("-c model=\(Git.quote(model))") }
        if let effort = choice.effort { flags.append("-c model_reasoning_effort=\(Git.quote(effort))") }
        return flags.isEmpty ? command : command + " " + flags.joined(separator: " ")
    }

    /// Claude Code's folder name for a project: its path with everything but ASCII letters
    /// and digits turned into "-".
    nonisolated static func claudeProjectFolder(for directory: String) -> String {
        ClaudePaths.projectFolder(for: ((directory as NSString).expandingTildeInPath as NSString).standardizingPath)
    }

    /// The folder's newest Claude conversation that has something in it, skipping the ones
    /// `taken` by other sessions. nil for a folder Claude Code has never run in.
    nonisolated static func latestClaudeConversation(in directory: String, taken: Set<UUID> = [],
                                                      projects: String = NSHomeDirectory() + "/.claude/projects") -> UUID? {
        let folder = projects + "/" + claudeProjectFolder(for: directory)
        let fm = FileManager.default
        guard let names = try? fm.contentsOfDirectory(atPath: folder) else { return nil }
        var latest: (id: UUID, date: Date)?
        for name in names where name.hasSuffix(".jsonl") {
            guard let id = UUID(uuidString: String(name.dropLast(6))), !taken.contains(id),
                  let attributes = try? fm.attributesOfItem(atPath: folder + "/" + name),
                  (attributes[.size] as? Int ?? 0) > 0,
                  let date = attributes[.modificationDate] as? Date else { continue }
            if latest.map({ date > $0.date }) ?? true { latest = (id, date) }
        }
        return latest?.id
    }

    /// Claude Code writes each conversation to ~/.claude/projects/<project>/<session>.jsonl.
    private static func claudeSessionExists(_ session: String) -> Bool {
        claudeTranscriptURL(session) != nil
    }

    /// The transcript file of a Claude Code session, once it has written one.
    static func claudeTranscriptURL(_ session: String) -> URL? {
        let projects = NSHomeDirectory() + "/.claude/projects"
        guard let dirs = try? FileManager.default.contentsOfDirectory(atPath: projects) else { return nil }
        for dir in dirs {
            let path = "\(projects)/\(dir)/\(session).jsonl"
            if FileManager.default.fileExists(atPath: path) { return URL(fileURLWithPath: path) }
        }
        return RemoteHost.mirroredTranscript(session)
    }

    /// A project's folder may be typed as "~/app" or "/Users/me/app/"; Finder and agents
    /// report "/Users/me/app".
    nonisolated static func samePath(_ directory: String?, _ path: String) -> Bool {
        func normalized(_ p: String) -> String { ((p as NSString).expandingTildeInPath as NSString).standardizingPath }
        return directory.map(normalized) == normalized(path)
    }

    /// Opens a folder as a new group with one Claude session inside it.
    func openFolder(_ path: String) {
        var isDir: ObjCBool = false
        guard FileManager.default.fileExists(atPath: path, isDirectory: &isDir), isDir.boolValue else { return }
        if let existing = groups.first(where: { Self.samePath($0.directory, path) }) {
            newTab(in: existing.id)
            return
        }
        let group = TabGroup(name: (path as NSString).lastPathComponent, directory: path, tabs: [TabItem(name: "Session 1")])
        groups.append(group)
        makeTerminal(tab: group.tabs[0], group: group)
        selectedTabID = group.tabs[0].id
    }

    /// Opens an existing Claude conversation as a session in the project for its folder.
    func openClaudeSession(_ recent: RecentSession) {
        if let existing = allTabs.first(where: { $0.tab.claudeSessionID == recent.id && provider(of: $0.tab) == .claude }) {
            selectedTabID = existing.tab.id
            return
        }
        let gi: Int
        if let index = groups.firstIndex(where: { Self.samePath($0.directory, recent.cwd) }) {
            gi = index
        } else {
            groups.append(TabGroup(name: (recent.cwd as NSString).lastPathComponent, directory: recent.cwd))
            gi = groups.count - 1
        }
        var tab = TabItem(name: recent.tabName.isEmpty ? "Session" : recent.tabName)
        tab.provider = .claude
        tab.command = "claude"
        tab.claudeSessionID = recent.id
        groups[gi].tabs.append(tab)
        groups[gi].isCollapsed = false
        makeTerminal(tab: tab, group: groups[gi])
        selectedTabID = tab.id
    }

    func openCodexSession(_ recent: CodexConversation) {
        if let existing = allTabs.first(where: { $0.tab.codexThreadID == recent.id && provider(of: $0.tab) == .codex }) {
            selectedTabID = existing.tab.id
            return
        }
        let groupID: UUID
        if let group = groups.first(where: { Self.samePath($0.directory, recent.cwd) }) {
            groupID = group.id
        } else {
            var group = TabGroup(name: (recent.cwd as NSString).lastPathComponent, directory: recent.cwd)
            group.provider = .codex; group.command = "codex"
            groups.append(group); groupID = group.id
        }
        var tab = TabItem(name: String(recent.name.prefix(60)), command: "codex")
        tab.provider = .codex; tab.codexThreadID = recent.id
        addSession(tab, to: groupID)
    }

    func openFolderPanel() {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.allowsMultipleSelection = true
        panel.prompt = "Open"
        guard panel.runModal() == .OK else { return }
        panel.urls.forEach { openFolder($0.path) }
    }

    private func handle(_ event: TermEvent, for id: UUID) {
        switch event {
        case .setupFinished(let token, let success):
            guard pendingCommands[id] == token, usesGemini(id) else { return }
            pendingCommands[id] = nil
            guard success else {
                applyStatus(.error, kind: "setup", message: "Worktree setup failed. Check the terminal before restarting Gemini.", children: [], for: id)
                return
            }
            applyStatus(.idle, kind: nil, message: nil, children: [], for: id)
            if selectedTabID == id { prepareGemini(id) }
        case .bell:
            if !isWatching(id) { update(id) { $0.needsAttention = true } }
        case .title(let raw):
            // Claude Code and Codex spin a glyph in the title while they work, ten times a
            // second: not a change, and not worth a redraw of the window each time.
            let title = Self.cleanTitle(raw)
            guard runtime[id]?.title != title else { return }
            refreshBusy(id)
            // Claude Code rewrites the title as its state changes; treat that as activity.
            update(id) {
                if $0.title != title, !isWatching(id) { $0.hasActivity = true }
                if $0.title != title { $0.lastActivity = Date() }
                $0.title = title
            }
            if runtime[id]?.provider == .claude, tab(id)?.autoName == true,
               let name = TabItem.name(fromTitle: title), tab(id)?.name != name {
                updateTab(id) { $0.name = name }
            }
        case .directory(let dir):
            update(id) { $0.cwd = dir }
            // The shell is at its prompt again: whatever ran in it is gone.
            refreshBusy(id)
        case .exited:
            if usesGemini(id) { closeAgent(id) }
            update(id) { $0.exited = true; $0.statusState = nil; $0.statusKind = nil; $0.statusChildren = []; $0.busy = false }
        case .openPath(let path):
            preview(path)
        case .openLink(let url):
            openLink(url, in: id)
        case .status(let state, let kind, let message, let children):
            if usesGemini(id) { return }
            // Codex also emits terminal OSC status. Its protocol is authoritative, particularly
            // for approval IDs; mixing both can revive stale buttons. Its first idle does say
            // that the TUI has drawn its prompt and takes input.
            if runtime[id]?.provider == .codex {
                if state == .idle, runtime[id]?.tuiReady == false { update(id) { $0.tuiReady = true } }
                if state == .idle { codexRelaunched.remove(id) }
                return
            }
            applyStatus(state, kind: kind, message: message, children: children, for: id)
        case .notification(let title, let body):
            guard !isWatching(id) else { return }
            update(id) { $0.needsAttention = true }
            if UserDefaults.standard.object(forKey: Prefs.notifyPrograms) as? Bool ?? true {
                notify(id, subtitle: title, body: body)
            }
        }
    }

    /// Marks a project as in use: an agent reported status. Opening a session or using its shell
    /// doesn't count. The project moves to the top of the sidebar when it is activated: an agent
    /// starts a turn in it while no agent was up in the project, or after an hour without a turn.
    /// So the projects sit in the order they were activated, the latest first. Prompts while the
    /// project is at work don't move it, nor do status ticks during a turn, so the list holds still.
    private func touchProject(of id: UUID, activated: Bool, agentWasUp: Bool) {
        guard let group = group(containing: id) else { return }
        let wasActive = isActive(group, ignoring: id)
        if group.forcedIdle { updateGroup(group.id) { $0.forcedIdle = false } }
        var moves = !wasActive
        if activated {
            moves = moves || Self.activates(agentUp: agentWasUp || hasAgentUp(group, ignoring: id), lastTurn: group.lastActive)
            updateGroup(group.id) { $0.lastActive = Date() }
        }
        if moves { moveToTop(group.id) }
    }

    /// A project with no turn for this long counts as activated again by its next one.
    nonisolated static let reactivateAfter: TimeInterval = 3600

    /// Whether a turn starting now activates the project: nothing of the agent was up in it, or
    /// its last turn started over `reactivateAfter` ago (or never).
    nonisolated static func activates(agentUp: Bool, lastTurn: Date?, now: Date = Date()) -> Bool {
        guard let lastTurn else { return true }
        return !agentUp || now.timeIntervalSince(lastTurn) > reactivateAfter
    }

    /// Whether an agent is up in any session of the project other than `ignored`.
    private func hasAgentUp(_ group: TabGroup, ignoring ignored: UUID?) -> Bool {
        group.tabs.contains { tab in
            guard tab.id != ignored, let rt = runtime[tab.id], !rt.exited else { return false }
            return rt.statusState != nil
        }
    }

    /// Pin to Top in a project's menu: the project sits above the projects at work, after any
    /// pinned before it, and never folds into the idle stack. Unpinning leaves it where it is,
    /// counted as just used so it doesn't drop straight into the stack.
    func pin(_ groupID: UUID, _ pinned: Bool) {
        updateGroup(groupID) { $0.pinned = pinned; if !pinned { $0.lastActive = Date() } else { $0.forcedIdle = false } }
        guard pinned, let index = groups.firstIndex(where: { $0.id == groupID }) else { return }
        let last = groups.indices.last { $0 != index && groups[$0].pinned }
        if let offset = Self.offsetJoiningActive(from: index, afterLastActive: last) {
            groups.move(fromOffsets: [index], toOffset: offset)
        }
    }

    /// Move to Active in a project's menu: out of the idle stack, to the top of the projects at work.
    func wake(_ groupID: UUID) {
        updateGroup(groupID) { $0.forcedIdle = false; $0.lastActive = Date() }
        moveToTop(groupID)
    }

    /// Puts an active project first in the sidebar; pinned projects are listed ahead of it regardless.
    private func moveToTop(_ groupID: UUID) {
        guard let index = groups.firstIndex(where: { $0.id == groupID }), index > 0, isActive(groups[index]) else { return }
        withAnimation(.easeInOut(duration: 0.25)) { groups.move(fromOffsets: [index], toOffset: 0) }
    }

    /// Where a project at `index` goes to sit right after the last active project (nil when none
    /// is active: the top), as an offset for `move(fromOffsets:toOffset:)`; nil when it is there already.
    nonisolated static func offsetJoiningActive(from index: Int, afterLastActive last: Int?) -> Int? {
        guard let last else { return index == 0 ? nil : 0 }
        if index == last + 1 { return nil }
        return last + 1
    }

    /// When an agent last worked in the project: status events while the app runs, and the
    /// transcripts' modification dates for what happened before. Opening a session doesn't count.
    func lastActivity(_ group: TabGroup) -> Date {
        let files = group.tabs.map { TranscriptDates.shared.date(for: $0) }.compactMap { $0 }.max() ?? .distantPast
        return max(files, group.lastActive ?? .distantPast)
    }

    /// Projects quiet for this long fold into the idle stack.
    static let idleAfter: TimeInterval = 3 * 24 * 3600

    /// A project with something going on, or anything in the last three days: an agent running
    /// or waiting, a program in a shell, a session asking for attention, or recent use.
    /// Selection alone doesn't count, so clicks don't reorder. `ignoring` leaves one session's
    /// runtime out, to ask what the project was before that session's agent spoke up.
    func isActive(_ group: TabGroup, ignoring ignored: UUID? = nil) -> Bool {
        if group.pinned { return true }
        if group.forcedIdle { return false }
        if Date().timeIntervalSince(lastActivity(group)) < Self.idleAfter { return true }
        return group.tabs.contains { tab in
            guard tab.id != ignored, let rt = runtime[tab.id], !rt.exited else { return false }
            return rt.busy || rt.statusState == .working || rt.statusState == .blocked || rt.needsAttention
        }
    }

    /// Whether a status change is the agent starting a turn: from nothing, as it comes up, or
    /// into working from any other state, as after a prompt or an answered permission.
    nonisolated static func startsTurn(from previous: TabRuntime.StatusState?, to state: TabRuntime.StatusState?) -> Bool {
        guard let state else { return false }
        if previous == nil { return true }
        return state == .working && previous != .working
    }

    private func applyStatus(_ state: TabRuntime.StatusState?, kind: String?, message: String?, children: [TabRuntime.StatusChild], for id: UUID) {
        let previous = runtime[id]?.statusState
        let resolved = previous == .blocked && state != .blocked
        if resolved {
            Notifier.shared.clear(tabID: id)
            TranscriptModels.shared.clearAnswer(id)
        }
        if state != nil { touchProject(of: id, activated: Self.startsTurn(from: previous, to: state), agentWasUp: previous != nil) }
        // Subagent rows follow the session's turns: a child listed or a turn ended is worth a look.
        if previous != state || (runtime[id]?.statusChildren ?? []) != children { AgentMonitor.shared.schedulePoll() }
        update(id) {
            if $0.statusState != state || $0.statusDetail != message { $0.lastActivity = Date() }
            $0.statusKind = $0.reportedKind(kind, for: state)
            $0.statusState = state; $0.statusDetail = message; $0.statusChildren = children
            if resolved { $0.needsAttention = false }
            if state == .blocked || state == .done, !isWatching(id) { $0.needsAttention = true }
        }
        if state != previous {
            CoordinatorHub.shared.record(id, status: state, interrupted: kind == "interrupted")
            notifyStatusChange(id)
        }
    }

    /// Notifies when a session you aren't looking at starts waiting on you, or finishes.
    /// Only on a change of state, so a session that stays blocked notifies once.
    private func notifyStatusChange(_ id: UUID) {
        guard !isWatching(id), let rt = runtime[id], let state = rt.statusState else { return }
        let enabled: Bool
        switch state {
        case .blocked: enabled = UserDefaults.standard.object(forKey: Prefs.notifyNeedsYou) as? Bool ?? true
        case .done, .error: enabled = UserDefaults.standard.bool(forKey: Prefs.notifyDone)
        case .idle, .working: enabled = false
        }
        guard enabled, let line = rt.statusLine(showFolder: false) else { return }
        notify(id, body: line)
    }

    /// The session's name as the title, its project (or the program's own title) under it.
    private func notify(_ id: UUID, subtitle: String? = nil, body: String) {
        guard let tab = tab(id) else { return }
        Notifier.shared.post(tabID: id, title: tab.name, subtitle: subtitle ?? group(containing: id)?.name, body: body)
    }

    /// Brings omux forward on a session, e.g. from a click on its notification.
    func reveal(_ id: UUID) {
        guard tab(id) != nil else { return }
        AppDelegate.openWindow?(id: "main")
        NSApp.activate()
        showConversation(id)
    }

    private func isWatching(_ id: UUID) -> Bool {
        foregroundSessionID == id && NSApp.isActive && NSApp.keyWindow != nil
    }

    /// Flags a session for something that happened outside its terminal, like its pull
    /// request's checks failing.
    func requestAttention(_ id: UUID) {
        // A late result for a closed tab would leave a badge nothing can clear.
        guard tab(id) != nil else { return }
        if !isWatching(id) { update(id) { $0.needsAttention = true } }
    }

    private func clearAttention(_ id: UUID) {
        update(id) { $0.hasActivity = false; $0.needsAttention = false }
        Notifier.shared.clear(tabID: id)
    }

    private func update(_ id: UUID, _ mutate: (inout TabRuntime) -> Void) {
        var value = runtime[id] ?? TabRuntime()
        let before = value
        mutate(&value)
        guard value != before else { return }
        // The sidebar's order, the panes and the dock care about the coarse state only.
        if value.coarse != before.coarse || runtime[id] == nil { objectWillChange.send() }
        runtime[id] = value
        sessions[id]?.runtime = value
    }

    // MARK: Tabs

    /// The new session's id, or nil when nothing was created right away (worktree sheet, cancelled folder).
    @discardableResult
    func newTab(in groupID: UUID? = nil, command: String? = nil) -> UUID? {
        let target = groupID ?? (Persistence.workspaceEnabled && HomeState.shared.shown ? workspaceGroup?.id : selectedGroup?.id)
        guard let gi = groups.firstIndex(where: { $0.id == target }) ?? groups.indices.first else {
            newGroup()
            return nil
        }
        if command != "", groups[gi].useWorktrees {
            newWorktreeDraft = nil
            newWorktreeProvider = command.map { SessionProvider.infer(command: $0) }
            newWorktreeGroupID = groups[gi].id
            return nil
        }
        let tab = TabItem(name: "Session \(groups[gi].tabs.count + 1)", command: command)
        // An agent needs a project folder; ask for it now rather than opening the shell and waiting.
        if tab.resolvedProvider(in: groups[gi]).isAgent, !askFolderIfMissing(groupIndex: gi) { return nil }
        groups[gi].tabs.append(tab)
        groups[gi].isCollapsed = false
        makeTerminal(tab: tab, group: groups[gi])
        selectedTabID = tab.id
        return tab.id
    }

    /// Adds a ready-made session to a project and starts it. `setup` runs once before the
    /// session's command, which only starts if it succeeds.
    func addSession(_ tab: TabItem, to groupID: UUID, setup: String? = nil, select: Bool = true, fresh: Bool = false) {
        guard let gi = groups.firstIndex(where: { $0.id == groupID }) else { return }
        groups[gi].tabs.append(tab)
        groups[gi].isCollapsed = false
        var command: String?
        if let setup = setup?.trimmingCharacters(in: .whitespacesAndNewlines), !setup.isEmpty {
            if tab.resolvedProvider(in: groups[gi]) == .codex {
                // Codex starts after its app-server connects; the setup runs in front of it then.
                codexSetup[tab.id] = setup
            } else {
                command = Self.afterSetup(setup, startupCommand(tab: tab, group: groups[gi]))
            }
        }
        makeTerminal(tab: tab, group: groups[gi], command: command, fresh: fresh)
        if select { selectedTabID = tab.id }
    }

    nonisolated static func geminiSetup(_ setup: String, token: UUID) -> String {
        let ok = "printf '\\033]7502;\(token):ok\\007'"
        let failed = "printf '\\033]7502;\(token):failed\\007'"
        return afterSetup(setup, ok) + " || " + failed
    }

    /// `command` after `setup`, only if it succeeds. A trailing ";" or "&" can't stand in
    /// front of "&&", and "&" already ends the setup by putting it in the background.
    nonisolated static func afterSetup(_ setup: String, _ command: String?) -> String {
        var setup = setup.trimmingCharacters(in: .whitespacesAndNewlines)
        // An escaped "\;" (find -exec) is an argument, not a separator.
        while setup.hasSuffix(";"), !setup.hasSuffix("\\;") { setup = String(setup.dropLast()).trimmingCharacters(in: .whitespaces) }
        guard let command else { return setup }
        let background = setup.hasSuffix("&") && !setup.hasSuffix("&&") && !setup.hasSuffix("\\&")
        return setup + (background ? " " : " && ") + command
    }

    func closeTab(_ id: UUID) {
        PaneCompose.shared.terminalDrafts[id] = nil
        if Persistence.workspaceEnabled { SharedMCP.shared.clearLaunchFile(id) }
        closeAgent(id)
        if composerSessions.contains(id) { composerSessions.remove(id) }
        ComposeDrafts.pendingSection[id] = nil
        guard let loc = location(of: id) else { return }
        // Closed here, a remote session is closed there: without this it would run on unseen.
        if let host = groups[loc.group].host, groups[loc.group].isRemote {
            RemoteHost.run("\(RemoteHost.remoteBinary) close \(id.uuidString.lowercased())", on: host)
            RemoteMirrors.shared.forget(tab: id, host: host)
        }
        if let view = terminals.removeValue(forKey: id) {
            killTree(view)
            view.removeFromSuperview()
        }
        objectWillChange.send()
        runtime[id] = nil
        sessions[id] = nil
        // Only the closed pane goes; its neighbours fill the space and one of them takes the selection.
        let nextPane = detachPane(id)
        CoordinatorHub.shared.forget(id)
        cliChildren[id] = nil
        for key in cliChildren.keys { cliChildren[key]?.remove(id) }
        Notifier.shared.clear(tabID: id)
        Changes.shared.forgetViewed(tab: id)
        PromptShelf.shared.clear(id)
        browsers.removeValue(forKey: id)?.close()
        if openAgent?.tabID == id { openAgent = nil }
        if openCodexAgent?.tabID == id { openCodexAgent = nil }
        if openGeminiAgent?.tabID == id { openGeminiAgent = nil }
        BackgroundAgents.shared.forgetGemini(id)
        groups[loc.group].tabs.remove(at: loc.tab)
        if selectedTabID == id {
            let siblings = groups[loc.group].tabs
            selectAfterRemoval(nextPane ?? (siblings.isEmpty ? allTabs.first?.tab.id : siblings[min(loc.tab, siblings.count - 1)].id))
        }
    }

    /// Makes the session run the other agent, with a model if one was picked: a running session
    /// restarts into it, a stopped or plain shell session starts it. Each agent keeps its own
    /// conversation on the session, so coming back to one resumes where it left off; the hand-off
    /// the compose box sends carries what happened meanwhile.
    func switchProvider(_ id: UUID, to provider: SessionProvider, model: String?) {
        if let hq = headquarters, hq.tab.id == id {
            guard provider == hq.tab.provider else { return }
            updateTab(id) { $0.model = model }
            restart(id)
            return
        }
        guard location(of: id) != nil, provider.isAgent, provider != .gemini || (Persistence.workspaceEnabled && group(containing: id)?.isRemote == false) else { return }
        updateTab(id) {
            $0.provider = provider
            $0.command = provider.command
            $0.model = model
        }
        if terminals[id] != nil, !(runtime[id]?.exited ?? true) { restart(id) } else { start(id) }
    }

    /// Whether the session has a conversation with the agent to resume: Codex's thread, or a
    /// transcript file for the Claude Code session id.
    func hasConversation(_ id: UUID, with provider: SessionProvider) -> Bool {
        guard let tab = tab(id) else { return false }
        switch provider {
        case .codex: return tab.codexThreadID != nil
        case .gemini: return tab.geminiSessionID != nil
        case .claude: return Self.claudeSessionExists(tab.claudeSessionID.uuidString.lowercased())
        default: return false
        }
    }

    private func restartHQ(_ id: UUID, reconnect: Bool = false) {
        guard let hq = headquarters, hq.tab.id == id,
              let access = CoordinatorHub.shared.access(id, in: self),
              groups.contains(where: { access.mode($0) != .off }) else { return }
        do { try Headquarters.prepareDirectory() }
        catch { Self.showError("Couldn’t start HQ", error.localizedDescription); return }
        if hqDelivery.phase == .stopped(hq.group.provider) { hqDelivery.dismiss() }
        let command = reconnect && hq.tab.provider == .codex ? CodexManager.shared.reconnectCommand(hq.tab) : nil
        if command == nil { closeAgent(id) }
        if let old = terminals.removeValue(forKey: id) { killTree(old); old.removeFromSuperview() }
        TerminalPeek.shared.hide(id)
        makeTerminal(tab: hq.tab, group: hq.group, command: command.map { codexFlags($0, tabID: id) }, fresh: true)
        if command != nil {
            update(id) { $0.agentConnected = true; $0.agentConnectedAt = Date() }
            CodexManager.shared.publishSession(id)
        }
        if usesGemini(id) { prepareGemini(id) }
        objectWillChange.send()
    }

    func restart(_ id: UUID) {
        if headquarters?.tab.id == id { restartHQ(id); return }
        closeAgent(id)
        guard let loc = location(of: id) else { return }
        if let view = terminals.removeValue(forKey: id) {
            killTree(view)
            view.removeFromSuperview()
        }
        makeTerminal(tab: groups[loc.group].tabs[loc.tab], group: groups[loc.group])
        objectWillChange.send()
    }

    func rename(_ id: UUID, to name: String) {
        let trimmed = name.trimmingCharacters(in: .whitespaces)
        guard !trimmed.isEmpty else { return }
        if let loc = location(of: id) {
            groups[loc.group].tabs[loc.tab].name = trimmed
            groups[loc.group].tabs[loc.tab].autoName = false
        } else if let gi = groups.firstIndex(where: { $0.id == id }) {
            groups[gi].name = trimmed
        }
    }

    func updateTab(_ id: UUID, _ mutate: (inout TabItem) -> Void) {
        if var hq = headquarters, hq.tab.id == id {
            mutate(&hq.tab)
            headquarters = hq
            save()
            return
        }
        guard let loc = location(of: id) else { return }
        mutate(&groups[loc.group].tabs[loc.tab])
    }

    func updateGroup(_ id: UUID, _ mutate: (inout TabGroup) -> Void) {
        guard let gi = groups.firstIndex(where: { $0.id == id }) else { return }
        mutate(&groups[gi])
    }

    func moveTabs(in groupID: UUID, from source: IndexSet, to destination: Int) {
        updateGroup(groupID) { $0.tabs.move(fromOffsets: source, toOffset: destination) }
    }

    func moveTab(_ id: UUID, toGroup groupID: UUID) {
        guard let loc = location(of: id), let gi = groups.firstIndex(where: { $0.id == groupID }), groups[loc.group].id != groupID else { return }
        detachPane(id)
        let tab = groups[loc.group].tabs.remove(at: loc.tab)
        groups[gi].tabs.append(tab)
        groups[gi].isCollapsed = false
    }

    // MARK: Groups

    /// Where a session's folder is, for what looks at its Git state: the folder itself, or for a
    /// project on another machine, that folder there.
    func gitLocation(of tab: TabItem) -> String? {
        guard let group = group(containing: tab.id), group.isRemote, let host = group.host else { return directory(of: tab) }
        return RemotePath.make(host: host, path: tab.directory ?? group.directory ?? "~")
    }

    /// A project on another machine, with its first session, which sets the machine up if
    /// it isn't and starts the agent there.
    func newRemoteGroup(name: String, host: String, directory: String?, provider: SessionProvider) {
        guard RemoteMachines.isValid(host) else { return }
        var group = TabGroup(name: name.isEmpty ? host : name, directory: directory, tabs: [TabItem(name: "Session 1")])
        group.host = host
        group.provider = provider
        group.command = provider.command
        groups.append(group)
        RemoteMachines.shared.remember(host)
        makeTerminal(tab: group.tabs[0], group: group)
        selectedTabID = group.tabs[0].id
    }

    /// Shows here a session that runs on a machine but isn't open in this omux: one started
    /// by omux on another Mac, say. It goes into a project of that machine and folder, made
    /// if there is none, as a plain terminal on the session as it is.
    func adoptRemoteSession(_ session: SessionInfo, on host: String) {
        guard let id = UUID(uuidString: session.id), tab(id) == nil, RemoteMachines.isValid(host) else { return }
        var item = TabItem(name: session.name, command: "")
        item.id = id
        item.provider = .shell
        item.autoName = false
        if let index = groups.firstIndex(where: { $0.host == host && $0.directory == session.directory }) ?? groups.firstIndex(where: { $0.host == host }) {
            groups[index].tabs.append(item)
            makeTerminal(tab: item, group: groups[index])
        } else {
            var group = TabGroup(name: (session.directory as NSString).lastPathComponent, directory: session.directory, tabs: [item])
            group.host = host
            group.provider = .shell
            group.command = ""
            groups.append(group)
            makeTerminal(tab: item, group: group)
        }
        selectedTabID = id
    }

    func newGroup() {
        // A project is a folder first; cancelling still makes one, named by hand, with no agent yet.
        let folder = Self.chooseFolder(prompt: "Choose the project's folder")
        let name = folder.map { ($0 as NSString).lastPathComponent } ?? "Project \(groups.count + 1)"
        let group = TabGroup(name: name, directory: folder, tabs: [TabItem(name: "Session 1")])
        groups.append(group)
        makeTerminal(tab: group.tabs[0], group: group)
        selectedTabID = group.tabs[0].id
        if folder == nil { renamingID = group.id }
    }

    /// Projects brought over from another app. Their sessions stay stopped, as restored ones do,
    /// until selected or played: a terminal for each of dozens of projects at once isn't wanted.
    func importGroups(_ new: [TabGroup]) {
        // Before the groups are published, so a view looking at a session finds it stopped.
        for tab in new.flatMap(\.tabs) { runtime[tab.id] = TabRuntime(exited: true) }
        groups.append(contentsOf: new)
    }

    /// Asks for the project's folder when it has none; false when the user cancelled.
    private func askFolderIfMissing(groupIndex gi: Int) -> Bool {
        guard (groups[gi].directory ?? "").isEmpty else { return true }
        guard let folder = Self.chooseFolder(prompt: "Choose the folder for \(groups[gi].name)") else { return false }
        groups[gi].directory = folder
        if groups[gi].name == "Default" || groups[gi].name.hasPrefix("Project ") { groups[gi].name = (folder as NSString).lastPathComponent }
        return true
    }

    static func chooseFolder(prompt: String) -> String? {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.allowsMultipleSelection = false
        panel.message = prompt
        panel.prompt = "Choose"
        return panel.runModal() == .OK ? panel.url?.path : nil
    }

    func deleteGroup(_ id: UUID) {
        guard let gi = groups.firstIndex(where: { $0.id == id }) else { return }
        let running = groups[gi].tabs.filter { !(runtime[$0.id]?.exited ?? true) }.count
        if running > 0 {
            let alert = NSAlert()
            alert.messageText = "Delete “\(groups[gi].name)”?"
            alert.informativeText = "\(running) running session\(running == 1 ? "" : "s") will be closed."
            alert.addButton(withTitle: "Delete")
            alert.addButton(withTitle: "Cancel")
            guard alert.runModal() == .alertFirstButtonReturn else { return }
        }
        for tab in groups[gi].tabs { closeTab(tab.id) }
        groups.remove(at: gi)
        if groups.isEmpty { newGroup() }
    }

    /// Drops `groupID` at the position of `targetID`.
    func moveGroup(_ groupID: UUID, onto targetID: UUID) {
        if Persistence.workspaceEnabled {
            WorkspaceSettings.shared.layout.move(groupID, onto: targetID, groups: groups)
            return
        }
        guard groupID != targetID,
              let from = groups.firstIndex(where: { $0.id == groupID }),
              let to = groups.firstIndex(where: { $0.id == targetID }) else { return }
        let group = groups.remove(at: from)
        groups.insert(group, at: to)
    }

    /// Applies a drag in the flat sidebar list. Moving a project row reorders projects;
    /// moving a session row places it under whichever project row ends up above it.
    func moveRows(_ rows: [SidebarRow], from source: IndexSet, to destination: Int) {
        guard let first = source.first else { return }
        var moved = rows
        moved.move(fromOffsets: source, toOffset: destination)
        switch rows[first] {
        case .group:
            let order = moved.compactMap { row -> UUID? in
                if case .group(let g) = row { return g.id } else { return nil }
            }
            // Projects not in the list (stacked as idle) keep their place after the visible ones.
            let hidden = groups.enumerated().compactMap { order.contains($0.element.id) ? nil : $0.element.id }
            let full = order + hidden
            groups.sort { a, b in (full.firstIndex(of: a.id) ?? 0) < (full.firstIndex(of: b.id) ?? 0) }
        case .shells, .projects:
            return
        case .tab(let tab, let fromGroupID), .nested(let tab, let fromGroupID):
            guard let newIndex = moved.firstIndex(where: { $0.id == tab.id }) else { return }
            var targetID = groups.first?.id
            var position = 0
            for row in moved[..<newIndex].reversed() {
                if case .group(let g) = row { targetID = g.id; break }
                position += 1
            }
            guard let targetID, let gi = groups.firstIndex(where: { $0.id == targetID }),
                  let loc = location(of: tab.id) else { return }
            if fromGroupID == targetID {
                groups[gi].tabs.remove(at: loc.tab)
                groups[gi].tabs.insert(tab, at: min(position, groups[gi].tabs.count))
            } else {
                detachPane(tab.id)
                groups[loc.group].tabs.remove(at: loc.tab)
                groups[gi].tabs.insert(tab, at: min(position, groups[gi].tabs.count))
                groups[gi].isCollapsed = false
            }
        }
    }

    func moveGroup(_ groupID: UUID, by offset: Int) {
        if Persistence.workspaceEnabled, UserDefaults.standard.string(forKey: Prefs.sidebarLayout) != "list" {
            let ordered = WorkspaceSettings.shared.layout.arranged(groups)
            guard let from = ordered.firstIndex(where: { $0.id == groupID }), ordered.indices.contains(from + offset) else { return }
            moveGroup(groupID, onto: ordered[from + offset].id)
            return
        }
        guard let from = groups.firstIndex(where: { $0.id == groupID }) else { return }
        let to = from + offset
        guard groups.indices.contains(to) else { return }
        groups.swapAt(from, to)
    }

    func expandedBinding(_ groupID: UUID) -> Binding<Bool> {
        Binding(
            get: { !(self.groups.first(where: { $0.id == groupID })?.isCollapsed ?? false) },
            set: { expanded in self.updateGroup(groupID) { $0.isCollapsed = !expanded } }
        )
    }

    // MARK: Navigation

    func selectIndex(_ index: Int) {
        guard let group = selectedGroup, group.tabs.indices.contains(index) else { return }
        selectedTabID = group.tabs[index].id
    }

    func selectRelative(_ offset: Int) {
        let tabs = allTabs.map(\.tab.id)
        guard !tabs.isEmpty else { return }
        let current = selectedTabID.flatMap(tabs.firstIndex(of:)) ?? 0
        selectedTabID = tabs[(current + offset + tabs.count) % tabs.count]
    }

    // MARK: Persistence

    private func save() {
        Persistence.save(Workspace(groups: groups, selectedTabID: selectedTabID,
                                   layouts: Dictionary(uniqueKeysWithValues: layouts.map { ($0.key.uuidString, $0.value) }),
                                   headquarters: headquarters))
    }

    func applyAppearance() {
        let theme = Theme.current
        terminals.values.forEach { $0.apply(theme) }
    }

    /// Saves the layout and kills every session's process tree, running or not.
    func prepareForTermination() {
        CommandServer.shared.stop()
        save()
        codexStarts.values.forEach { $0.cancel() }
        for session in gemini.values { session.close() }
        gemini.removeAll()
        CodexManager.shared.shutdown()
        terminals.values.forEach(killTree)
    }
}
