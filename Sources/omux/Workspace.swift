import SwiftUI
import OmuxCore

/// Presentation preferences only. Archiving a session never closes the terminal.
struct WorkspaceLayout: Codable, Equatable {
    var pinned: Set<UUID> = []
    var archived: Set<UUID> = []
    var recent: [UUID] = []
    var collapsed: Set<String> = []
    var order: [UUID] = []

    /// Background output must not displace the session the user last visited.
    func lastSession(in group: TabGroup, selected: UUID?, remembered: UUID?, runtime: [UUID: TabRuntime]) -> UUID? {
        let ids = group.tabs.map(\.id).filter { !archived.contains($0) }
        guard !ids.isEmpty else { return nil }
        if let selected, ids.contains(selected) { return selected }
        if let remembered, ids.contains(remembered) { return remembered }
        let available = Set(ids)
        if let previous = recent.first(where: available.contains) { return previous }
        return ids.max { (runtime[$0]?.lastActivity ?? .distantPast) < (runtime[$1]?.lastActivity ?? .distantPast) }
    }

    /// A project's sessions in the order its list has them: pinned ones, then the others. An archived
    /// one is left out unless it is the open one: that comes last, as in the list.
    func listed(_ tabs: [TabItem], selected: UUID?, order: ([TabItem]) -> [TabItem] = { $0 }) -> [TabItem] {
        tabs.filter { pinned.contains($0.id) }
            + order(tabs.filter { !pinned.contains($0.id) && !archived.contains($0.id) })
            + tabs.filter { archived.contains($0.id) && $0.id == selected }
    }

    mutating func visit(_ id: UUID) {
        guard recent.first != id else { return }
        recent.removeAll { $0 == id }
        recent.insert(id, at: 0)
        if recent.count > 100 { recent.removeLast() }
    }

    mutating func togglePin(_ id: UUID) {
        archived.remove(id)
        if !pinned.insert(id).inserted { pinned.remove(id) }
    }

    mutating func toggleArchive(_ id: UUID) {
        pinned.remove(id)
        if !archived.insert(id).inserted { archived.remove(id) }
    }

    func arranged(_ groups: [TabGroup]) -> [TabGroup] {
        let lookup = Dictionary(uniqueKeysWithValues: groups.map { ($0.id, $0) })
        var listed = Set<UUID>()
        let sorted = order.compactMap { listed.insert($0).inserted ? lookup[$0] : nil }
            + groups.filter { !listed.contains($0.id) }
        return sorted.filter(\.pinned) + sorted.filter { !$0.pinned }
    }

    /// A drag stays on its own side of the pinned divider.
    mutating func move(_ id: UUID, onto target: UUID, groups: [TabGroup]) {
        var rows = arranged(groups)
        guard let a = rows.firstIndex(where: { $0.id == id }),
              let b = rows.firstIndex(where: { $0.id == target }), a != b else { return }
        let count = rows.prefix(while: \.pinned).count
        let dest = rows[a].pinned ? min(b, count - 1) : max(b, count)
        guard dest != a else { return }
        rows.insert(rows.remove(at: a), at: dest)
        order = rows.map(\.id)
    }

    /// An activated project goes first in an order made by dragging too: a drag places a project,
    /// it doesn't hold all of them where they were.
    mutating func raise(_ id: UUID) {
        guard !order.isEmpty, order.first != id else { return }
        order.removeAll { $0 == id }
        order.insert(id, at: 0)
    }

    mutating func prune(groups: [TabGroup]) {
        let ids = Set(groups.map(\.id)), tabs = Set(groups.flatMap { $0.tabs.map(\.id) })
        pinned.formIntersection(tabs)
        archived.formIntersection(tabs)
        recent.removeAll { !tabs.contains($0) }
        order.removeAll { !ids.contains($0) }
    }
}

