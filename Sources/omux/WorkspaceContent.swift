import SwiftUI

struct WorkspaceHeader: View {
    @Binding var showSidebar: Bool
    @EnvironmentObject var store: Store
    @ObservedObject private var home = HomeState.shared
    @ObservedObject private var rail = RailState.shared

    var body: some View {
        let project = store.workspaceGroup
        HStack(spacing: 10) {
            if !showSidebar { SidebarControls().padding(.leading, 12) }
            ViewThatFits(in: .horizontal) {
                HStack(spacing: 10) {
                    if home.page == .hq {
                        Image(systemName: home.page.icon).foregroundStyle(WorkspaceStyle.accent)
                    } else if home.page == .workspace {
                        HStack(spacing: 7) {
                            WorkspaceMark().frame(width: 25, height: 25)
                            Text("omux").font(.system(size: 18, weight: .bold)).tracking(-0.78)
                        }
                    } else if !home.page.global, let project {
                        Button { store.browse(.overview, in: project) } label: {
                            HStack(spacing: 6) {
                                WorkspaceProjectIcon(group: project, size: 20)
                                Text(project.name).lineLimit(1)
                            }
                        }.buttonStyle(.plain).help("Project overview")
                    } else {
                        Button { store.browse(.workspace) } label: { Image(systemName: "arrow.left") }
                            .buttonStyle(IconButtonStyle()).help("Back to Workspace")
                    }
                    if home.page == .workspace || !home.page.global {
                        Image(systemName: "chevron.right").font(.system(size: 10)).foregroundStyle(WorkspaceStyle.faint)
                    }
                    Text(home.page.rawValue)
                }.fixedSize()
                HStack(spacing: 7) {
                    if home.page == .workspace { WorkspaceMark().frame(width: 22, height: 22) }
                    Text(home.page.rawValue)
                }
            }
            Spacer(minLength: 0)
            if home.page == .hq {
                HQControls()
            } else {
                if home.page == .workspace {
                    Button { store.browse(.agents) } label: {
                        Label("Agents", systemImage: WorkspacePage.agents.icon)
                    }.buttonStyle(.plain).help("All agents")
                    Button { home.editingLayout.toggle() } label: {
                        Image(systemName: home.editingLayout ? "checkmark.circle.fill" : "slider.horizontal.3")
                    }.buttonStyle(IconButtonStyle(size: 26)).foregroundStyle(WorkspaceStyle.muted)
                        .help(home.editingLayout ? "Finish customizing" : "Customize Home widgets")
                }
                Button { home.briefing.toggle() } label: {
                    ViewThatFits(in: .horizontal) {
                        HStack(spacing: 6) {
                            Image(systemName: "sparkles").foregroundStyle(WorkspaceStyle.accent)
                            Text("Catch me up").fontWeight(.regular).foregroundStyle(WorkspaceStyle.text)
                        }.fixedSize().padding(.horizontal, 5)
                        Image(systemName: "sparkles").foregroundStyle(WorkspaceStyle.accent)
                    }
                }.buttonStyle(.plain).help("Catch me up").popover(isPresented: $home.briefing) {
                    WorkspaceBrief(project: home.page.global ? nil : project)
                }
                Button {
                    if let project { store.newTab(in: project.id) } else { store.openFolderPanel() }
                } label: {
                    ViewThatFits(in: .horizontal) {
                        HStack(spacing: 7) {
                            Image(systemName: "plus").font(.system(size: 11))
                            Text(project == nil ? "Open folder" : "New session")
                        }.fixedSize()
                        Image(systemName: "plus")
                    }
                }.buttonStyle(WorkspaceButton()).help(project.map { "New session in " + $0.name } ?? "Open folder")
            }
        }.font(.system(size: 13, weight: .medium)).lineLimit(1).foregroundStyle(WorkspaceStyle.ink)
            .padding(.horizontal, 22).workspaceHeader()
    }
}

