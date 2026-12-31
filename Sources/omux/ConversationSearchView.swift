import SwiftUI
import OmuxCore

struct ConversationJump: Identifiable {
    let id = UUID()
    let tab: UUID
    var hit: ConversationMatch?
    /// One of the user's messages, by its place in the conversation.
    var message: Int?

    func block(in blocks: [ChatBlock]) -> Int? {
        guard let hit else { return message.flatMap { blocks.indices.contains($0) ? $0 : nil } }
        let snippet = hit.before + hit.term + hit.after
        return blocks.last {
            $0.pending == nil && $0.kind == (hit.user ? .user : .assistant) && $0.text.contains(snippet)
        }?.id
    }
}

extension Store {
    func searchSnapshot() -> [SearchConversation] {
        allTabs.compactMap { tab, group in
            let provider = transcriptProvider(of: tab)
            let session: String?
            switch provider {
            case .claude: session = tab.claudeSessionID.uuidString
            case .codex: session = tab.codexThreadID
            case .gemini: session = tab.geminiSessionID?.uuidString
            default: return nil
            }
            var source = SearchConversation(provider: provider, session: group.isRemote ? nil : session,
                                            folder: group.name, tab: tab.id, title: tab.name)
            if let model = TranscriptModels.shared.existing(tab.id), model.provider == provider {
                source.messages = model.blocks.compactMap { block in
                    guard block.pending == nil, block.kind == .user || block.kind == .assistant else { return nil }
                    return ConversationMessage(user: block.kind == .user, text: block.text)
                }
            }
            return source
        }
    }

    func openMatch(_ hit: ConversationMatch) {
        let source = hit.source
        if let tabID = source.tab, let item = tab(tabID), transcriptProvider(of: item) == source.provider {
            selectedTabID = tabID
        } else {
            var isDir: ObjCBool = false
            guard let raw = source.session, let id = UUID(uuidString: raw), source.folder.hasPrefix("/"),
                  !source.archived, FileManager.default.fileExists(atPath: source.folder, isDirectory: &isDir), isDir.boolValue else {
                Notices.shared.post("Couldn’t reopen conversation", detail: "The original project folder or session is unavailable.", isError: true)
                return
            }
            let recent = RecentSession(id: id, cwd: source.folder, prompt: source.title, date: source.date)
            switch source.provider {
            case .claude: openClaudeSession(recent)
            case .gemini: openGeminiSession(recent)
            case .codex:
                guard let thread = CodexConversation(["id": raw, "cwd": source.folder, "name": source.title]) else { return }
                openCodexSession(thread)
            default: return
            }
        }
        guard let id = selectedTabID else { return }
        composerSessions.insert(id)
        TerminalPeek.shared.hide(id)
        conversationJump = ConversationJump(tab: id, hit: hit)
        AppDelegate.showMainWindow()
    }
}

struct ConversationSearchView: View {
    @EnvironmentObject private var store: Store
    @Environment(\.dismiss) private var dismiss
    @FocusState private var focused: Bool
    @State private var query: String
    @State private var progress = ConversationIndex.Progress()
    @State private var busy = false
    @State private var selection = 0

    init(query: String = "") { _query = State(initialValue: query) }

    private var term: String { query.trimmingCharacters(in: .whitespacesAndNewlines) }
    private var selected: ConversationMatch? {
        progress.results.indices.contains(selection) ? progress.results[selection] : nil
    }

    private func canOpen(_ hit: ConversationMatch) -> Bool {
        let s = hit.source
        return s.tab != nil || (!s.archived && s.folder.hasPrefix("/") && s.session.flatMap(UUID.init(uuidString:)) != nil)
    }

