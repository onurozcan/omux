import SwiftUI
import UniformTypeIdentifiers

/// One row of the flat sidebar list: a project header, a session, or a stack of idle shells.
enum SidebarRow: Identifiable, Hashable {
    case group(TabGroup)
    case tab(TabItem, groupID: UUID)
    /// A shell listed under its stack, indented with a guide line.
    case nested(TabItem, groupID: UUID)
    /// Idle shells of a project folded into one row; `expanded` lists them below it.
    case shells(groupID: UUID, tabs: [TabItem], expanded: Bool)
    /// Projects with nothing running folded into one row at the bottom.
    case projects(groups: [TabGroup], expanded: Bool)
    /// The line between a project's sessions that run and the others, which are given.
    case resting(groupID: UUID, tabs: [TabItem])

    var id: UUID {
        switch self {
        case .group(let g): return g.id
        case .tab(let t, _), .nested(let t, _): return t.id
        // Derived from the project's id, so it never collides with a session's.
        case .shells(let g, _, _), .resting(let g, _):
            var bytes = g.uuid
            if case .shells = self { bytes.15 ^= 0xFF } else { bytes.14 ^= 0xFF }
            return UUID(uuid: bytes)
        case .projects:
            return UUID(uuidString: "00000000-0000-0000-0000-00000000bead")!
        }
    }
}

struct Sidebar: View {
    @EnvironmentObject var store: Store
    let theme: Theme
    /// Projects whose idle shells are listed instead of stacked.
    @State private var expandedShells: Set<UUID> = []
    /// Idle projects listed instead of stacked.
    @State private var expandedProjects = false
    /// "rail": projects on a narrow strip of initials, with one project's sessions listed beside
    /// it. "list": every project and its sessions in one list.
    @AppStorage(Prefs.sidebarLayout) private var layout = "rail"
    /// Which project the list shows and whether the strip is open; shared with the strip's
    /// other place, at the window's edge when this list is closed.
    @ObservedObject private var railState = RailState.shared
    @ObservedObject private var workspace = WorkspaceSettings.shared
    @ObservedObject private var programs = ShellPrograms.shared
    @AppStorage("railShowNames") private var projectNames = false

    private var rail: Bool { layout == "rail" }

    /// The shown project's rows with its header first, as `moveRows` expects; the list leaves the header out.
    private var railRows: [SidebarRow] {
        guard var group = store.selectedGroup else { return [] }
        let layout = workspace.layout
        if layout.collapsed.contains("Sessions") { return [] }
        group.tabs.removeAll { layout.archived.contains($0.id) || layout.pinned.contains($0.id) }
        group.isCollapsed = false
        return groupRows(group)
    }

    /// Pinned projects first, then the active projects in the order they were activated, latest first (a
    /// project moves to the top when an agent starts in it or returns after an hour, and stays put
    /// while it is prompted; drags and Move Up/Down hold), then the idle ones; two or more idle projects fold into one row at the bottom. Within a project, two or more idle shells fold into one
    /// row, so agents stay in view. The flat list lets native drag reorder and move sessions.
    private var rows: [SidebarRow] {
        let (active, idle) = store.listProjects
        var rows = active.flatMap(groupRows)
        if idle.count >= 2 {
            // Clicking never reorders: a selected session inside the stack opens the stack instead. So
            // does the project on show without one, as after its last session closed.
            let holdsSelection = idle.contains { $0.id == store.selectedGroup?.id }
            let expanded = expandedProjects || holdsSelection
            rows.append(.projects(groups: idle, expanded: expanded))
            if expanded { rows += idle.flatMap(groupRows) }
        } else {
            rows += idle.flatMap(groupRows)
        }
        return rows
    }