struct WorkspaceContent: View {
    @EnvironmentObject var store: Store
    @ObservedObject private var home = HomeState.shared
    @ObservedObject private var rail = RailState.shared
    let theme: Theme
    var body: some View {
        Group {
            switch home.page {
            case .workspace: HomeView(theme: theme)
            case .hq: HeadquartersView(theme: theme)
            case .inbox, .agents:
                ScrollView {
                    VStack(alignment: .leading, spacing: 18) {
                        Text(home.page.rawValue).font(.system(size: 25, weight: .semibold))
                        WorkspaceActivity(section: home.page, full: true)
                    }.padding(22).frame(maxWidth: 1060)
                }
            default:
                if let group = store.workspaceGroup {
                    projectPage(group).id(group.id)
                } else {
                    ContentUnavailableView {
                        Label("Open a project", systemImage: "folder")
                    } actions: { Button("Open folder…") { store.openFolderPanel() } }
                }
            }
        }.frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(WorkspaceStyle.background)
    }

    @ViewBuilder private func projectPage(_ group: TabGroup) -> some View {
        switch home.page {
        case .overview:
            GeometryReader { proxy in
                let inset = WorkspaceStyle.gutter(proxy.size.width)
                let width = max(230, min(WorkspaceStyle.maxWidth, proxy.size.width) - 2 * inset)
                ScrollView {
                    VStack(alignment: .leading, spacing: min(34, inset * 0.72)) {
                        WorkspaceHero(project: group, width: width, inset: inset)
                        WorkspaceActivity(section: .inbox, project: group)
                        WorkspaceActivity(section: .agents, project: group, full: true)
                        ProjectWorkflows(group: group, theme: theme, summary: true)
                    }.frame(width: width).padding(.bottom, 24).frame(maxWidth: .infinity)
                }
            }
        case .notes:
            NotesPanel(name: group.name, place: ProjectNotes.place(for: group), theme: theme,
                       target: nil, project: group).id(ProjectNotes.place(for: group).url)
        default:
            ProjectWorkflows(group: group, theme: theme)
        }
    }
}

private struct WorkspaceBrief: View {
    @EnvironmentObject var store: Store
    @ObservedObject private var hub = FlowHub.shared
    @ObservedObject private var home = HomeState.shared
    let project: TabGroup?

    var body: some View {
        let sessions = store.allTabs.filter { project == nil || $0.group.id == project?.id }
        let waiting = sessions.filter { store.runtime[$0.tab.id]?.needsDecision == true }
        let running = sessions.filter { store.runtime[$0.tab.id]?.statusState == .working }
        let tasks = hub.flows.filter { project == nil || $0.project == project?.id }.flatMap(\.steps)
        let review = tasks.filter { $0.phase.needsDecision }
        VStack(alignment: .leading, spacing: 11) {
            Label(project?.name ?? "Across all projects", systemImage: "sparkles").font(.headline)
            Text("\(running.count) sessions and \(tasks.filter { $0.phase == .running }.count) workflow tasks running.")
            if let first = waiting.first {
                Text("\(first.group.name) needs you in \(first.tab.name). " + (store.runtime[first.tab.id]?.statusLine(showFolder: false) ?? "Open the session to continue."))
                Button("Open session") { home.briefing = false; store.selectedTabID = first.tab.id }
            } else if let first = review.first {
                Text(first.name + " · " + first.phase.rawValue)
                Text(first.summary).lineLimit(5).foregroundStyle(.secondary)
            } else if let first = running.first {
                Text(first.tab.name + " · " + (store.runtime[first.tab.id]?.statusLine(showFolder: false) ?? "Working"))
            } else {
                Text("You're caught up. \(tasks.filter { $0.phase == .backlog }.count) tasks in Backlog.")
            }
            if !waiting.isEmpty || !review.isEmpty {
                Button("Open inbox · \(waiting.count + review.count)") { home.briefing = false; store.browse(.inbox) }
            }
            if let target = project ?? store.workspaceGroup, target.workflowRoot != nil {
                Hairline()
                Button("Prepare Codex briefing", systemImage: "sparkles") {
                    let updates = sessions.map { entry in
                        let line = store.runtime[entry.tab.id]?.statusLine(showFolder: false) ?? "Idle"
                        return "\(entry.group.name) / \(entry.tab.name) — \(line.prefix(260))"
                    } + tasks.suffix(20).map { "\($0.name) · \($0.phase.rawValue) · \($0.summary)" }
                    if let brief = WorkspacePlan.briefing(in: target, scope: project?.name ?? "All projects", updates: updates) {
                        home.briefing = false
                        store.presentPlan(brief, page: .board)
                        home.step = brief.steps.first?.id
                    }
                }
                Text("Review the status snapshot in \(target.name) before queuing it.").font(.caption).foregroundStyle(.secondary)
            }
        }.buttonStyle(PromptButtonStyle()).padding(18).frame(width: 330)
    }
}