    private func choose(_ hit: ConversationMatch?) {
        guard let hit, canOpen(hit) else { return }
        dismiss()
        store.openMatch(hit)
    }

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 12) {
                Image(systemName: "magnifyingglass").foregroundStyle(WorkspaceStyle.muted)
                TextField("Search conversations across projects", text: $query)
                    .textFieldStyle(.plain).font(.title3).focused($focused)
                    .onKeyPress(.upArrow) { selection = max(0, selection - 1); return .handled }
                    .onKeyPress(.downArrow) {
                        selection = max(0, min(progress.results.count - 1, selection + 1))
                        return .handled
                    }
                    .onSubmit { choose(selected) }
                if busy { ProgressView().controlSize(.small) }
                Button("Esc") { dismiss() }.controlSize(.small).keyboardShortcut(.cancelAction)
            }.padding(16)
            Divider()
            if progress.results.isEmpty {
                VStack(spacing: 10) {
                    Image(systemName: "text.bubble").font(.system(size: 22)).foregroundStyle(WorkspaceStyle.muted)
                    Text(term.isEmpty ? "Find a prompt or reply" : busy ? "Searching…" : "No matching conversations")
                        .font(.headline)
                    Text("Claude Code, Codex and Gemini · Local history and loaded sessions")
                        .foregroundStyle(WorkspaceStyle.muted)
                }.frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                ScrollViewReader { proxy in
                    ScrollView {
                        LazyVStack(spacing: 3) {
                            ForEach(Array(progress.results.enumerated()), id: \.element.id) { row, hit in
                                result(hit, selected: selection == row)
                                    .id(hit.id).contentShape(Rectangle())
                                    .onTapGesture(count: 2) { choose(hit) }
                                    .onTapGesture { selection = row; focused = true }
                                    .accessibilityAction { choose(hit) }
                            }
                        }.padding(8)
                    }.onChange(of: selection) { if let selected { proxy.scrollTo(selected.id) } }
                }
            }
            Divider()
            HStack {
                if busy { Text("Checked \(progress.checked) of \(progress.total) files") }
                else if term.isEmpty { Text("↑ ↓  Navigate     ↵  Open") }
                else if progress.full { Text("First \(ConversationIndex.limit) conversations · Refine your search") }
                else { Text("\(progress.results.count) \(progress.results.count == 1 ? "conversation" : "conversations") · Latest match in each") }
                if progress.skipped > 0 {
                    Image(systemName: "exclamationmark.triangle").foregroundStyle(WorkspaceStyle.amber)
                        .help("\(progress.skipped) unreadable or oversized records or files skipped.")
                }
                Spacer()
                if let hit = selected {
                    if let file = hit.source.file {
                        Button("Show in Finder") { NSWorkspace.shared.activateFileViewerSelecting([file]) }
                    }
                    if canOpen(hit) { Button("Open conversation") { choose(hit) } }
                }
            }.font(.callout).foregroundStyle(WorkspaceStyle.muted).controlSize(.small)
                .padding(.horizontal, 16).frame(height: 44)
        }
        .frame(width: 640, height: 470)
        .takesKeyboard($focused)
        .task(id: term) { await search(term) }
    }

    private func result(_ hit: ConversationMatch, selected: Bool) -> some View {
        let source = hit.source
        let folder = (source.folder as NSString).lastPathComponent
        return VStack(alignment: .leading, spacing: 5) {
            HStack {
                Text(source.title).fontWeight(.medium).lineLimit(1).truncationMode(.tail)
                Spacer()
                Text(source.provider.label).foregroundStyle(WorkspaceStyle.muted)
            }
            HStack(spacing: 6) {
                if !folder.isEmpty { Text(folder).lineLimit(1); Text("·") }
                Text(hit.user ? "You" : "Assistant")
                if source.archived { Text("· Archived") }
                else if source.tab != nil { Text("· Open") }
                else { Text(source.date, style: .date) }
            }.font(.caption).foregroundStyle(WorkspaceStyle.muted)
            let before = String(hit.before.suffix(selected ? 100 : 48)).replacingOccurrences(of: "\n", with: " ")
            let after = hit.after.replacingOccurrences(of: "\n", with: " ")
            (Text(before) + Text(hit.term).bold().foregroundColor(WorkspaceStyle.accent) + Text(after))
                .foregroundStyle(WorkspaceStyle.text).lineLimit(selected ? 6 : 2)
        }.padding(11).background(selected ? WorkspaceStyle.accent.opacity(0.10) : .clear,
                                in: RoundedRectangle(cornerRadius: 8))
    }

    @MainActor private func search(_ query: String) async {
        selection = 0
        progress = .init()
        busy = !query.isEmpty
        guard busy else { return }
        do {
            try await Task.sleep(for: .milliseconds(180))
            let result = try await ConversationIndex.shared.search(query, open: store.searchSnapshot()) { value in
                await MainActor.run { if !Task.isCancelled { progress = value } }
            }
            try Task.checkCancellation()
            progress = result
            busy = false
        } catch { /* A changed query owns the next update. */ }
    }
}