    private func groupRows(_ group: TabGroup) -> [SidebarRow] {
        guard !group.isCollapsed else { return [.group(group)] }
        // What runs is on top. Listed all together, the projects keep their own order.
        let tabs = rail ? store.runningFirst(group.tabs) : group.tabs
        let running = rail ? tabs.count(where: store.isRunning) : 0
        // Most recently used first, so the shell you'll want is at the top of the stack.
        let shells = tabs.filter { isIdleShell($0) }
            .sorted { (store.runtime[$0.id]?.lastActivity ?? .distantPast) > (store.runtime[$1.id]?.lastActivity ?? .distantPast) }
        let idle = shells.count >= (rail ? 5 : 2) ? shells : []
        let expanded = expandedShells.contains(group.id) || idle.contains { $0.id == store.selectedTabID }
        var rows: [SidebarRow] = [.group(group)]
        var stacked = false
        for (index, tab) in tabs.enumerated() {
            if index == running, running > 0 { rows.append(.resting(groupID: group.id, tabs: Array(tabs[running...]))) }
            if idle.contains(tab) {
                if !stacked {
                    rows.append(.shells(groupID: group.id, tabs: idle, expanded: expanded))
                    if expanded { rows += idle.map { .nested($0, groupID: group.id) } }
                    stacked = true
                }
            } else {
                rows.append(.tab(tab, groupID: group.id))
            }
        }
        return rows
    }

    /// A plain shell with nothing running in it. Selecting one keeps its stack open rather
    /// than pulling it out, so the list doesn't shuffle under the click.
    private func isIdleShell(_ tab: TabItem) -> Bool {
        guard store.provider(of: tab) == .shell else { return false }
        let rt = store.runtime[tab.id]
        return rt == nil || rt!.exited || !rt!.busy
    }

    var body: some View {
        // In the rail layout the list is one project's rows without its header; otherwise all of them.
        let all = rail ? railRows : rows
        let skipped = rail ? min(1, all.count) : 0
        let shown = Array(all.dropFirst(skipped))
        return VStack(spacing: 0) {
            HStack { Spacer(); SidebarControls() }
                .padding(.trailing, 13).workspaceHeader(WorkspaceStyle.navigation)
            HStack(spacing: 0) {
                if rail { Color.clear.frame(width: projectNames ? WorkspaceRail.namedWidth : WorkspaceStyle.railWidth) }
                listColumn(all: all, skipped: skipped, shown: shown)
                    .allowsHitTesting(!railState.open)
                    .environment(\.hoverBlocked, railState.open)
            }
            .overlay(alignment: .leading) {
                if rail {
                    ZStack(alignment: .leading) {
                        if railState.open { Color.black.opacity(0.001).onTapGesture { railState.open = false } }
                        WorkspaceRail()
                    }.frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
                }
            }
            WorkspaceFooter(theme: theme)
        }
        .background { WorkspaceStyle.navigation }
        .contextMenu {
            // Empty-space menu; rows and project headers override it with their own.
            Button("New Project…") { store.newGroup() }
            Button("New Remote Project…") { Sheets.shared.remoteProject = true }
            Button("Open Folder…") { store.openFolderPanel() }
            Button("Open Recent Conversation…") { Sheets.shared.recentSessions = true }
            Button("New Codex Session") { store.newTab(command: "codex") }
            Divider()
            Button("New Session") { store.newTab() }
            Button("New Shell") { store.newTab(command: "") }
        }
        .ignoresSafeArea(.container, edges: .top)
        .onDrop(of: [.fileURL], isTargeted: nil) { providers in
            for provider in providers {
                provider.loadDataRepresentation(forTypeIdentifier: UTType.fileURL.identifier) { data, _ in
                    guard let data, let url = URL(dataRepresentation: data, relativeTo: nil) else { return }
                    DispatchQueue.main.async { store.openFolder(url.path) }
                }
            }
            return true
        }
    }