struct WorkspaceActivity: View {
    @EnvironmentObject var store: Store
    @ObservedObject private var children = BackgroundAgents.shared
    @ObservedObject private var hub = FlowHub.shared
    let section: WorkspacePage
    var project: TabGroup?
    var full = false
    private var inbox: Bool { section == .inbox }

    private struct TaskRow: Identifiable {
        let flow: Flow
        let task: FlowStep
        var id: UUID { task.id }
    }

    var body: some View {
        let tabs = project.map { g in g.tabs.map { (tab: $0, group: g) } } ?? (inbox ? store.inboxTabs : store.allTabs)
        let entries = sessions(tabs)
        let jobs = hub.flows.filter { project == nil || $0.project == project?.id }.flatMap { f in
            f.steps.filter { inbox ? $0.phase.needsDecision : $0.locked }
                .map { TaskRow(flow: f, task: $0) }
        }
        let count = entries.count + jobs.count
        let limit = full ? count : 5
        VStack(alignment: .leading, spacing: 9) {
            HStack(spacing: 8) {
                Text(inbox ? "Needs you" : full ? "Sessions and tasks" : "Agent activity")
                    .font(.system(size: 18, weight: .semibold)).tracking(-0.5).foregroundStyle(WorkspaceStyle.ink)
                if !inbox && !full && count > 0 {
                    Circle().fill(WorkspaceStyle.mint).frame(width: 6, height: 6)
                    Text("Live").font(.caption).foregroundStyle(WorkspaceStyle.muted)
                } else {
                    let color = count > 0 && inbox ? WorkspaceStyle.amber : WorkspaceStyle.muted
                    Text("\(count)").font(.system(size: 11, weight: .semibold)).foregroundStyle(color)
                        .frame(minWidth: 18, minHeight: 18).background(color.opacity(0.15), in: RoundedRectangle(cornerRadius: 6))
                }
                Spacer(minLength: 0)
                if !full {
                    Button(inbox ? "Open inbox  →" : "All agents  →") { store.browse(section) }
                        .buttonStyle(.plain).foregroundStyle(WorkspaceStyle.muted).font(.system(size: 12.5))
                        .padding(.trailing, project == nil ? 30 : 0)
                }
            }.lineLimit(1).frame(height: 29)
            LazyVStack(spacing: 0) {
                ForEach(jobs.prefix(limit)) { row in
                    if row.id != jobs.first?.id { WorkspaceStyle.hairline.frame(height: 1) }
                    task(row)
                }
                ForEach(entries.prefix(max(0, limit - jobs.count)), id: \.tab.id) { entry in
                    if !jobs.isEmpty || entry.tab.id != entries.first?.tab.id { WorkspaceStyle.hairline.frame(height: 1) }
                    WorkspaceSession(tab: entry.tab, group: entry.group, inbox: inbox, inlineRequests: inbox && full)
                    if inbox, full { InboxRequest(tab: entry.tab) }
                    if !inbox {
                        SessionAgents(tabID: entry.tab.id, activeOnly: true)
                            .padding(.leading, 48).padding(.bottom, 10)
                    }
                }
                if count == 0 {
                    Label(inbox ? "All caught up" : "No active work", systemImage: inbox ? "checkmark.circle" : "waveform")
                        .font(.system(size: 13)).foregroundStyle(WorkspaceStyle.muted)
                        .padding(18).frame(maxWidth: .infinity, alignment: .leading)
                }
            }.background {
                if inbox || count == 0 { Color.clear.workspacePanel() }
            }
        }
    }

