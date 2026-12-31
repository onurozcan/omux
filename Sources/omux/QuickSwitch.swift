import SwiftUI

struct WorkspaceSwitcher: View {
    @EnvironmentObject private var store: Store

    struct Item: Identifiable {
        let id: String
        let title: String
        let detail: String
        var icon = ""
        /// A session shows what it is up to.
        var session: (tab: TabItem, runtime: TabRuntime)?
        let open: () -> Void
    }

    /// Sessions as they were used last, with the one on screen after the others, so ⌘K and
    /// Return go back to the one before. Then the projects and their notes.
    private var items: [Item] {
        let groups = WorkspaceSettings.shared.layout.arranged(store.groups)
        return Self.order(used: store.recentThreads, shown: store.selectedTabID, all: store.allTabs.map(\.tab.id)).compactMap { id in
            guard let tab = store.tab(id) else { return nil }
            return Item(id: id.uuidString, title: tab.name, detail: store.group(containing: id)?.name ?? "",
                        session: (tab, store.runtime[id] ?? TabRuntime())) { store.selectedTabID = id }
        } + groups.map { group in
            Item(id: group.id.uuidString, title: group.name, detail: "Project", icon: "folder") { store.switchProject(group) }
        } + groups.map { group in
            Item(id: group.id.uuidString + "Notes", title: "Notes", detail: group.name, icon: "note.text") { store.openNotes(of: group) }
        }
    }

    static func order(used: [UUID], shown: UUID?, all: [UUID]) -> [UUID] {
        let listed = Set(used)
        return used.filter { $0 != shown } + used.filter { $0 == shown } + all.filter { !listed.contains($0) }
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
        guard let first = tokens.first else { return items }
        let found = items.filter { result in
            let text = [result.title, result.detail, result.session?.runtime.title ?? ""].joined(separator: " ").lowercased()
            return tokens.allSatisfy { text.contains($0) }
        }
        // What starts with the words typed before what only has them somewhere.
        let starts = { (item: Item) in item.title.lowercased().split(whereSeparator: \.isWhitespace).contains { $0.hasPrefix(first) } }
        return found.filter(starts) + found.filter { !starts($0) }
    }
    var body: some View {
        let matches = filtered
        VStack(spacing: 0) {
            HStack {
                Image(systemName: "magnifyingglass").foregroundStyle(.secondary)
                TextField("Sessions, projects and notes…", text: $query)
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
                                    Group {
                                        if let session = item.session { SessionMark(tab: session.tab, runtime: session.runtime) }
                                        else { Image(systemName: item.icon).foregroundStyle(.secondary) }
                                    }.frame(width: 18)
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
        }.frame(width: 460, height: 390).takesKeyboard($focused).onExitCommand { dismiss() }
    }
    private func choose(_ item: Item) { dismiss(); item.open() }
}