    private func listColumn(all: [SidebarRow], skipped: Int, shown: [SidebarRow]) -> some View {
        let sessionInsets = rail ? ProjectSidebarLayout.insets() : nil
        // No selection binding: the system's selection is a solid bar. Rows select themselves
        // on a click and draw their own highlight.
        return List {
            // The strip has it otherwise.
            if !rail { HomeButton(named: true).listRowInsets(ProjectSidebarLayout.insets()).listRowSeparator(.hidden) }
            // Listed all together, every project has its own header.
            if rail || store.groups.isEmpty {
                WorkspaceNavigation(group: store.selectedGroup)
                    .listRowInsets(ProjectSidebarLayout.insets())
                    .listRowSeparator(.hidden)
            }
            ForEach(shown) { row in
                switch row {
                case .group(let group):
                    GroupHeader(group: group)
                        .listRowSeparator(.hidden)
                case .tab(let tab, let groupID):
                    SessionRow(tab: tab, groupID: groupID, rail: rail).listRowInsets(sessionInsets)
                case .nested(let tab, let groupID):
                    SessionRow(tab: tab, groupID: groupID, rail: rail, nested: true).listRowInsets(sessionInsets)
                case .shells(let groupID, let tabs, let expanded):
                    // It stays open around the selected session, and then there is nothing to fold.
                    let toggle = tabs.contains { $0.id == store.selectedTabID } ? nil : {
                        if expanded { expandedShells.remove(groupID) } else { expandedShells.insert(groupID) }
                    }
                    StackRow(title: "Idle shells", count: tabs.count, expanded: expanded, projectColumn: rail,
                             close: store.closingID == groupID ? { store.closeIdleShells(tabs) } : nil, toggle: toggle)
                    .listRowSeparator(.hidden)
                    .padding(.leading, rail ? ProjectSidebarLayout.padding : 4)
                    .listRowInsets(sessionInsets)
                    .help(tabs.map(\.name).joined(separator: ", "))
                    .contextMenu {
                        if let toggle { Button(expanded ? "Stack idle shells" : "Show idle shells", action: toggle) }
                        Button("Close idle shells") { store.closingID = groupID }
                    }
                case .resting:
                    Text("Not running").font(.system(size: 11)).foregroundStyle(WorkspaceStyle.faint)
                        .frame(height: 24, alignment: .bottom)
                        .padding(.leading, ProjectSidebarLayout.label)
                        .listRowInsets(sessionInsets).listRowSeparator(.hidden)
                        .accessibilityAddTraits(.isHeader)
                case .projects(let groups, let expanded):
                    let toggle = groups.contains { $0.id == store.selectedGroup?.id } ? nil : { expandedProjects.toggle() }
                    StackRow(title: "Idle projects", count: groups.count, expanded: expanded, toggle: toggle)
                        .listRowSeparator(.hidden)
                        .padding(.top, 6)
                        .help(groups.map(\.name).joined(separator: ", "))
                        .contextMenu {
                            if let toggle { Button(expanded ? "Stack idle projects" : "Show idle projects", action: toggle) }
                        }
                }
            }
            .onMove { from, to in store.moveRows(all, from: IndexSet(from.map { $0 + skipped }), to: to + skipped) }
            if rail, let group = store.selectedGroup {
                WorkspaceSessionLinks(group: group, archive: true)
                    .listRowInsets(ProjectSidebarLayout.insets())
                    .listRowSeparator(.hidden)
            }
        }
        .listStyle(.plain)
        .environment(\.defaultMinListRowHeight, 32)
        .scrollContentBackground(.hidden)
        .background(WorkspaceStyle.navigation)
        // What the sessions on show are at. In a window nobody sees there is nothing to follow.
        .task {
            while !Task.isCancelled {
                if NSApp.isActive || AppDelegate.mainWindow?.occlusionState.contains(.visible) == true {
                    HomeFeed.shared.follow(in: store, only: rail ? Set((store.selectedGroup?.tabs ?? []).map(\.id)) : nil)
                    ShellPrograms.shared.look(in: store)
                }
                try? await Task.sleep(for: .seconds(NSApp.isActive ? 2 : 5))
            }
        }
    }
}

/// A session wherever the list has it: among the others, in their stack, pinned or archived.
struct SessionRow: View {
    @EnvironmentObject private var store: Store
    let tab: TabItem
    let groupID: UUID
    var rail = true
    /// Listed under a stack, with a line down from it.
    var nested = false

    var body: some View {
        SoftRow(selected: store.selectedTabID == tab.id) { store.selectedTabID = tab.id } content: {
            TabRow(tab: tab, projectColumn: rail)
                .padding(.leading, !nested ? ProjectSidebarLayout.padding : rail ? ProjectSidebarLayout.label : 20)
                .overlay(alignment: .leading) {
                    if nested {
                        Rectangle().fill(.primary.opacity(0.12)).frame(width: 1)
                            .padding(.leading, rail ? ProjectSidebarLayout.padding + ProjectSidebarLayout.icon / 2 : 12)
                    }
                }
        }
        .contextMenu { TabMenu(tab: tab, groupID: groupID) }
        // Dragged onto a terminal's edge, the session is shown there in a pane, and onto a project
        // of the strip it moves there. (itemProvider keeps the List's own drag, so reordering and
        // clicks still work.)
        .itemProvider { NSItemProvider(object: tab.id.uuidString as NSString) }
    }
}