    private typealias Session = (tab: TabItem, group: TabGroup)
    private func sessions(_ tabs: [Session]) -> [Session] {
        if inbox { return tabs.filter { store.runtime[$0.tab.id]?.needsDecision == true } }
        var active = [Session](), idle = [Session]()
        for entry in tabs {
            let tab = entry.tab
            let provider = store.runtime[tab.id]?.provider.flatMap { $0.isAgent ? $0 : nil } ?? tab.resolvedProvider(in: entry.group)
            if store.runtime[tab.id]?.statusState == .working || children.list(tab.id, provider).contains(where: { !$0.finished }) {
                active.append(entry)
            } else if full && (project != nil || provider != .shell) { idle.append(entry) }
        }
        return active + idle
    }

    private func task(_ row: TaskRow) -> some View {
        let task = row.task
        let group = store.groups.first { $0.id == row.flow.project }
        let summary = task.summary
        return Button {
            store.openInboxTarget(.task(flow: row.flow.id, step: task.id))
        } label: {
            ActivityLabel(agent: task.agent, title: task.name, project: group?.name ?? row.flow.name,
                          detail: summary.isEmpty ? row.flow.name : summary, inbox: inbox) {
                if inbox { ReviewAction(title: task.phase == .failed ? "View error" : "Review result") }
                else { Text(task.phase.rawValue).foregroundStyle(WorkspaceStyle.mint).font(.caption) }
            }
        }.buttonStyle(.plain)
    }
}

private struct ReviewAction: View {
    let title: String
    var body: some View {
        ViewThatFits(in: .horizontal) {
            HStack(spacing: 8) {
                Text(title).font(.system(size: 12, weight: .medium))
                Image(systemName: "arrow.up.right").font(.system(size: 11))
            }.fixedSize().padding(.horizontal, 11).frame(height: 31)
                .background(WorkspaceStyle.well, in: RoundedRectangle(cornerRadius: 7))
                .overlay(RoundedRectangle(cornerRadius: 7).strokeBorder(WorkspaceStyle.stroke))
            Image(systemName: "chevron.right").font(.caption)
        }.foregroundStyle(WorkspaceStyle.ink)
    }
}

private struct ActivityLabel<Trailing: View>: View {
    let agent: FlowAgent?
    let title: String
    let project: String
    let detail: String
    let inbox: Bool
    @ViewBuilder var trailing: () -> Trailing

    var body: some View {
        HStack(spacing: 12) {
            WorkspaceEmblem(agent: agent, size: 36)
            if !inbox, let agent {
                ViewThatFits(in: .horizontal) {
                    Text(agent == .claude ? "Claude Code" : agent.rawValue)
                        .font(.system(size: 14, weight: .semibold)).frame(width: 132, alignment: .leading).fixedSize()
                    Color.clear.frame(width: 0)
                }
            }
            VStack(alignment: .leading, spacing: 5) {
                HStack(spacing: 7) {
                    Text(title).font(.system(size: inbox ? 15.5 : 14, weight: .semibold)).tracking(-0.25)
                    if inbox {
                        Text("·  " + project).font(.system(size: 12)).foregroundStyle(WorkspaceStyle.muted)
                    }
                }
                Text(inbox ? detail : project + " · " + detail)
                    .font(.system(size: inbox ? 13.5 : 12)).foregroundStyle(WorkspaceStyle.muted)
            }.frame(minWidth: 85, maxWidth: .infinity, alignment: .leading)
            trailing().layoutPriority(1)
        }.foregroundStyle(WorkspaceStyle.ink).lineLimit(1)
            .padding(.horizontal, inbox ? 16 : 2).frame(minHeight: inbox ? 80 : 68)
            .contentShape(Rectangle())
    }
}

