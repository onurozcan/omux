import AppKit
import SwiftUI
import OmuxCore

/// Giving Claude Code and Codex the same task, each on its own branch in its own folder.
enum CompareAgents {
    static let agents: [SessionProvider] = [.claude, .codex]

    /// The first line of the task, short enough for a row and a branch.
    static func title(of prompt: String) -> String {
        let line = prompt.split(whereSeparator: \.isNewline).lazy.map { CheckLog.plain(String($0)).trimmingCharacters(in: .whitespaces) }.first { !$0.isEmpty } ?? "Compare"
        guard line.count > 40 else { return line }
        let cut = line.prefix(40)
        return String(cut.lastIndex(of: " ").map { cut[..<$0] } ?? cut)
    }

    /// One branch per agent, both with the same start, and neither in use yet.
    static func branches(for title: String, taken: Set<String>) -> [String] {
        let slug = Git.slug(title).replacingOccurrences(of: "/", with: "-")
        let stem = slug.isEmpty ? "compare" : slug
        for n in 1... {
            let names = agents.map { "\(stem)\(n > 1 ? "-\(n)" : "")-\($0.rawValue)" }
            if taken.isDisjoint(with: names) { return names }
        }
        return []
    }
}

extension Store {
    /// The other session with the same task, while there is one.
    func comparedSession(with id: UUID) -> TabItem? {
        guard let comparison = tab(id)?.comparison, let group = group(containing: id) else { return nil }
        return group.tabs.first { $0.id != id && $0.comparison == comparison }
    }

    func stopComparing(_ id: UUID) {
        guard let comparison = tab(id)?.comparison else { return }
        for item in allTabs where item.tab.comparison == comparison { updateTab(item.tab.id) { $0.comparison = nil } }
    }

    /// Starts both agents on `prompt`, from the last commit of the branch `id` works on.
    /// Returns why it didn't happen, or nil: also when the user thought better of it.
    func compareAgents(_ prompt: String, from id: UUID) async -> (started: Bool, problem: String?) {
        guard let tab = tab(id), let group = group(containing: id), !group.isRemote, let folder = directory(of: tab) else {
            return (false, "Comparing needs a project folder on this Mac.")
        }
        let own = tab.worktree
        let found = await Task.detached { () -> (repo: String, base: String, dirty: Int, taken: Set<String>)? in
            guard let repo = own?.repo ?? Git.topLevel(folder), let base = own?.branch ?? Git.currentBranch(folder) else { return nil }
            return (repo, base, Git.uncommittedFileCount(folder), Set(Git.branches(repo)))
        }.value
        guard let found else { return (false, "Comparing needs a Git repository with a branch checked out.") }
        if found.dirty > 0 {
            let alert = NSAlert()
            alert.messageText = "Start from the last commit on “\(found.base)”?"
            alert.informativeText = "Claude Code and Codex each get their own copy of the project. \(found.dirty) uncommitted file\(found.dirty == 1 ? " isn't" : "s aren't") part of it."
            alert.addButton(withTitle: "Start Both")
            alert.addButton(withTitle: "Cancel")
            guard await alert.answer() == .alertFirstButtonReturn else { return (false, nil) }
        }
        let title = CompareAgents.title(of: prompt), names = CompareAgents.branches(for: title, taken: found.taken)
        let made = await Task.detached { () -> (paths: [String], problem: String?) in
            var paths: [String] = []
            for name in names {
                let result = Git.addWorktree(repo: found.repo, branch: name, base: found.base)
                guard result.ok else {
                    // Nothing was done in the first one yet: it goes again rather than being left behind.
                    for (path, name) in zip(paths, names) { _ = Git.removeWorktree(Worktree(branch: name, base: found.base, repo: found.repo), path: path) }
                    return ([], result.message)
                }
                paths.append(Git.worktreePath(repo: found.repo, branch: name))
            }
            return (paths, nil)
        }.value
        guard made.paths.count == names.count, let group = groups.first(where: { $0.id == group.id }) else { return (false, made.problem ?? "The project was closed.") }
        let comparison = UUID()
        var ids: [UUID] = []
        for (agent, (name, path)) in zip(CompareAgents.agents, zip(names, made.paths)) {
            var item = TabItem(name: "\(title) · \(agent == .codex ? "Codex" : "Claude")", directory: path, command: agent.command,
                               worktree: Worktree(branch: name, base: found.base, repo: found.repo))
            item.provider = agent
            item.autoName = false
            item.comparison = comparison
            addSession(item, to: group.id, setup: group.worktreeSetup, select: false)
            ids.append(item.id)
        }
        // Side by side, unless the project already shows an arrangement of its own.
        if (layout(near: id)?.ids.count ?? 1) <= 1 { splitPane(ids[0], with: ids[1], axis: .horizontal) }
        selectedTabID = ids[0]
        for (index, session) in ids.enumerated() {
            deliver(prompt, to: session, select: false, patience: 900) { sent in
                if !sent { Self.showError("“\(title)” didn't reach \(CompareAgents.agents[index].label)", "It is in that session's message box, ready to send.") }
            }
        }
        return (true, nil)
    }
}