/// A folded group of idle things, "Idle shells" or "Idle projects", with the count in a badge
/// and a chevron. Clicking lists them below; clicking again restacks.
struct StackRow: View {
    let title: String
    let count: Int
    let expanded: Bool
    var projectColumn = false
    /// Closes them all. Set while the row asks whether to.
    var close: (() -> Void)?
    /// nil while the stack can't be folded: no chevron then.
    let toggle: (() -> Void)?

    var body: some View {
        HStack(spacing: projectColumn ? ProjectSidebarLayout.gap : 8) {
            Image(systemName: expanded ? "chevron.down" : "chevron.right")
                .font(.system(size: 9, weight: .bold))
                .foregroundStyle(.tertiary)
                .opacity(toggle == nil ? 0 : 1)
                .frame(width: projectColumn ? ProjectSidebarLayout.icon : 8)
                .accessibilityHidden(true)
            let counted = "\(count) \(title.lowercased())"
            let name = Text(close == nil ? title : counted).foregroundStyle(.secondary).lineLimit(1)
            if let toggle { name.rowName(action: toggle).accessibilityValue(expanded ? "Open" : "Closed") } else { name }
            Spacer(minLength: 4)
            if let close { CloseQuestion(name: counted, close: close) } else { CountBadge(count: count) }
        }
        .font(.system(size: 12))
        .frame(height: 22)
        .padding(.vertical, 1)
        .contentShape(Rectangle())
        .onTapGesture { toggle?() }
    }
}

/// Transcript modification dates per session, looked up at most every few minutes: the sidebar
/// asks on every redraw.
@MainActor
final class TranscriptDates {
    static let shared = TranscriptDates()
    private var cache: [UUID: (checked: Date, date: Date?)] = [:]

    func date(for tab: TabItem) -> Date? {
        if let hit = cache[tab.id], Date().timeIntervalSince(hit.checked) < 300 { return hit.date }
        let url = Store.claudeTranscriptURL(tab.claudeSessionID.uuidString.lowercased(), config: tab.claudeConfig)
        let date = url.flatMap { try? $0.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate }
        cache[tab.id] = (Date(), date)
        return date
    }
}

/// What a session is up to, at the start of its row.
struct SessionMark: View {
    @EnvironmentObject private var store: Store
    let tab: TabItem
    let runtime: TabRuntime

    var body: some View {
        let quiet = tab.color.color ?? WorkspaceStyle.muted
        let (symbol, color, name): (String, Color, String) = switch runtime.shownState {
        case .error: ("exclamationmark.triangle", Palette.error, "Error")
        case _ where runtime.needsDecision: ("exclamationmark.circle", Palette.needs, "Needs you")
        case .working: ("waveform", Palette.working, "Working")
        case .done: runtime.hasNews ? ("checkmark.circle.fill", Palette.done, "Done, not seen yet") : ("checkmark.circle", quiet, "Done")
        case _ where runtime.hasNews: ("bell", Palette.done, "Something new")
        // Nothing has run yet, or it was stopped: no reason for a check mark.
        default: store.transcriptProvider(of: tab).isAgent ? ("circle", quiet, "Not running") : ("terminal", quiet, "Terminal")
        }
        Image(systemName: symbol).font(.system(size: 12)).foregroundStyle(color).accessibilityLabel(name)
    }
}

struct TabRow: View {
    @EnvironmentObject var store: Store
    @ObservedObject private var monitor = BackgroundAgents.shared
    @ObservedObject private var pulls = PullRequestMonitor.shared
    @ObservedObject private var diffStats = DiffStatMonitor.shared
    @ObservedObject private var programs = ShellPrograms.shared
    let tab: TabItem
    var projectColumn = false
    @State private var pointerOver = false
    @Environment(\.hoverBlocked) private var hoverBlocked
    /// Under the pointer, and nothing lying over the row.
    private var hovering: Bool { pointerOver && !hoverBlocked }
    @AppStorage(Prefs.showFolderPath) private var showFolderPath = true
    @AppStorage(Prefs.sidebarDensity) private var density = "compact"
    private var compact: Bool { density == "compact" }