@MainActor
final class WorkspaceSettings: ObservableObject {
    static let shared = WorkspaceSettings()
    private let key = "workspaceLayout.v1"
    var layout: WorkspaceLayout {
        willSet {
            // Which sessions were visited last only counts once the selection moves, and that draws
            // the project list by itself: noting it here drew the whole list a second time.
            var drawn = newValue
            drawn.recent = layout.recent
            if drawn != layout { objectWillChange.send() }
        }
        didSet {
            if oldValue != layout, let data = try? JSONEncoder().encode(layout) {
                UserDefaults.standard.set(data, forKey: key)
            }
        }
    }

    private init() {
        layout = UserDefaults.standard.data(forKey: key)
            .flatMap { try? JSONDecoder().decode(WorkspaceLayout.self, from: $0) } ?? WorkspaceLayout()
    }
}

extension TabGroup {
    /// A name none of its sessions has: "Session 3", and for a shell "Shell", then "Shell 2".
    func nextName(shell: Bool = false) -> String {
        let taken = Set(tabs.map(\.name))
        return ((shell ? 1 : tabs.count + 1)...).lazy.map { shell ? $0 == 1 ? "Shell" : "Shell \($0)" : "Session \($0)" }.first { !taken.contains($0) }!
    }

    /// New sessions start in a worktree of their own. This Mac's Git makes it, so never for a
    /// project on another machine, whatever is saved with it.
    var startsInWorktree: Bool { useWorktrees && !isRemote }

    /// The project's folder, when it is on this Mac.
    var localFolder: String? {
        guard !isRemote, let directory, !directory.isEmpty else { return nil }
        return (directory as NSString).expandingTildeInPath
    }
}

extension TabRuntime {
    /// It asks something, and goes on only with an answer.
    var needsDecision: Bool { shownState == .blocked || statusKind == "optionalQuestion" }

    /// Something happened in it that the user hasn't seen, such as the end of a turn. What it asks,
    /// a failure and work in progress have marks of their own.
    var hasNews: Bool { needsAttention && !needsDecision && shownState != .working && shownState != .error }

    /// Return in a terminal dialog can approve a change or select a default.
    var hasInputDialog: Bool {
        statusState == .blocked && (provider == .codex || provider == .claude)
    }

    var awaitsQuestion: Bool {
        statusKind == "optionalQuestion" || statusState == .blocked &&
            (statusKind == "question" || statusDetail?.hasPrefix("approve AskUserQuestion:") == true)
    }
}

/// What a project's sessions are up to, for its dot in the strip and its heading in the list.
struct SessionCounts {
    let waiting, failed, working, news: Int

    init(_ sessions: [TabRuntime]) {
        waiting = sessions.filter(\.needsDecision).count
        failed = sessions.filter { $0.shownState == .error }.count
        working = sessions.filter { $0.shownState == .working && !$0.needsDecision }.count
        news = sessions.filter(\.hasNews).count
    }

    /// The most pressing of them, in words and as a color.
    var first: (text: String, color: Color)? {
        if waiting > 0 { ("\(waiting) waiting", Palette.needs) }
        else if failed > 0 { ("\(failed) failed", Palette.error) }
        else if working > 0 { ("\(working) working", Palette.working) }
        else if news > 0 { ("\(news) new", Palette.done) }
        else { nil }
    }
}

extension Store {
    /// Goes back to the project's last session. A project without one to show opens on its start
    /// screen, with nothing started in it.
    func switchProject(_ project: TabGroup) {
        // A menu can outlive a move or close. Resolve its project against the current tabs.
        guard let group = groups.first(where: { $0.id == project.id }) else { return }
        let rail = RailState.shared, layout = WorkspaceSettings.shared.layout
        HomeState.shared.leave()
        rail.shownGroupID = group.id
        rail.open = false
        selectedTabID = layout.lastSession(in: group, selected: visibleSelection?.tab, remembered: rail.lastSession(in: group.id) ?? selectedTabID, runtime: runtime)
    }

    /// The notes of a project, beside its last session.
    func openNotes(of project: TabGroup) {
        switchProject(project)
        SessionInspector.shared.select(project.id)
        showPanel(.notes)
    }
}
