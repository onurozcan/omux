import SwiftUI

enum PanelTab: String, CaseIterable, Codable {
    case files, changes, browser, agents, notes

    /// Notes use the workspace inspector.
    static var offersNotes: Bool { Persistence.workspaceEnabled }
}

/// The agents still at work in a session. A view of its own, so the agent monitors redraw this
/// number and not the whole panel.
struct RunningAgentsBadge: View {
    @EnvironmentObject private var store: Store
    @ObservedObject private var agents = BackgroundAgents.shared
    let tabID: UUID

    var body: some View {
        let running = agents.forSession(tabID, in: store).filter { !$0.finished }.count
        if running > 0 { CountBadge(count: running, strong: true) }
    }
}

/// The Agents tab: the session's subagents, and the transcript of the one picked.
struct AgentsPanel: View {
    @EnvironmentObject var store: Store
    @ObservedObject private var agents = BackgroundAgents.shared
    let tabID: UUID

    var body: some View {
        let provider = store.tab(tabID).map(store.transcriptProvider(of:))
        if provider == .claude, let agent = store.openAgent, agent.tabID == tabID {
            AgentTranscriptView(ref: agent).id(agent.agentID)
        } else if provider == .codex, let ref = store.openCodexAgent, ref.tabID == tabID {
            CodexAgentTranscriptView(ref: ref).id(ref.agent.id)
        } else if provider == .gemini, let ref = store.openGeminiAgent, ref.tabID == tabID,
                  let model = TranscriptModels.shared.existing(tabID) {
            GeminiAgentDetail(model: model, id: ref.id).id(ref.id)
        } else if !agents.forSession(tabID, in: store).isEmpty {
            ScrollView {
                if provider == .claude {
                    AgentList(tabID: tabID, inPanel: true) {}
                } else {
                    SessionAgents(tabID: tabID).padding(12).frame(maxWidth: .infinity, alignment: .leading)
                }
            }
        } else {
            EmptyState(icon: "person.2", title: "No agents in this session", detail: "Delegated work and its available activity will appear here.")
        }
    }
}

/// Only a pending permission needs space above the inspector's content.
private struct InspectorPermissionBanner: View {
    let tabID: UUID

    var body: some View {
        WithRuntime(tabID) { runtime in
            if runtime.awaitsPermission {
                let summary = runtime.statusDetail ?? "Permission requested"
                HStack(spacing: 6) {
                    Image(systemName: "lock.shield").accessibilityHidden(true)
                    Text(summary).lineLimit(1).truncationMode(.middle).help(summary)
                    Spacer(minLength: 0)
                    PermissionButtons(tabID: tabID, presentation: .sidebar)
                }
                .font(.system(size: 11.5)).foregroundStyle(Palette.needs)
                .padding(.horizontal, 11).padding(.vertical, 5)
                .overlay(alignment: .bottom) { Hairline() }
            }
        }
    }
}

/// The right panel: Files, Changes, Browser and Agents for the selected session, and Notes for its project.
struct RightPanel: View {
    @EnvironmentObject var store: Store
    @ObservedObject private var changes = Changes.shared
    let root: URL
    /// The project `root` belongs to.
    let project: TabGroup?
    let theme: Theme
    @AppStorage(Prefs.panelTab) private var tab = PanelTab.files.rawValue
    @ObservedObject private var inspector = SessionInspector.shared

    private var current: PanelTab {
        if Persistence.workspaceEnabled { return inspector.layout.tab }
        let saved = PanelTab(rawValue: tab) ?? .files
        return saved == .notes && !PanelTab.offersNotes ? .files : saved
    }