    private var selected: Bool { store.selectedTabID == tab.id }

    /// Its subagents at work, as a number: the selected session lists them instead.
    private var agents: Int {
        selected ? 0 : monitor.list(tab.id, store.transcriptProvider(of: tab)).count { !$0.finished }
    }

    var body: some View { WithRuntime(tab.id) { _ in WithGlance(tab.id) { sessionBody($0) } } }

    /// Drawn again whenever this session's live state changes; see `WithRuntime`.
    @ViewBuilder private func sessionBody(_ glance: SessionGlance?) -> some View {
        let rt = store.runtime[tab.id] ?? TabRuntime()
        let closing = store.closingID == tab.id
        let agents = agents, agentCount = agents > 0 ? "\(agents) agent\(agents == 1 ? "" : "s")" : nil
        let line = SessionLine(rt, glance: glance, question: rt.needsDecision ? store.question(of: tab.id) : nil, agents: agents,
                               program: programs.words[tab.id], starting: !rt.exited && store.isStarting(tab.id))
        VStack(alignment: .leading, spacing: 1) {
        // Top-aligned so the dot stays beside the name when a second line or a button follows.
        HStack(alignment: .top, spacing: projectColumn ? 0 : 8) {
            // The status dot turns into a close button on hover, as in Safari's tabs.
            ZStack {
                if hovering, !closing {
                    Button { store.requestClose(tab.id) } label: {
                        Image(systemName: "xmark").font(.system(size: 9, weight: .bold)).foregroundStyle(.secondary)
                    }
                    .buttonStyle(IconButtonStyle(size: 16))
                    .named("Close session")
                } else {
                    SessionMark(tab: tab, runtime: rt)
                }
            }
            .frame(width: projectColumn ? ProjectSidebarLayout.icon : 10, height: 18)
            .padding(.trailing, projectColumn ? ProjectSidebarLayout.gap : 0)
            VStack(alignment: .leading, spacing: 1) {
                if store.renamingID == tab.id {
                    RenameField(id: tab.id, initial: tab.name).frame(minHeight: 18)
                } else {
                    HStack(spacing: 5) {
                        Text(tab.name).lineLimit(1).frame(minHeight: 18)
                            .foregroundStyle(rt.hasNews ? WorkspaceStyle.ink : WorkspaceStyle.text)
                            .fontWeight(rt.hasNews ? .semibold : selected ? .medium : .regular)
                            .rowName(selected: selected) { store.selectedTabID = tab.id }
                        if store.layout(near: tab.id)?.contains(tab.id) == true {
                            // On the project's canvas.
                            Image(systemName: "square.grid.2x2").imageScale(.small).foregroundStyle(.tertiary)
                                .help("Shown in a pane")
                        }
                    }
                }
                if rt.awaitsPermission {
                    PermissionElsewhere(tabID: tab.id, presentation: .sidebar) { if let line { SessionLineView(line: line) } }
                } else if let line {
                    SessionLineView(line: line)
                }
                if compact || closing || line != nil && tab.worktree == nil {
                    // At rest one line a session: the rest is in the tooltip.
                } else if let worktree = tab.worktree {
                    HStack(spacing: 3) {
                        Image(systemName: "arrow.triangle.branch").imageScale(.small)
                        Text(([worktree.branch, line == nil ? rt.statusLine(showFolder: false) : nil, line == nil ? agentCount : nil].compactMap { $0 })
                            .joined(separator: " · "))
                        if let stat = diffStats.stats[tab.id], !stat.isEmpty {
                            Stat(added: stat.added, removed: stat.removed).layoutPriority(1)
                        }
                        if let pr = pulls.requests[tab.id] {
                            PullRequestBadge(pr: pr).layoutPriority(1)
                        }
                    }
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                } else if let place = [rt.statusLine(showFolder: showFolderPath), agentCount].compactMap({ $0 }).joined(separator: " · ").nilIfEmpty {
                    Text(place)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
                if pulls.requests[tab.id]?.state == .merged {
                    Button("Delete Worktree") { store.cleanUpMergedWorktree(tab.id) }
                        .buttonStyle(.bordered)
                        .controlSize(.small)
                        .help("The pull request was merged. Close this session and delete its worktree and branch.")
                        .padding(.top, 3)
                }
            }
            Spacer(minLength: 4)
            if closing {
                // As tall as the name line, so the row doesn't move when it asks.
                CloseQuestion(name: tab.name) { store.closeTab(tab.id) }.frame(height: 18)
            }
            // Centred on the name line, like the status dot, whatever follows below the name.
            ZStack {
                if closing {
                    // Its own buttons are beside it.
                } else if hovering {
                    if rt.busy {
                        Button { store.stop(tab.id) } label: { Image(systemName: "stop.fill").font(.system(size: 9)) }
                            .buttonStyle(IconButtonStyle(size: 18))
                            .named("Interrupt (Ctrl-C)")
                    } else if !rt.agentConnected {
                        Button { store.start(tab.id) } label: { Image(systemName: "play.fill").font(.system(size: 9)) }
                            .buttonStyle(IconButtonStyle(size: 18))
                            .named("Start or continue this session")
                    }
                } else {
                    HStack(spacing: 5) {
                        if rt.hasActivity, !rt.needsAttention, !store.transcriptProvider(of: tab).isAgent {
                            Circle().fill(Palette.working).frame(width: 6, height: 6)
                        }
                        SessionAge(date: HomeFeed.shared.date(of: tab.id) ?? (glance == nil ? TranscriptDates.shared.date(for: tab) : nil))
                    }
                }
            }
            .frame(height: 18)
        }
        // Below the buttons, where there is room for all of it.
        Group {
            if selected { SessionAgents(tabID: tab.id, activeOnly: true).padding(.leading, 2).padding(.trailing, 4).padding(.vertical, 2) }
            if closing, let warning = store.closeWarning(tab.id) {
                Text(warning).font(.caption).foregroundStyle(Palette.needs).lineLimit(1).padding(.top, 2)
            }
        }
        .padding(.leading, projectColumn ? ProjectSidebarLayout.icon + ProjectSidebarLayout.gap : 18)
        }
        .padding(.trailing, projectColumn ? ProjectSidebarLayout.padding : 0)
        .buttonStyle(.plain)
        .opacity(rt.exited && !hovering && !closing ? 0.8 : 1)
        .padding(.vertical, !compact ? 3 : line == nil ? 0 : 2)
        .background(SessionRows.Marker(id: tab.id))
        .help(compact ? ([tab.worktree?.branch, rt.statusLine(showFolder: true), agentCount].compactMap { $0 }.joined(separator: " · ")) : "")
        .onHover { over in
            pointerOver = over
            if over, !hoverBlocked { store.refreshBusy(tab.id) }
        }
        .readsAhead(tab.id)
    }
}

struct GroupHeader: View {
    @EnvironmentObject var store: Store
    let group: TabGroup
    @State private var hovering = false

