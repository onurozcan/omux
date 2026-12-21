import SwiftUI

/// The Board and Canvas show the same saved workflow, including the results of live runs.
struct ProjectWorkflows: View {
    @EnvironmentObject private var store: Store
    @ObservedObject private var hub = FlowHub.shared
    @ObservedObject private var home = HomeState.shared
    let group: TabGroup
    let theme: Theme
    var summary = false
    @State private var designing = false
    @State private var showingAssets = false
    @State private var removing: Flow?

    private var workflows: [Flow] { hub.flows.filter { $0.project == group.id }.reversed() }
    private var target: WorkspacePage { home.workflows.view(in: group.id) }

    var body: some View {
        let items = workflows
        let current = items.first { $0.id == home.workflow[group.id] } ?? items.first
        VStack(alignment: .leading, spacing: 10) {
            if !hub.notice.isEmpty {
                HStack {
                    Text(hub.notice).textSelection(.enabled)
                    Spacer()
                    Button("Dismiss") { hub.notice = "" }
                }.padding(10).background(.orange.opacity(0.1))
            }
            if summary { list(items) }
            else if home.showWorkflowList || current == nil {
                ScrollView { list(items).padding(18) }
            } else if let current {
                FlowWorkspace(flow: hub.binding(for: current), theme: theme, sidebar: .constant(false),
                              removing: $removing, embeddedPage: target, initialStep: home.step,
                              newWorkflow: group.workflowRoot == nil ? nil : { designing = true })
                    .id(current.id)
            }
        }.font(.system(size: 12)).controlSize(.small)
        .sheet(isPresented: $designing) {
            WorkflowDesignerView(group: group) { store.presentPlan($0, page: target) }
        }
        .sheet(isPresented: $showingAssets) {
            if let root = group.workflowRoot { FlowAssetLibraryView(root: root) }
        }
        .workflowRemovalAlert($removing)
    }

    @ViewBuilder private func actions(for flow: Flow) -> some View {
        Button("Duplicate as template") {
            if let root = group.workflowRoot, var copy = flow.template(project: group.id, root: root) {
                copy.name += " copy"
                store.presentPlan(copy)
            }
        }.disabled(group.workflowRoot == nil)
        Button("Open in separate window") { hub.selected = flow.id; hub.show() }
        Divider()
        RemoveWorkflowButton(flow: flow, removing: $removing)
    }

    private func list(_ items: [Flow]) -> some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack {
                Text(summary ? "Workflows" : "Project workflows").font(.system(size: summary ? 18 : 25, weight: .semibold)).tracking(-0.5)
                    .lineLimit(1)
                Spacer()
                if !summary, group.workflowRoot != nil {
                    Button { showingAssets = true } label: { Image(systemName: "photo.stack") }
                        .buttonStyle(IconButtonStyle(size: 26)).help("Asset library")
                    Button { designing = true } label: { Label("Templates", systemImage: "square.grid.2x2") }
                        .buttonStyle(PromptButtonStyle())
                }
                Menu {
                    if let root = group.workflowRoot {
                        Button("From a brief or template…") { designing = true }
                        Button("Blank workflow") {
                            store.presentPlan(Flow(name: "New workflow", project: group.id, root: root), page: target)
                        }
                        Button("Feature team") { store.presentPlan(.starter(project: group.id, root: root), page: target) }
                        Divider()
                    }
                    Button("Open workflow manager…") { hub.show() }
                } label: { Label("New workflow", systemImage: "plus") }.fixedSize()
            }
            if items.isEmpty {
                if let root = group.workflowRoot {
                    Text("Create tasks on a board or connect them on the canvas. They stay in Backlog until you queue them.")
                        .foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                    HStack {
                        Button("Create workflow") {
                            store.presentPlan(Flow(name: group.name, project: group.id, root: root), page: target)
                        }.buttonStyle(PromptButtonStyle(.primary))
                        Button("Try feature team") { store.presentPlan(.starter(project: group.id, root: root), page: target) }
                            .buttonStyle(PromptButtonStyle())
                    }
                } else {
                    Text("Workflows require a local project folder.").foregroundStyle(.secondary)
                    Button("Open folder…") { store.openFolderPanel() }
                }
            }
            ForEach(items.prefix(summary ? 4 : items.count)) { flow in
                HStack(spacing: 10) {
                    Image(systemName: "arrow.triangle.branch").foregroundStyle(Color.workspaceMint)
                    VStack(alignment: .leading, spacing: 4) {
                        Text(flow.name).font(.system(size: 13, weight: .medium)).lineLimit(1)
                        Text("\(flow.steps.filter { $0.phase == .done }.count) of \(flow.steps.count) done · \(flow.steps.filter { $0.locked }.count) queued or running")
                            .font(.caption).foregroundStyle(.secondary)
                    }.frame(maxWidth: .infinity, alignment: .leading).contentShape(Rectangle())
                        .onTapGesture { store.browse(.workflows, in: group, flow: flow.id) }
                    ForEach([WorkspacePage.board, .canvas]) { page in
                        Button { store.browse(page, in: group, flow: flow.id) } label: {
                            Image(systemName: page.icon)
                        }.buttonStyle(IconButtonStyle(size: 25)).help("Open " + page.rawValue)
                    }
                    Menu { actions(for: flow) } label: { Image(systemName: "ellipsis") }
                        .menuStyle(.borderlessButton).fixedSize().accessibilityLabel("Actions for \(flow.name)")
                }.padding(16).workspacePanel()
                    .contextMenu { actions(for: flow) }
            }
        }.frame(maxWidth: .infinity, alignment: .leading)
    }
}