    var body: some View {
        VStack(spacing: 0) {
            // The workspace keeps tab targets in fixed positions and names the active pane below.
            Group {
                if Persistence.workspaceEnabled {
                    inspectorTabs
                } else {
                    ViewThatFits(in: .horizontal) {
                        tabs(titles: true)
                        tabs(titles: false)
                        tabs(titles: false, bare: true)
                    }
                }
            }
            // The session header carried on across the panel: the same height, the same surface,
            // and tabs drawn as the header draws its sessions.
            .padding(.horizontal, 8)
            .frame(maxWidth: .infinity, alignment: .leading)
            .frame(height: Persistence.workspaceEnabled ? WorkspaceStyle.headerHeight : 28)
            .overlay(alignment: .bottom) { if Persistence.workspaceEnabled { WorkspaceStyle.hairline.frame(height: 1) } }
            .actsAsTitleBar()
            .zIndex(1)
            // A real gap rather than nothing: the split views below extend into any safe area
            // they touch, and the tab bar sits in the title bar's. The point keeps them apart.
            Color.clear.frame(height: 1)

            VStack(spacing: 0) {
            if Persistence.workspaceEnabled {
                HStack(spacing: 7) {
                    Text(current.rawValue.capitalized).font(.system(size: 13, weight: .semibold)).fixedSize()
                    if current == .changes, let turn = inspector.turn, turn.tabID == store.selectedTabID {
                        ViewThatFits(in: .horizontal) {
                            Text("This turn").font(.caption).foregroundStyle(.secondary).fixedSize()
                            Color.clear.frame(width: 0, height: 0)
                        }
                        Spacer(minLength: 0)
                        Button("All changes") { inspector.turn = nil }.controlSize(.small).fixedSize()
                            .help("Leave the recorded turn and show current Git changes")
                    } else {
                        Spacer(minLength: 0)
                    }
                    Button { inspector.expanded.toggle() } label: {
                        Image(systemName: inspector.expanded ? "arrow.down.right.and.arrow.up.left" : "arrow.up.left.and.arrow.down.right")
                    }
                    .buttonStyle(IconButtonStyle(size: 21))
                    .help(inspector.expanded ? "Restore inspector width" : "Expand inspector")
                }
                .padding(.horizontal, 11)
                .frame(height: 34)
                .overlay(alignment: .bottom) { Hairline() }
                if let id = store.selectedTabID {
                    InspectorPermissionBanner(tabID: id).id(id)
                }
            }

            Group {
            if let group = project, group.isRemote, let host = group.host, current == .files {
                // The folder is on another machine: listed there, and files copied here to be shown.
                let folder = store.selectedTab?.directory ?? group.directory ?? "~"
                RemoteFilePanel(host: host, folder: folder, theme: theme).id(host + "\n" + folder)
            } else {
            ZStack {
                // Files stays alive so its preview and scroll position survive tab switches.
                FilePanel(root: root, theme: theme, visible: current == .files)
                    .opacity(current == .files ? 1 : 0)
                    .allowsHitTesting(current == .files)
                    .accessibilityHidden(current != .files)
                if current == .changes {
                    if Persistence.workspaceEnabled, let turn = inspector.turn, turn.tabID == store.selectedTabID {
                        TurnChangesPanel(turn: turn, theme: theme).id(turn.id)
                    } else {
                        ChangesPanel(theme: theme)
                    }
                }
                if current == .agents {
                    if let id = store.selectedTabID {
                        AgentsPanel(tabID: id).background((Persistence.workspaceEnabled ? WorkspaceStyle.paper : Color(nsColor: theme.background)))
                    } else {
                        EmptyState(title: "No session")
                    }
                }
                if current == .browser {
                    if let id = store.selectedTabID {
                        BrowserPanel(session: store.browser(for: id), theme: theme).id(id)
                    } else {
                        EmptyState(title: "No session")
                    }
                }
                if current == .notes {
                    ProjectNotesTab(theme: theme)
                }
            }
            }
            }
            }
            // One surface for every tab, the session's own.
            .background((Persistence.workspaceEnabled ? WorkspaceStyle.paper : Color(nsColor: theme.background)))
            .sessionSurface()
        }

    }

    private var inspectorTabs: some View {
        HStack(spacing: 3) {
            ForEach(Array(PanelTab.allCases.enumerated()), id: \.element) { index, item in
                let selected = item == current
                Button {
                    if selected && item == .changes { inspector.turn = nil }
                    inspector.show(item)
                } label: {
                    Image(systemName: ["folder", "plusminus", "globe", "person.2", "note.text"][index])
                        .font(.system(size: 12, weight: selected ? .semibold : .regular))
                        .frame(maxWidth: .infinity)
                        .frame(height: 23)
                        .foregroundStyle(selected ? Color.primary : Color.secondary)
                        .background(.primary.opacity(selected ? 0.13 : 0), in: RoundedRectangle(cornerRadius: 7))
                        .overlay(alignment: .topTrailing) {
                            if item == .changes, changes.tabID == store.selectedTabID, !changes.files.isEmpty {
                                CountBadge(count: changes.files.count, strong: true).scaleEffect(0.8, anchor: .topTrailing)
                            } else if item == .agents, let id = store.selectedTabID {
                                RunningAgentsBadge(tabID: id).scaleEffect(0.8, anchor: .topTrailing)
                            }
                        }
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel(item.rawValue.capitalized)
                .accessibilityAddTraits(selected ? .isSelected : [])
                .help("\(item.rawValue.capitalized) (⌥⌘\(index + 1))")
            }
        }
    }

    private func tabs(titles: Bool, bare: Bool = false) -> some View {
        HStack(spacing: 2) {
            button(.files, "Files", "folder", shortcut: "1", titled: titles, bare: bare)
            button(.changes, "Changes", "plusminus", shortcut: "2",
                   badge: changes.tabID == store.selectedTabID ? changes.files.count : 0, titled: titles, bare: bare)
            button(.browser, "Browser", "globe", shortcut: "3", titled: titles, bare: bare)
            button(.agents, "Agents", "person.2", shortcut: "4", agentsOf: store.selectedTabID, titled: titles, bare: bare)
            if PanelTab.offersNotes {
                button(.notes, "Notes", "note.text", shortcut: "5", titled: titles, bare: bare)
            }
        }
    }

    private func button(_ value: PanelTab, _ title: String, _ icon: String, shortcut: String, badge: Int = 0, agentsOf: UUID? = nil, titled: Bool = true, bare: Bool = false) -> some View {
        let selected = current == value
        return Button { tab = value.rawValue } label: {
            HStack(spacing: 5) {
                Image(systemName: icon).imageScale(.small)
                if !bare, titled || selected { Text(title).fixedSize() }
                if badge > 0 { CountBadge(count: badge, strong: true) }
                if let agentsOf { RunningAgentsBadge(tabID: agentsOf) }
            }
            .font(.system(size: 11, weight: selected ? .semibold : .medium))
            .lineLimit(1)
            .fixedSize()
            .padding(.horizontal, 9)
            .foregroundStyle(selected ? .primary : .secondary)
            .frame(height: 22)
            .background(selected ? Color.primary.opacity(0.13) : .clear, in: Capsule())
            .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .help("\(title) (⌥⌘\(shortcut))")
    }
}