private struct WorkspaceSession: View {
    @EnvironmentObject var store: Store
    let tab: TabItem
    let group: TabGroup
    let inbox: Bool
    let inlineRequests: Bool
    @State private var hovering = false
    var body: some View {
        WithRuntime(tab.id) { rt in
            let provider = rt.provider ?? tab.resolvedProvider(in: group)
            let agent: FlowAgent? = provider == .gemini ? .gemini : provider == .codex ? .codex : provider == .claude ? .claude : nil
            ActivityLabel(agent: agent, title: tab.name, project: group.name,
                          detail: rt.statusLine(showFolder: false) ?? "Idle", inbox: inbox) {
                if !inbox && rt.statusState == .working {
                    ActivityTrace(last: rt.lastActivity, color: agent == .claude ? WorkspaceStyle.coral : WorkspaceStyle.mint)
                }
                if let date = rt.lastActivity {
                    Text(date, style: .relative).font(.caption.monospacedDigit()).foregroundStyle(WorkspaceStyle.muted)
                }
                if inlineRequests, rt.awaitsPermission {
                    ReviewAction(title: tab.id == store.headquarters?.tab.id ? "Open HQ" : "Open session")
                } else if rt.awaitsPermission {
                    PermissionButtons(tabID: tab.id).controlSize(.small)
                } else if inbox {
                    ReviewAction(title: rt.statusState == .done ? "View reply" : rt.awaitsQuestion ? "Open session" : "View request")
                }
                else { Image(systemName: "chevron.right").font(.caption2).foregroundStyle(WorkspaceStyle.muted) }
            }
            .background(WorkspaceStyle.hover.opacity(hovering ? 0.55 : 0), in: RoundedRectangle(cornerRadius: 10))
            .onTapGesture { store.showConversation(tab.id) }.onHover { hovering = $0 }
        }
    }
}

private struct InboxRequest: View {
    @EnvironmentObject private var store: Store
    @ObservedObject private var codex = CodexManager.shared
    let tab: TabItem

    var body: some View {
        WithRuntime(tab.id) { rt in
            if rt.provider == .gemini, rt.awaitsPermission, let session = store.gemini[tab.id] {
                GeminiStatusCard(session: session, tabID: tab.id, pending: TranscriptModels.shared.existing(tab.id)?.pendingTool)
                    .padding(.bottom, 10)
            } else if rt.awaitsPermission, let provider = rt.provider, provider == .codex || provider == .claude {
                PermissionCard(tabID: tab.id, provider: provider, pending: TranscriptModels.shared.existing(tab.id)?.pendingTool)
                    .padding(.bottom, 10)
            } else if rt.provider == .codex, !rt.awaitsPermission, let input = codex.question(for: tab.id) {
                CodexQuestionCard(input: input, tabID: tab.id, source: codex.source(of: input, in: tab.id))
                    .id(input.id).padding(.bottom, 10)
            } else if rt.provider == .claude, rt.awaitsQuestion {
                ClaudeInboxQuestion(model: TranscriptModels.shared.model(for: tab, provider: .claude,
                    claudeFile: { [store, id = tab.id] in store.claudeTranscriptURL(for: id) },
                    claudeFolder: { [store, id = tab.id] in store.claudeProjectFolderURL(for: id) },
                    codexThread: { nil }))
            }
        }
    }
}

private struct ClaudeInboxQuestion: View {
    @ObservedObject var model: SessionTranscript
    var body: some View {
        ClaudeQuestion(model: model).padding(.bottom, 10)
            .onAppear { TranscriptModels.shared.show(model) }
            .onDisappear { TranscriptModels.shared.hide(model) }
    }
}

/// A sparse event trace. Only rows currently showing a working session record samples.
private struct ActivityTrace: View {
    let last: Date?
    let color: Color
    @State private var samples: [Int] = []
    @State private var bucket = 0
    var body: some View {
        Canvas { context, size in
            for (i, value) in samples.reversed().enumerated() {
                let height = min(23, CGFloat(value) * 3 + 2)
                let rect = CGRect(x: size.width - CGFloat(i + 1) * 4, y: (size.height - height) / 2, width: 2, height: height)
                context.fill(Path(roundedRect: rect, cornerRadius: 1), with: .color(color))
            }
        }.frame(minWidth: 0, maxWidth: 104).frame(height: 24)
            .clipped().help("Recent output activity by second")
            .onChange(of: last, initial: true) { _, date in
                guard let date else { return }
                let now = Int(date.timeIntervalSince1970)
                if bucket == now, !samples.isEmpty {
                    if samples[samples.count - 1] < 7 { samples[samples.count - 1] += 1 }
                } else {
                    samples += Array(repeating: 0, count: min(25, max(0, now - bucket - 1))) + [1]
                    samples = Array(samples.suffix(26))
                    bucket = now
                }
            }
    }
}