/// Above the message box of a session that shares its task: how the other one is doing, and
/// what to do with this one's work.
struct CompareBar: View {
    @EnvironmentObject private var store: Store
    @ObservedObject private var stats = DiffStatMonitor.shared
    let tabID: UUID

    var body: some View {
        if let tab = store.tab(tabID), let other = store.comparedSession(with: tabID) {
            // Side by side the panes are narrow: what can be seen next door goes first.
            ViewThatFits(in: .horizontal) {
                bar(tab, other, title: true, both: true, jump: true)
                bar(tab, other, title: false, both: true, jump: false)
                bar(tab, other, title: false, both: false, jump: false)
            }
            .padding(.horizontal, 10).padding(.vertical, 5)
            .onAppear { stats.poll() }
        }
    }

    private func bar(_ tab: TabItem, _ other: TabItem, title: Bool, both: Bool, jump: Bool) -> some View {
        HStack(spacing: 10) {
            if title { Text("Same task").font(.system(size: 11)).foregroundStyle(.secondary).fixedSize() }
            side(tab)
            if both { side(other) }
            Spacer(minLength: 4)
            if jump { Button("Show other") { store.selectedTabID = other.id }.buttonStyle(PromptButtonStyle(.ghost)).fixedSize() }
            Menu(both ? "Choose this one" : "Choose") {
                if let worktree = tab.worktree {
                    Button("Merge into \(worktree.base)") { store.mergeWorktree(tabID) }
                    Button("Create Pull Request") { store.createPullRequest(tabID) }
                    Divider()
                }
                if title == false { Button("Show “\(other.name)”") { store.selectedTabID = other.id } }
                Button("Close “\(other.name)”…") { store.requestClose(other.id, onRow: false) }
                Button("Stop Comparing") { store.stopComparing(tabID) }
            }
            .menuStyle(.button).controlSize(.small).fixedSize()
            .disabled(store.gitActivity[tabID] != nil)
        }
    }

    private func side(_ tab: TabItem) -> some View {
        WithRuntime(tab.id) { rt in
            HStack(spacing: 5) {
                ProviderLogo(provider: store.provider(of: tab), size: 11).foregroundStyle(tab.id == tabID ? .primary : .secondary)
                Text(Self.state(rt)).font(.system(size: 12, weight: .medium)).foregroundStyle(rt.statusColor ?? .secondary)
                if let stat = stats.stats[tab.id] { Stat(added: stat.added, removed: stat.removed) }
            }
            .fixedSize()
            .onChange(of: rt.statusState) { _, state in if state != .working { stats.poll() } }
            .accessibilityElement(children: .combine)
            .accessibilityLabel("\(store.provider(of: tab).label): \(Self.state(rt))")
        }
    }

    static func state(_ rt: TabRuntime) -> String {
        if rt.exited { return "Stopped" }
        switch rt.shownState {
        case .working: return "Working"
        case .blocked: return "Needs you"
        case .done: return "Done"
        case .error: return "Error"
        case .idle, nil: return "Ready"
        }
    }
}
