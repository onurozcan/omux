import SwiftUI

/// Project navigation lives with the content. Global pages and the terminal
/// stay outside this view and never start any dashboard work.
struct ProjectHubTabs: View {
    @EnvironmentObject private var store: Store
    @ObservedObject private var home = HomeState.shared
    @ObservedObject private var settings = WorkspaceSettings.shared
    let group: TabGroup

    var body: some View {
        // A direct command or inbox link can still open a hidden tool.
        let current = home.page.destination
        let visible = settings.layout.visibleTools(in: group.id)
        let tabs = [WorkspacePage.overview] + WorkspacePage.tools.filter { visible.contains($0) || $0 == current }
        GeometryReader { geo in
            let narrow = geo.size.width < 390
            HStack(spacing: narrow ? 4 : 20) {
                ForEach(tabs) { page in
                    let active = current == page
                    Button { store.browse(page, in: group) } label: {
                        HStack(spacing: 6) {
                            if geo.size.width >= 475 || (narrow && !active) {
                                Image(systemName: page.icon).font(.system(size: 12))
                            }
                            if !narrow || active { Text(page.rawValue).lineLimit(1) }
                        }
                        .font(.system(size: 13, weight: active ? .semibold : .medium))
                        .foregroundStyle(active ? WorkspaceStyle.accent : WorkspaceStyle.muted)
                        .padding(.horizontal, narrow ? 9 : 2).frame(height: 40)
                        .overlay(alignment: .bottom) {
                            if active { Capsule().fill(WorkspaceStyle.mint).frame(height: 2) }
                        }
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .help(page.rawValue + " · " + group.name)
                    .accessibilityLabel(page.rawValue + " for " + group.name)
                    .accessibilityAddTraits(active ? .isSelected : [])
                }
            }
            .padding(.horizontal, narrow ? 10 : 22)
        }
        .frame(height: 40)
        .background(alignment: .bottom) { WorkspaceStyle.hairline.frame(height: 1) }
    }
}

struct ProjectDashboard: View {
    @ObservedObject private var settings = WorkspaceSettings.shared
    let group: TabGroup
    let activity: Bool

    var body: some View {
        GeometryReader { geo in
            let inset = WorkspaceStyle.gutter(geo.size.width)
            let width = min(1080, max(0, geo.size.width - inset * 2))
            let tools = settings.layout.visibleTools(in: group.id)
            ScrollView {
                VStack(alignment: .leading, spacing: 20) {
                    if activity {
                        if let folder = group.workflowRoot {
                            ProjectActivityPanel(folder: folder, width: width).id(folder)
                        } else {
                            ContentUnavailableView("Local activity unavailable", systemImage: "chart.bar",
                                description: Text("Activity uses agent history and Git from a local project folder."))
                        }
                    } else {
                        WorkspaceActivity(section: .inbox, project: group)
                        if tools.contains(.workflows), group.workflowRoot != nil {
                            ReadyProjectTasks(project: group.id)
                        }
                        ContinueProjectSessions(group: group)
                        let layout = width >= 570
                            ? AnyLayout(HStackLayout(alignment: .top, spacing: 16))
                            : AnyLayout(VStackLayout(alignment: .leading, spacing: 16))
                        layout {
                            if tools.contains(.workflows) { WorkflowPreview(group: group) }
                            if tools.contains(.notes) { NotePreview(group: group) }
                        }
                    }
                }
                .frame(width: width, alignment: .leading)
                .padding(.vertical, 22)
                .frame(maxWidth: .infinity)
            }
        }
    }
}

private struct ReadyProjectTasks: View {
    @EnvironmentObject private var store: Store
    @ObservedObject private var hub = FlowHub.shared
    let project: UUID

    var body: some View {
        let tasks = ProjectNextTask.suggestions(in: hub.flows, project: project)
        if !tasks.isEmpty {
            VStack(alignment: .leading, spacing: 8) {
                Text("Ready to start").font(.system(size: 16, weight: .semibold))
                VStack(spacing: 0) {
                    ForEach(tasks) { task in
                        if task.id != tasks.first?.id { WorkspaceStyle.hairline.frame(height: 1) }
                        Button {
                            store.openInboxTarget(.task(flow: task.flowID, step: task.id))
                        } label: {
                            HStack(spacing: 12) {
                                Image(systemName: "arrow.triangle.branch")
                                    .foregroundStyle(WorkspaceStyle.accent)
                                    .frame(width: 26, height: 26)
                                    .background(WorkspaceStyle.mint.opacity(0.1), in: RoundedRectangle(cornerRadius: 7))
                                VStack(alignment: .leading, spacing: 3) {
                                    Text(task.title).font(.system(size: 13, weight: .medium))
                                    Text(task.workflow).font(.caption).foregroundStyle(WorkspaceStyle.muted)
                                }
                                Spacer(minLength: 0)
                                if task.unlocks > 0 {
                                    Text("Unblocks \(task.unlocks) " + (task.unlocks == 1 ? "task" : "tasks"))
                                        .font(.caption).foregroundStyle(WorkspaceStyle.accent)
                                }
                                Image(systemName: "arrow.up.right").font(.caption).foregroundStyle(WorkspaceStyle.muted)
                            }.lineLimit(1).frame(height: 56).contentShape(Rectangle())
                        }.buttonStyle(.plain).help("Open " + task.title + " in " + task.workflow)
                    }
                }.padding(.horizontal, 14).workspacePanel()
            }.foregroundStyle(WorkspaceStyle.ink)
        }
    }
}

/// Pending decisions already have a dedicated section. Prefer live sessions
/// over stopped shells while preserving the user's order within each group.
struct ProjectSessionList {
    let sessions: [UUID]
    let visibleCount: Int