    var body: some View {
        HStack(spacing: 6) {
            if store.renamingID == group.id {
                RenameField(id: group.id, initial: group.name)
            } else {
                Text(group.name)
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(.primary.opacity(0.85))
                    .lineLimit(1)
                    .rowName { store.switchProject(group) }
                    .accessibilityValue(group.isCollapsed ? "Sessions hidden" : "")
                    .accessibilityAction(named: group.isCollapsed ? "Show sessions" : "Hide sessions", fold)
            }
            if group.pinned {
                Image(systemName: "pin.fill").font(.system(size: 9)).foregroundStyle(.tertiary).help("Pinned to the top")
            }
            if group.skipPermissions, group.provider == .claude {
                Image(systemName: "shield.slash.fill").font(.system(size: 9)).foregroundStyle(Palette.needs)
                    .help("New Claude Code sessions here skip permission prompts")
            }
            if let host = group.host, group.isRemote { MachineBadge(host: host) }
            Spacer()
            if !hovering { counts }
            // Show/hide chevron on hover, then the + at the trailing edge.
            if group.isCollapsed, !hovering {
                Image(systemName: "chevron.right").font(.system(size: 9, weight: .bold)).imageScale(.small).foregroundStyle(.tertiary).frame(width: 10)
            }
            if hovering {
                Button(action: fold) {
                    Image(systemName: "chevron.right")
                        .font(.system(size: 9, weight: .bold))
                        .rotationEffect(.degrees(group.isCollapsed ? 0 : 90))
                }
                .named(group.isCollapsed ? "Show sessions" : "Hide sessions")
                Button { store.newTab(in: group.id) } label: { Image(systemName: "plus").font(.system(size: 9, weight: .semibold)) }
                    .named("New session in \(group.name)")
            }
        }
        .buttonStyle(IconButtonStyle(size: 18))
        .foregroundStyle(.secondary)
        .frame(height: 20)
        .padding(.top, 6)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(SessionRows.Marker(id: group.id))
        .contentShape(Rectangle())
        // A double click folds the project, as on a Finder sidebar's section.
        .onTapGesture(count: 2, perform: fold)
        .onTapGesture {
            if store.renamingID != group.id { store.switchProject(group) }
        }
        .onHover { hovering = $0 }
        .contextMenu { GroupMenu(group: group) }
    }

