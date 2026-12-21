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
    let detail: Bool

    var body: some View {
        GeometryReader { geo in
            let inset = WorkspaceStyle.gutter(geo.size.width)
            let width = min(1080, max(0, geo.size.width - inset * 2))
            let tools = settings.layout.visibleTools(in: group.id)
            ScrollView {
                VStack(alignment: .leading, spacing: 20) {
                    if !detail { WorkspaceActivity(section: .inbox, project: group) }
                    if let folder = group.workflowRoot {
                        ProjectActivityPanel(folder: folder, detail: detail, width: width)
                            .id(folder)
                    } else if detail {
                        ContentUnavailableView("Local activity unavailable", systemImage: "chart.bar",
                            description: Text("Activity uses agent history and Git from a local project folder."))
                    }
                    if !detail {
                        RecentProjectSessions(group: group)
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

private struct RecentProjectSessions: View {
    @EnvironmentObject private var store: Store
    @ObservedObject private var settings = WorkspaceSettings.shared
    @State private var expanded = false
    let group: TabGroup

    var body: some View {
        let layout = settings.layout
        let ids = ThreadOrder.recent(current: store.selectedTabID, recent: layout.recent,
                                     sessions: group.tabs.map(\.id), archived: layout.archived)
        let active = group.tabs.lazy.filter { store.runtime[$0.id]?.statusState == .working }.count
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 8) {
                Text("Recent sessions").font(.system(size: 16, weight: .semibold))
                if active > 0 {
                    Text("\(active) running").font(.caption).foregroundStyle(WorkspaceStyle.mint)
                }
                Spacer(minLength: 4)
                if ids.count > 4 {
                    Button(expanded ? "Show fewer" : "View all (\(ids.count))") { expanded.toggle() }
                        .buttonStyle(.plain).font(.callout).foregroundStyle(WorkspaceStyle.muted)
                }
            }.lineLimit(1)
            if ids.isEmpty {
                Text("New sessions will appear here.").font(.callout).foregroundStyle(WorkspaceStyle.muted)
            } else {
                LazyVStack(spacing: 0) {
                    ForEach(ids.prefix(expanded ? ids.count : 4), id: \.self) { id in
                        if let tab = store.tab(id) {
                            if id != ids.first { WorkspaceStyle.hairline.frame(height: 1) }
                            sessionRow(tab)
                        }
                    }
                }.padding(.horizontal, 12).workspacePanel()
            }
        }.foregroundStyle(WorkspaceStyle.ink)
    }

    private func sessionRow(_ tab: TabItem) -> some View {
        WithRuntime(tab.id) { rt in
            let provider = rt.provider ?? tab.resolvedProvider(in: group)
            let agent: FlowAgent? = provider == .gemini ? .gemini : provider == .codex ? .codex : provider == .claude ? .claude : nil
            Button { store.showConversation(tab.id) } label: {
                HStack(spacing: 10) {
                    WorkspaceEmblem(agent: agent, size: 24)
                    Text(tab.name).font(.system(size: 13, weight: .medium)).layoutPriority(1)
                    Spacer(minLength: 0)
                    if rt.statusState == .working || rt.needsDecision {
                        Text(rt.needsDecision ? "Needs you" : "Running")
                            .foregroundStyle(rt.needsDecision ? WorkspaceStyle.amber : WorkspaceStyle.mint)
                    } else if let date = rt.lastActivity {
                        Text(date, style: .relative).monospacedDigit()
                    } else {
                        Text(provider.label)
                    }
                    Image(systemName: "chevron.right").font(.system(size: 9, weight: .medium))
                        .foregroundStyle(WorkspaceStyle.faint)
                }
                .font(.caption).lineLimit(1).frame(height: 41).contentShape(Rectangle())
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
        return String(String(decoding: data, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines).prefix(280))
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