    init(recent: [UUID], archived: Set<UUID>, runtime: [UUID: TabRuntime]) {
        var live = [UUID](), stopped = [UUID]()
        for id in recent where !archived.contains(id) && runtime[id]?.needsDecision != true {
            if runtime[id]?.exited == true { stopped.append(id) }
            else { live.append(id) }
        }
        sessions = live + stopped
        visibleCount = live.isEmpty ? min(1, stopped.count) : min(3, live.count)
    }
}

private struct ContinueProjectSessions: View {
    @EnvironmentObject private var store: Store
    @ObservedObject private var settings = WorkspaceSettings.shared
    @State private var expanded = false
    let group: TabGroup

    var body: some View {
        let layout = settings.layout
        let recent = ThreadOrder.recent(current: store.selectedTabID, recent: layout.recent,
                                        sessions: group.tabs.map(\.id), archived: layout.archived)
        let list = ProjectSessionList(recent: recent, archived: layout.archived, runtime: store.runtime)
        if !list.sessions.isEmpty {
            sessionList(list)
        } else if group.tabs.isEmpty || group.tabs.allSatisfy({ layout.archived.contains($0.id) }) {
            Button { store.newTab(in: group.id) } label: {
                Label("Start a session in " + group.name, systemImage: "plus.circle")
                    .font(.system(size: 14, weight: .medium))
                    .frame(maxWidth: .infinity, alignment: .leading).padding(16).contentShape(Rectangle())
            }.buttonStyle(.plain).foregroundStyle(WorkspaceStyle.accent).workspacePanel()
        }
    }

    private func sessionList(_ list: ProjectSessionList) -> some View {
        let ids = list.sessions
        return VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 8) {
                Text("Continue working").font(.system(size: 16, weight: .semibold))
                Spacer(minLength: 4)
                if ids.count > list.visibleCount {
                    Button(expanded ? "Show fewer" : "View all (\(ids.count))") { expanded.toggle() }
                        .buttonStyle(.plain).font(.callout).foregroundStyle(WorkspaceStyle.muted)
                }
            }.lineLimit(1)
            LazyVStack(spacing: 0) {
                ForEach(ids.prefix(expanded ? ids.count : list.visibleCount), id: \.self) { id in
                    if let tab = store.tab(id) {
                        if id != ids.first { WorkspaceStyle.hairline.frame(height: 1) }
                        sessionRow(tab)
                    }
                }
            }.padding(.horizontal, 14).workspacePanel()
        }.foregroundStyle(WorkspaceStyle.ink)
    }

    private func sessionRow(_ tab: TabItem) -> some View {
        WithRuntime(tab.id) { rt in
            let provider = rt.provider ?? tab.resolvedProvider(in: group)
            let agent: FlowAgent? = provider == .gemini ? .gemini : provider == .codex ? .codex : provider == .claude ? .claude : nil
            Button { store.showConversation(tab.id) } label: {
                HStack(spacing: 12) {
                    WorkspaceEmblem(agent: agent, size: 26)
                    VStack(alignment: .leading, spacing: 3) {
                        Text(tab.name).font(.system(size: 13, weight: .medium))
                        HStack(spacing: 5) {
                            Text(provider.label)
                            if let branch = tab.worktree?.branch {
                                Image(systemName: "arrow.triangle.branch")
                                Text(branch).truncationMode(.middle)
                            }
                            if let date = rt.lastActivity {
                                Text("·")
                                Text(date, style: .relative).monospacedDigit()
                            }
                        }.foregroundStyle(WorkspaceStyle.muted)
                    }
                    Spacer(minLength: 0)
                    if rt.statusState == .working {
                        Text("Running").foregroundStyle(WorkspaceStyle.mint)
                    } else if rt.exited {
                        Text("Stopped").foregroundStyle(WorkspaceStyle.muted)
                    } else {
                        Text(rt.hasActivity || rt.statusState == .done ? "View update" : "Open session")
                            .foregroundStyle(WorkspaceStyle.accent)
                    }
                    Image(systemName: "chevron.right").font(.system(size: 9, weight: .medium))
                        .foregroundStyle(WorkspaceStyle.faint)
                }
                .font(.caption).lineLimit(1).frame(height: 56).contentShape(Rectangle())
            }.buttonStyle(.plain).help("Open " + tab.name)
        }
    }
}