    private func fold() { store.updateGroup(group.id) { $0.isCollapsed.toggle() } }
}

extension GroupHeader {
    /// How many of the project's sessions are working and how many wait for you, so a glance at
    /// the header is enough; a folded project also says how many sessions it holds.
    @ViewBuilder fileprivate var counts: some View {
        let now = SessionCounts(group.tabs.compactMap { store.runtime[$0.id] })
        HStack(spacing: 7) {
            if now.waiting > 0 { count(now.waiting, Palette.needs).help("\(now.waiting) waiting for you") }
            if now.failed > 0 { count(now.failed, Palette.error).help("\(now.failed) stopped with an error") }
            if now.working > 0 { count(now.working, Palette.working).help("\(now.working) working") }
            if now.news > 0 { count(now.news, Palette.done).help("\(now.news) with something new") }
            if group.isCollapsed, now.first == nil, !group.tabs.isEmpty {
                Text("\(group.tabs.count)").font(.system(size: 10, weight: .medium).monospacedDigit()).foregroundStyle(.secondary)
                    .help("\(group.tabs.count) session\(group.tabs.count == 1 ? "" : "s")")
            }
        }
    }

    private func count(_ number: Int, _ color: Color) -> some View {
        HStack(spacing: 3) {
            Circle().fill(color).frame(width: 6, height: 6)
            Text("\(number)").font(.system(size: 10, weight: .semibold).monospacedDigit()).foregroundStyle(.secondary)
        }
    }
}

/// Inline rename editor; commits on Enter or focus loss, cancels on Escape.
struct RenameField: View {
    @EnvironmentObject var store: Store
    /// The session or project it names.
    let id: UUID
    let initial: String
    @State private var draft = ""
    @State private var finished = false
    @FocusState private var focused: Bool

    var body: some View {
        TextField("Name", text: $draft)
            .textFieldStyle(.plain)
            .focused($focused)
            .onAppear { draft = initial }
            .takesKeyboard($focused)
            .onSubmit { finish(save: true) }
            .onExitCommand { finish(save: false) }
            .onChange(of: focused) { _, isFocused in
                if !isFocused { finish(save: true) }
            }
            // The list was closed or its row folded away: the field must not come back later by itself.
            .onDisappear { finish(save: true) }
    }

    private func finish(save: Bool) {
        guard !finished else { return }
        finished = true
        if save { store.rename(id, to: draft) }
        if store.renamingID == id { store.renamingID = nil }
    }
}

struct TabMenu: View {
    @EnvironmentObject var store: Store
    @ObservedObject private var pulls = PullRequestMonitor.shared
    let tab: TabItem
    let groupID: UUID