struct WorkspaceSwitcher: View {
    @EnvironmentObject private var store: Store

    struct Item: Identifiable {
        let id: String
        let title: String
        let detail: String
        let icon: String
        var keywords = ""
        let open: () -> Void
    }
    private var items: [Item] {
        let groups = WorkspaceSettings.shared.layout.arranged(store.groups)
        var results = groups.map { group in
            Item(id: group.id.uuidString, title: group.name, detail: "Project", icon: "folder") {
                store.browse(.overview, in: group)
            }
        }
        for page in [WorkspacePage.workspace, .inbox, .agents, .hq] {
            results.append(Item(id: page.rawValue, title: page.rawValue, detail: "All projects", icon: page.icon) {
                store.browse(page)
            })
        }
        let byProject = Dictionary(grouping: FlowHub.shared.flows, by: \.project)
        for group in groups {
            for tab in group.tabs {
                results.append(Item(id: tab.id.uuidString, title: tab.name, detail: group.name + " · Session", icon: "terminal",
                                    keywords: store.runtime[tab.id]?.title ?? "") {
                    store.selectedTabID = tab.id
                })
            }
            for page in WorkspacePage.tools + [.board, .canvas] {
                results.append(Item(id: group.id.uuidString + page.rawValue, title: page.rawValue,
                                    detail: group.name + (page == .notes ? " · " + ProjectNotes.fileName : ""), icon: page.icon) {
                    store.browse(page, in: group)
                })
            }
            for flow in byProject[group.id] ?? [] {
                results.append(Item(id: flow.id.uuidString, title: flow.name, detail: group.name + " · Workflow", icon: "arrow.triangle.branch") {
                    store.browse(.workflows, in: group, flow: flow.id)
                })
            }
        }
        return results
    }

    @State private var conversationQuery: String?

    var body: some View {
        if let conversationQuery { ConversationSearchView(query: conversationQuery) }
        else { SwitcherSearch(items: items) { conversationQuery = $0 } }
    }
}

// Keep typing and arrow-key selection local to the sheet without rebuilding the catalog.
private struct SwitcherSearch: View {
    typealias Item = WorkspaceSwitcher.Item
    let items: [Item]
    let searchMessages: (String) -> Void
    @Environment(\.dismiss) private var dismiss
    @FocusState private var focused: Bool
    @State private var query = ""
    @State private var index = 0

    private var filtered: [Item] {
        let tokens = query.lowercased().split(whereSeparator: \.isWhitespace)
        if tokens.isEmpty { return items }
        return items.filter { result in
            let text = (result.title + " " + result.detail + " " + result.keywords).lowercased()
            return tokens.allSatisfy { text.contains($0) }
        }
    }
    var body: some View {
        let matches = filtered
        VStack(spacing: 0) {
            HStack {
                Image(systemName: "magnifyingglass").foregroundStyle(.secondary)
                TextField("Projects, sessions, notes, workflows…", text: $query)
                    .textFieldStyle(.plain).font(.title3).focused($focused)
                    .onChange(of: query) { index = 0 }
                    .onKeyPress(.upArrow) { index = max(0, index - 1); return .handled }
                    .onKeyPress(.downArrow) { index = max(0, min(index + 1, matches.count - 1)); return .handled }
                    .onSubmit { if matches.indices.contains(index) { choose(matches[index]) } }
                Button("Esc") { dismiss() }.controlSize(.small)
            }.padding(14)
            Divider()
            ScrollViewReader { proxy in
                ScrollView {
                    LazyVStack(spacing: 2) {
                        if matches.isEmpty { Text("No matches").foregroundStyle(.secondary).padding() }
                        ForEach(Array(matches.enumerated()), id: \.element.id) { offset, item in
                            Button { choose(item) } label: {
                                HStack(spacing: 10) {
                                    Image(systemName: item.icon).frame(width: 18).foregroundStyle(Color.workspaceMint)
                                    Text(item.title)
                                    Spacer()
                                    Text(item.detail).font(.caption).foregroundStyle(.secondary)
                                }.lineLimit(1).padding(9).contentShape(Rectangle())
                                .background(.primary.opacity(offset == index ? 0.09 : 0), in: RoundedRectangle(cornerRadius: 8))
                            }.buttonStyle(.plain).id(item.id)
                        }
                    }.padding(8)
                }.onChange(of: index) { _, row in if matches.indices.contains(row) { proxy.scrollTo(matches[row].id) } }
            }
            Divider()
            Button { searchMessages(query) } label: {
                HStack {
                    Label("Search conversation text", systemImage: "text.bubble")
                    Spacer()
                    Text("⇧⌘F").foregroundStyle(.secondary)
                }.padding(12).contentShape(Rectangle())
            }.buttonStyle(.plain).keyboardShortcut("f", modifiers: [.command, .shift])
        }.frame(width: 460, height: 390).onAppear { focused = true }.onExitCommand { dismiss() }
    }
    private func choose(_ item: Item) { dismiss(); item.open() }
}