private struct WorkflowPreview: View {
    @EnvironmentObject private var store: Store
    @ObservedObject private var hub = FlowHub.shared
    let group: TabGroup

    var body: some View {
        let flows = hub.flows.reversed().lazy.filter { $0.project == group.id }.prefix(3)
        VStack(alignment: .leading, spacing: 10) {
            PreviewHeading(page: .workflows) { store.browse(.workflows, in: group) }
            if flows.isEmpty {
                Button(group.workflowRoot == nil ? "Open workflow manager" : "Create a workflow") {
                    if group.workflowRoot == nil { hub.show() }
                    else { store.browse(.workflows, in: group) }
                }.buttonStyle(.plain).foregroundStyle(WorkspaceStyle.accent)
            }
            ForEach(Array(flows)) { flow in
                let total = flow.steps.count
                let done = flow.steps.lazy.filter { $0.phase == .done }.count
                Button { store.browse(.workflows, in: group, flow: flow.id) } label: {
                    HStack(spacing: 8) {
                        Text(flow.name).lineLimit(1).foregroundStyle(WorkspaceStyle.text)
                        Spacer(minLength: 0)
                        ProgressView(value: Double(done), total: Double(max(1, total)))
                            .progressViewStyle(.linear).tint(WorkspaceStyle.mint).frame(width: 50)
                        Text("\(done)/\(total)").monospacedDigit().foregroundStyle(WorkspaceStyle.muted)
                    }.contentShape(Rectangle())
                }.buttonStyle(.plain).help("Open " + flow.name)
            }
        }.previewPanel()
    }
}

/// Read only the start of a regular notes file. Opening the full editor and its
/// directory watcher is reserved for the Notes tab.
private struct NotePreview: View {
    @EnvironmentObject private var store: Store
    let group: TabGroup
    @State private var excerpt = ""

    var body: some View {
        let url = ProjectNotes.place(for: group).url
        VStack(alignment: .leading, spacing: 10) {
            PreviewHeading(page: .notes) { store.browse(.notes, in: group) }
            Button { store.browse(.notes, in: group) } label: {
                Text(excerpt.isEmpty ? "Open project notes" : excerpt)
                    .foregroundStyle(excerpt.isEmpty ? WorkspaceStyle.accent : WorkspaceStyle.text)
                    .multilineTextAlignment(.leading).lineLimit(3).lineSpacing(3)
                    .frame(maxWidth: .infinity, alignment: .leading).contentShape(Rectangle())
            }.buttonStyle(.plain)
        }
        .previewPanel()
        .task(id: url) {
            excerpt = ""
            let text = await ProjectNoteExcerpt.read(url)
            if !Task.isCancelled { excerpt = text }
        }
    }
}

enum ProjectNoteExcerpt {
    static func read(_ url: URL) async -> String {
        guard !Task.isCancelled else { return "" }
        let fd = open(url.path, O_RDONLY | O_NONBLOCK | O_NOFOLLOW | O_CLOEXEC)
        guard fd >= 0 else { return "" }
        let file = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
        defer { try? file.close() }
        var info = stat()
        guard fstat(fd, &info) == 0, info.st_mode & S_IFMT == S_IFREG, info.st_size <= NotesDocument.most,
              let data = try? file.read(upToCount: 4096), !data.contains(0) else { return "" }
        return preview(String(decoding: data, as: UTF8.self))
    }

    /// Surface a few unfinished checklist items before falling back to prose.
    static func preview(_ text: String) -> String {
        var items = [String]()
        var fence: Substring?
        for raw in text.split(whereSeparator: \.isNewline) {
            let line = raw.drop(while: \.isWhitespace)
            if let marker = fence {
                if line.hasPrefix(marker) { fence = nil }
                continue
            }
            if line.hasPrefix("```") || line.hasPrefix("~~~") {
                fence = line.prefix(3)
                continue
            }
            guard let bullet = line.first, "-*+".contains(bullet), line.dropFirst().hasPrefix(" [ ] ") else { continue }
            let item = line.dropFirst(6).drop(while: \.isWhitespace)
            guard !item.isEmpty else { continue }
            items.append("• " + item.prefix(90))
            if items.count == 3 { break }
        }
        if !items.isEmpty { return items.joined(separator: "\n") }
        return String(text.trimmingCharacters(in: .whitespacesAndNewlines).prefix(280))
    }
}

private struct PreviewHeading: View {
    let page: WorkspacePage
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            HStack(spacing: 7) {
                Image(systemName: page.icon).foregroundStyle(WorkspaceStyle.mint)
                Text(page.rawValue).font(.system(size: 14, weight: .semibold))
                Spacer()
                Image(systemName: "arrow.up.right").font(.caption).foregroundStyle(WorkspaceStyle.muted)
            }.contentShape(Rectangle())
        }.buttonStyle(.plain).foregroundStyle(WorkspaceStyle.ink)
    }
}

private extension View {
    func previewPanel() -> some View {
        font(.system(size: 12.5)).frame(maxWidth: .infinity, minHeight: 83, alignment: .topLeading)
            .padding(15).workspacePanel()
    }
}