    var body: some View {
        SessionOrganization(tab: tab)
        Button("Rename") { store.startRenaming(tab.id) }
        Button("Edit Session…") { Sheets.shared.editingTabID = tab.id }
        if store.splitIDs.contains(tab.id) {
            Button("Remove from Panes") { store.removeFromSplit(tab.id) }
        } else if let selected = store.selectedTabID, selected != tab.id, store.group(containing: selected)?.id == groupID {
            // Panes hold one project.
            Menu("Show in Panes") {
                Button("Right of \(store.tab(selected)?.name ?? "current")") { store.splitPane(selected, with: tab.id, axis: .horizontal) }
                Button("Below \(store.tab(selected)?.name ?? "current")") { store.splitPane(selected, with: tab.id, axis: .vertical) }
            }
        }
        if !store.splitIDs.contains(tab.id) {
            // The way into panes from a single session: a shell beside or below it.
            Button("New Shell to the Right") { store.selectedTabID = tab.id; store.splitWithShell(tab.id, axis: .horizontal) }
            Button("New Shell Below") { store.selectedTabID = tab.id; store.splitWithShell(tab.id, axis: .vertical) }
        }
        Menu("Color") {
            ForEach(TabColor.allCases) { color in
                Button(color.label) { store.updateTab(tab.id) { $0.color = color } }
            }
        }
        let targets = store.projectsToMove(from: groupID)
        if !targets.isEmpty {
            Menu("Move to") {
                ForEach(targets) { group in
                    Button(group.name) { store.moveTab(tab.id, toGroup: group.id) }
                }
            }
        }
        if let worktree = tab.worktree {
            Divider()
            if let pr = pulls.requests[tab.id], pr.state == .open {
                Button("Open Pull Request #\(pr.number)") { NSWorkspace.shared.open(pr.url) }
                if pr.checksResult == .failed {
                    Button("Send Failing Checks to Session") { store.sendFailingChecks(tab.id) }
                }
                if pr.conflicts == true {
                    Button("Ask Session to Resolve Conflicts") { store.sendConflicts(tab.id) }
                }
            } else if let pr = pulls.requests[tab.id], pr.state == .merged {
                Button("Delete Merged Worktree…") { store.cleanUpMergedWorktree(tab.id) }
                    .help("#\(pr.number) was merged")
            } else {
                Button("Create Pull Request…") { store.createPullRequest(tab.id) }
            }
            Button("Merge into \(worktree.base)") { store.mergeWorktree(tab.id) }
            Button("Open Worktree in Finder") {
                if let dir = store.directory(of: tab) { NSWorkspace.shared.open(URL(fileURLWithPath: dir)) }
            }
        }
        Divider()
        Button("Interrupt (Ctrl-C)") { store.stop(tab.id) }
        Button("Restart Session") { if store.confirmsStop(tab.id, "Restart") { store.restart(tab.id) } }
        Button("Kill Session") { if store.confirmsStop(tab.id, "Kill") { store.kill(tab.id) } }
        Button("Close Session", role: .destructive) { store.requestClose(tab.id) }
    }
}

struct GroupMenu: View {
    @EnvironmentObject var store: Store
    @AppStorage(Prefs.sidebarLayout) private var layout = "rail"
    let group: TabGroup

    var body: some View {
        let strip = layout == "rail"
        let movable = strip ? store.stripSection(of: group) : store.groups
        Button("New Session") { store.newTab(in: group.id) }
        if !group.isRemote { Button("New Session in Worktree…") { Sheets.shared.newWorktreeGroupID = group.id } }
        Button("New Shell") { store.newTab(in: group.id, command: "") }
        Divider()
        Button("Rename") { store.startRenaming(group.id) }
        Button("Edit Project…") { Sheets.shared.editingGroupID = group.id }
        Divider()
        if group.pinned {
            Button("Unpin") { store.pin(group.id, false) }
        } else {
            Button("Pin to Top") { store.pin(group.id, true) }
        }
        Button("Move Up") { store.moveGroup(group.id, by: -1) }
            .disabled(movable.first?.id == group.id)
        Button("Move Down") { store.moveGroup(group.id, by: 1) }
            .disabled(movable.last?.id == group.id)
        if group.pinned {
            // Pinned projects never fold into the idle stack.
        } else if strip ? !store.isAtWork(group) : group.forcedIdle {
            Button("Move to Active") { store.wake(group.id) }
        } else {
            Button("Move to Idle") { store.updateGroup(group.id) { $0.forcedIdle = true } }
        }
        Divider()
        Button("Delete Project…", role: .destructive) { store.deleteGroup(group.id) }
    }
}

extension String {
    var nilIfEmpty: String? { isEmpty ? nil : self }
}
