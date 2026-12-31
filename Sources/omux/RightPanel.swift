import SwiftUI

enum PanelTab: String, CaseIterable, Codable {
    case files, changes, browser, agents, notes, messages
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
    let theme: Theme

    var body: some View {
        let provider = store.tab(tabID).map(store.transcriptProvider(of:))
        if provider == .claude, let agent = store.openAgent, agent.tabID == tabID {
            AgentTranscriptView(ref: agent).id(agent.agentID)
        } else if provider == .codex, let ref = store.openCodexAgent, ref.tabID == tabID {
            CodexAgentTranscriptView(ref: ref, theme: theme).id(ref.agent.id)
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
            EmptyState(icon: "person.2", title: "No agents in this session", detail: "When this session starts agents, you can follow them here.")
        }
    }
}

/// The right panel: Files, Changes, Browser, Agents and Messages for the selected session, and Notes for its project.
struct RightPanel: View {
    @EnvironmentObject var store: Store
    @ObservedObject private var changes = Changes.shared
    /// The panel runs on under the gutter that resizes it, up to the session's edge, so its
    /// lines meet the session's. Web pages stay out of it: they set the pointer.
    static let gutter = PanelHandle.gap

    let root: URL
    /// The project `root` belongs to.
    let project: TabGroup?
    let theme: Theme
    @ObservedObject private var inspector = SessionInspector.shared
    @ObservedObject private var commits = CommitDesk.shared

    private var current: PanelTab { inspector.layout.tab }

    var body: some View {
        VStack(spacing: 0) {
            // The session header carried on across the panel: the same height, the same surface,
            // and tabs drawn as the header draws its sessions.
            tabs
                .padding(.horizontal, 8)
                .frame(maxWidth: .infinity, alignment: .leading)
                .frame(height: WorkspaceStyle.headerHeight)
                .overlay(alignment: .bottom) { WorkspaceStyle.hairline.frame(height: 1) }
                .actsAsTitleBar()
                .zIndex(1)
            // A real gap rather than nothing: the split views below extend into any safe area
            // they touch, and the tab bar sits in the title bar's. The point keeps them apart.
            Color.clear.frame(height: 1)

            VStack(spacing: 0) {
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
                            if let id = store.selectedTabID, let draft = commits.drafts[id], draft.step.commit == nil || !SessionViewMode.showsTranscript(id, store: store) {
                                CommitPreview(draft: draft, theme: theme, holdsCard: !SessionViewMode.showsTranscript(id, store: store)).id(draft.id)
                            } else if let turn = inspector.turn, turn.tabID == store.selectedTabID {
                                TurnChangesPanel(turn: turn, theme: theme).id(turn.id)
                            } else {
                                ChangesPanel(theme: theme)
                            }
                        }
                        if current == .agents {
                            if let id = store.selectedTabID {
                                AgentsPanel(tabID: id, theme: theme).background(theme.surface)
                            } else {
                                EmptyState(icon: "person.2", title: "No session", detail: "Start a session in this project to see its agents.")
                            }
                        }
                        if current == .browser {
                            if let id = store.selectedTabID {
                                BrowserPanel(session: store.browser(for: id), theme: theme).id(id)
                            } else {
                                EmptyState(icon: "globe", title: "No session", detail: "Start a session in this project to open pages here.")
                            }
                        }
                        if current == .notes { ProjectNotesTab(theme: theme) }
                        if current == .messages {
                            if let id = store.selectedTabID {
                                MessagesPanel(tabID: id).id(id)
                            } else {
                                EmptyState(icon: "text.bubble", title: "No session", detail: "Start a session in this project to find your messages here.")
                            }
                        }
                    }
                }
            }
            // One surface for every tab, the session's own.
            .background(theme.surface)
        }
        // The edge between the session and the panel, as the sidebar has one.
        .overlay(alignment: .leading) { WorkspaceStyle.hairline.frame(width: 1).allowsHitTesting(false) }
    }

    /// Tab targets keep their places, whatever the panel's width.
    private var tabs: some View {
        HStack(spacing: 3) {
            ForEach(Array(PanelTab.allCases.enumerated()), id: \.element) { index, item in
                let selected = item == current
                Button {
                    if selected && item == .changes { inspector.turn = nil }
                    inspector.show(item)
                } label: {
                    Image(systemName: ["folder", "plusminus", "globe", "person.2", "note.text", "text.bubble"][index])
                        .font(.system(size: 12, weight: selected ? .semibold : .regular))
                        // Beside the icon, however wide the panel makes the tab.
                        .overlay(alignment: .topTrailing) {
                            Group {
                                if item == .changes, changes.tabID == store.selectedTabID, !changes.files.isEmpty {
                                    CountBadge(count: changes.files.count, strong: true)
                                } else if item == .agents, let id = store.selectedTabID {
                                    RunningAgentsBadge(tabID: id)
                                }
                            }
                            .fixedSize().scaleEffect(0.8, anchor: .bottomLeading)
                            .alignmentGuide(.trailing) { $0[.leading] + 3 }
                            .alignmentGuide(.top) { $0[.bottom] - 7 }
                        }
                        .frame(maxWidth: .infinity)
                        .frame(height: 23)
                        .foregroundStyle(selected ? Color.primary : Color.secondary)
                        .background(.primary.opacity(selected ? 0.13 : 0), in: RoundedRectangle(cornerRadius: 8))
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel(item.rawValue.capitalized)
                .accessibilityAddTraits(selected ? .isSelected : [])
                .help("\(item.rawValue.capitalized) (⌥⌘\(index + 1))")
            }
            Button { inspector.expanded.toggle() } label: {
                Image(systemName: inspector.expanded ? "arrow.down.right.and.arrow.up.left" : "arrow.up.left.and.arrow.down.right")
                    .font(.system(size: 11, weight: .medium))
            }
            .buttonStyle(IconButtonStyle(size: 23))
            .foregroundStyle(.secondary)
            .padding(.leading, 3)
            .help(inspector.expanded ? "Restore the panel's width" : "Widen the panel")
            .accessibilityLabel(inspector.expanded ? "Restore the panel's width" : "Widen the panel")
        }
    }
}
