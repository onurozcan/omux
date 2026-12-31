import AppKit
import OmuxCore
import OmuxHostKit
import SwiftUI

/// Projects: adding and arranging them, and which are at work.
extension Store {
    /// Opens a folder as a new group with one Claude session inside it.
    func openFolder(_ path: String) {
        var isDir: ObjCBool = false
        guard FileManager.default.fileExists(atPath: path, isDirectory: &isDir), isDir.boolValue else { return }
        if let existing = localProject(at: path) {
            newTab(in: existing.id)
            return
        }
        addProject(path)
    }

    private func addProject(_ folder: String) {
        let group = TabGroup(name: (folder as NSString).lastPathComponent, directory: folder, tabs: [TabItem(name: "Session 1")])
        groups.append(group)
        makeTerminal(tab: group.tabs[0], group: group)
        selectedTabID = group.tabs[0].id
    }

    func openFolderPanel() {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canCreateDirectories = true
        panel.canChooseFiles = false
        panel.allowsMultipleSelection = true
        panel.prompt = "Open"
        guard panel.runModal() == .OK else { return }
        panel.urls.forEach { openFolder($0.path) }
    }

    /// Marks a project as in use: an agent reported status. Opening a session or using its shell
    /// doesn't count. The project moves to the top of the sidebar when it is activated: an agent
    /// starts a turn in it while no agent was up in the project, or after an hour without a turn.
    /// So the projects sit in the order they were activated, the latest first. Prompts while the
    /// project is at work don't move it, nor do status ticks during a turn, so the list holds still.
    func touchProject(of id: UUID, activated: Bool, agentWasUp: Bool) {
        guard let group = group(containing: id) else { return }
        let wasActive = isActive(group, ignoring: id)
        if group.forcedIdle { updateGroup(group.id) { $0.forcedIdle = false } }
        var moves = !wasActive
        if activated {
            moves = moves || Self.activates(agentUp: agentWasUp || hasAgentUp(group, ignoring: id), lastTurn: group.lastActive)
            updateGroup(group.id) { $0.lastActive = Date() }
        }
        if moves { moveToTop(group.id) }
    }

    /// A project with no turn for this long counts as activated again by its next one.
    nonisolated static let reactivateAfter: TimeInterval = 3600

    /// Whether a turn starting now activates the project: nothing of the agent was up in it, or
    /// its last turn started over `reactivateAfter` ago (or never).
    nonisolated static func activates(agentUp: Bool, lastTurn: Date?, now: Date = Date()) -> Bool {
        guard let lastTurn else { return true }
        return !agentUp || now.timeIntervalSince(lastTurn) > reactivateAfter
    }

    /// Whether an agent is up in any session of the project other than `ignored`.
    private func hasAgentUp(_ group: TabGroup, ignoring ignored: UUID?) -> Bool {
        group.tabs.contains { tab in
            guard tab.id != ignored, let rt = runtime[tab.id], !rt.exited else { return false }
            return rt.statusState != nil
        }
    }

    /// Pin to Top in a project's menu: the project sits above the projects at work, after any
    /// pinned before it, and never folds into the idle stack. Unpinning leaves it where it is,
    /// counted as just used so it doesn't drop straight into the stack.
    func pin(_ groupID: UUID, _ pinned: Bool) {
        updateGroup(groupID) { $0.pinned = pinned; if !pinned { $0.lastActive = Date() } else { $0.forcedIdle = false } }
        guard pinned, let index = groups.firstIndex(where: { $0.id == groupID }) else { return }
        let last = groups.indices.last { $0 != index && groups[$0].pinned }
        if let offset = Self.offsetJoiningActive(from: index, afterLastActive: last) {
            groups.move(fromOffsets: [index], toOffset: offset)
        }
    }

    /// Move to Active in a project's menu: out of the idle stack, to the top of the projects at work.
    func wake(_ groupID: UUID) {
        updateGroup(groupID) { $0.forcedIdle = false; $0.lastActive = Date() }
        moveToTop(groupID)
    }

    /// Puts an active project first in the sidebar; pinned projects are listed ahead of it regardless.
    private func moveToTop(_ groupID: UUID) {
        guard let index = groups.firstIndex(where: { $0.id == groupID }), isActive(groups[index]) else { return }
        withAnimation(.easeInOut(duration: 0.25)) {
            if index > 0 { groups.move(fromOffsets: [index], toOffset: 0) }
            WorkspaceSettings.shared.layout.raise(groupID)
        }
    }

    /// Where a project at `index` goes to sit right after the last active project (nil when none
    /// is active: the top), as an offset for `move(fromOffsets:toOffset:)`; nil when it is there already.
    nonisolated static func offsetJoiningActive(from index: Int, afterLastActive last: Int?) -> Int? {
        guard let last else { return index == 0 ? nil : 0 }
        if index == last + 1 { return nil }
        return last + 1
    }

    /// When an agent last worked in the project: status events while the app runs, and the
    /// transcripts' modification dates for what happened before. Opening a session doesn't count.
    func lastActivity(_ group: TabGroup) -> Date {
        let files = group.tabs.map { TranscriptDates.shared.date(for: $0) }.compactMap { $0 }.max() ?? .distantPast
        return max(files, group.lastActive ?? .distantPast)
    }

    /// Projects quiet for this long fold into the idle stack.
    static let idleAfter: TimeInterval = 3 * 24 * 3600

    /// A project with something going on, or anything in the last three days: an agent running
    /// or waiting, a program in a shell, a session asking for attention, or recent use.
    /// Selection alone doesn't count, so clicks don't reorder. `ignoring` leaves one session's
    /// runtime out, to ask what the project was before that session's agent spoke up.
    func isActive(_ group: TabGroup, ignoring ignored: UUID? = nil) -> Bool {
        if group.pinned { return true }
        if group.forcedIdle { return false }
        if Date().timeIntervalSince(lastActivity(group)) < Self.idleAfter { return true }
        return group.tabs.contains { tab in
            guard tab.id != ignored, let rt = runtime[tab.id], !rt.exited else { return false }
            return rt.busy || rt.statusState == .working || rt.statusState == .blocked || rt.needsAttention
        }
    }

    /// The same for the projects strip, where an agent that is only open doesn't count: with
    /// sessions resumed at launch, one is open in every project.
    func isAtWork(_ group: TabGroup) -> Bool {
        if group.pinned { return true }
        if group.forcedIdle { return false }
        if Date().timeIntervalSince(lastActivity(group)) < Self.idleAfter { return true }
        return group.tabs.contains { tab in
            guard let rt = runtime[tab.id], !rt.exited else { return false }
            return rt.statusState == .working || rt.statusState == .blocked || rt.needsAttention || rt.busy && !provider(of: tab).isAgent
        }
    }

    /// Where a session's folder is, for what looks at its Git state: the folder itself, or for a
    /// project on another machine, that folder there.
    func gitLocation(of tab: TabItem) -> String? {
        guard let group = group(containing: tab.id), group.isRemote, let host = group.host else { return directory(of: tab) }
        return RemotePath.make(host: host, path: tab.directory ?? group.directory ?? "~")
    }

    /// A project on another machine, with its first session, which sets the machine up if
    /// it isn't and starts the agent there.
    func newRemoteGroup(name: String, host: String, directory: String?, provider: SessionProvider) {
        guard RemoteMachines.isValid(host) else { return }
        var group = TabGroup(name: name.isEmpty ? host : name, directory: directory, tabs: [TabItem(name: "Session 1")])
        group.host = host
        group.provider = provider
        group.command = provider.command
        groups.append(group)
        RemoteMachines.shared.remember(host)
        makeTerminal(tab: group.tabs[0], group: group)
        selectedTabID = group.tabs[0].id
    }

    /// Shows here a session that runs on a machine but isn't open in this omux: one started
    /// by omux on another Mac, say. It goes into a project of that machine and folder, made
    /// if there is none, as a plain terminal on the session as it is.
    func adoptRemoteSession(_ session: SessionInfo, on host: String) {
        guard let id = UUID(uuidString: session.id), tab(id) == nil, RemoteMachines.isValid(host) else { return }
        var item = TabItem(name: session.name, command: "")
        item.id = id
        item.provider = .shell
        item.autoName = false
        if let index = groups.firstIndex(where: { $0.host == host && $0.directory == session.directory }) ?? groups.firstIndex(where: { $0.host == host }) {
            groups[index].tabs.append(item)
            makeTerminal(tab: item, group: groups[index])
        } else {
            var group = TabGroup(name: (session.directory as NSString).lastPathComponent, directory: session.directory, tabs: [item])
            group.host = host
            group.provider = .shell
            group.command = ""
            groups.append(group)
            makeTerminal(tab: item, group: group)
        }
        selectedTabID = id
    }

    /// A project is a folder first: without one there is nothing to make.
    func newGroup() {
        if let folder = Self.chooseFolder(prompt: "Choose the project's folder") { addProject(folder) }
    }

    /// Projects brought over from another app. Their sessions stay stopped, as restored ones do,
    /// until selected or played: a terminal for each of dozens of projects at once isn't wanted.
    func importGroups(_ new: [TabGroup]) {
        // Before the groups are published, so a view looking at a session finds it stopped.
        importStopped(new.flatMap(\.tabs).map(\.id))
        groups.append(contentsOf: new)
    }

    /// Asks for the project's folder when it has none; false when the user cancelled. Projects can
    /// change places while the question is open, so the project is looked up again afterwards.
    func askFolderIfMissing(_ id: UUID, choose: @MainActor (String) -> String? = { Store.chooseFolder(prompt: $0) }) -> Bool {
        guard let group = groups.first(where: { $0.id == id }) else { return false }
        // On another machine none means the home folder there, and this Mac's folders are no answer.
        guard !group.isRemote, (group.directory ?? "").isEmpty else { return true }
        guard let folder = choose("Choose the folder for \(group.name)"),
              let gi = groups.firstIndex(where: { $0.id == id }) else { return false }
        groups[gi].directory = folder
        if groups[gi].name == "Default" || groups[gi].name.hasPrefix("Project ") { groups[gi].name = (folder as NSString).lastPathComponent }
        return true
    }

    static func chooseFolder(prompt: String) -> String? {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canCreateDirectories = true
        panel.canChooseFiles = false
        panel.allowsMultipleSelection = false
        panel.message = prompt
        panel.prompt = "Choose"
        return panel.runModal() == .OK ? panel.url?.path : nil
    }

    func deleteGroup(_ id: UUID, ask: @MainActor (NSAlert) -> NSApplication.ModalResponse = { $0.runModal() }) {
        guard let group = groups.first(where: { $0.id == id }) else { return }
        let running = group.tabs.filter { !(runtime[$0.id]?.exited ?? true) }.count
        let alert = NSAlert()
        alert.messageText = "Delete “\(group.name)”?"
        alert.informativeText = Self.closing(group.tabs.count, running: running) + "The project's files stay where they are."
        alert.addButton(withTitle: "Delete").hasDestructiveAction = true
        alert.addButton(withTitle: "Cancel")
        guard ask(alert) == .alertFirstButtonReturn else { return }
        // The project beside it comes on show before its sessions close, or the selection would go through them.
        let rows = stripProjects.busy + stripProjects.idle
        if selectedGroup?.id == id, let index = rows.firstIndex(where: { $0.id == id }),
           let next = rows.dropFirst(index + 1).first ?? rows.prefix(index).last { switchProject(next) }
        // By its id: projects change places and get sessions while the question is open.
        for tab in groups.first(where: { $0.id == id })?.tabs ?? [] { closeTab(tab.id) }
        groups.removeAll { $0.id == id }
    }

    /// "3 sessions will be closed, 1 of them running. "
    private static func closing(_ count: Int, running: Int) -> String {
        guard count > 0 else { return "" }
        let some = running > 0 && running < count ? ", \(running) of them running" : ""
        return "\(count)\(running == count ? " running" : "") session\(count == 1 ? "" : "s") will be closed\(some). "
    }

    /// How a project of the strip is dragged. A session is dragged as its id alone.
    static let projectDrag = "omux-project:"

    /// What it does to drop `text` on a project of the strip, nil when it can't land there. Another
    /// project takes its place, if both are at work or both idle. A session moves to it, if both
    /// projects are on the same machine: its folder and its program stay where they are.
    func stripDrop(_ text: String, on target: UUID) -> (() -> Void)? {
        if text.hasPrefix(Self.projectDrag) {
            let (busy, idle) = stripProjects
            guard let id = UUID(uuidString: String(text.dropFirst(Self.projectDrag.count))), id != target,
                  [busy, idle].contains(where: { Set($0.map(\.id)).isSuperset(of: [id, target]) }) else { return nil }
            return { self.moveGroup(id, onto: target) }
        }
        guard let id = UUID(uuidString: text), let from = group(containing: id),
              projectsToMove(from: from.id).contains(where: { $0.id == target }) else { return nil }
        return { self.moveTab(id, toGroup: target) }
    }

    /// Drops `groupID` at the position of `targetID`.
    func moveGroup(_ groupID: UUID, onto targetID: UUID) {
        WorkspaceSettings.shared.layout.move(groupID, onto: targetID, groups: groups)
    }

    /// Applies a drag in the flat sidebar list. Moving a project row reorders projects;
    /// moving a session row places it under whichever project row ends up above it.
    func moveRows(_ rows: [SidebarRow], from source: IndexSet, to destination: Int) {
        guard let first = source.first else { return }
        var moved = rows
        moved.move(fromOffsets: source, toOffset: destination)
        switch rows[first] {
        case .group:
            let order = moved.compactMap { row -> UUID? in
                if case .group(let g) = row { return g.id } else { return nil }
            }
            // Projects not in the list (stacked as idle) keep their place after the visible ones.
            let hidden = groups.enumerated().compactMap { order.contains($0.element.id) ? nil : $0.element.id }
            let full = order + hidden
            groups.sort { a, b in (full.firstIndex(of: a.id) ?? 0) < (full.firstIndex(of: b.id) ?? 0) }
        case .shells, .projects, .resting:
            return
        case .tab(let dragged, _), .nested(let dragged, _):
            guard let newIndex = moved.firstIndex(where: { $0.id == dragged.id }),
                  let place = dropPlace(of: dragged.id, in: moved, at: newIndex),
                  let gi = groups.firstIndex(where: { $0.id == place.group }), let loc = location(of: dragged.id) else { return }
            if loc.group != gi {
                guard projectsToMove(from: groups[loc.group].id).contains(where: { $0.id == place.group }) else { return }
                detachPane(dragged.id)
                groups[gi].isCollapsed = false
            }
            let tab = groups[loc.group].tabs.remove(at: loc.tab)
            let above = groups[gi].tabs.firstIndex { $0.id == place.after }
            groups[gi].tabs.insert(tab, at: above.map { $0 + 1 } ?? 0)
        }
    }

    /// Where a session dropped at `index` goes: its project, and the session it comes after, if any.
    /// Rows can't be counted for this: a pinned or archived session has none among them, and a stack
    /// is one for many. nil when it stays where it was.
    private func dropPlace(of id: UUID, in rows: [SidebarRow], at index: Int) -> (group: UUID, after: UUID?)? {
        for row in rows[..<index].reversed() {
            switch row {
            case .group(let group): return (group.id, nil)
            case .tab(let tab, let groupID): return (groupID, tab.id)
            case .shells(let groupID, let tabs, _):
                // A stack is drawn where the first of its shells is, and lists them by their last use.
                let stacked = Set(tabs.map(\.id))
                if stacked.contains(id) { return nil }
                return (groupID, groups.first { $0.id == groupID }?.tabs.first { stacked.contains($0.id) }?.id)
            case .resting(let groupID, let resting):
                // Under the line: before the first of those that don't run.
                let tabs = groups.first { $0.id == groupID }?.tabs.filter { $0.id != id } ?? [], below = Set(resting.map(\.id))
                return (groupID, tabs.prefix { !below.contains($0.id) }.last?.id)
            case .nested, .projects: continue
            }
        }
        // Above every project: into the first one listed. The first one stored may be an idle one far below.
        for case .group(let group) in rows { return (group.id, nil) }
        return nil
    }

    func moveGroup(_ groupID: UUID, by offset: Int) {
        if !oneList {
            // Up and down within its own part of the strip: pinned, at work or idle.
            guard let group = groups.first(where: { $0.id == groupID }) else { return }
            let ordered = stripSection(of: group)
            guard let from = ordered.firstIndex(where: { $0.id == groupID }), ordered.indices.contains(from + offset) else { return }
            moveGroup(groupID, onto: ordered[from + offset].id)
            return
        }
        guard let from = groups.firstIndex(where: { $0.id == groupID }) else { return }
        let to = from + offset
        guard groups.indices.contains(to) else { return }
        groups.swapAt(from, to)
    }

    /// "In one list" in Settings: all projects with their sessions, instead of a strip and one project's.
    var oneList: Bool { UserDefaults.standard.string(forKey: Prefs.sidebarLayout) == "list" }

    /// The projects strip: pinned projects and those at work, then the ones nothing happened in
    /// for days. Dragging orders a part; what a project is doing decides which part it is in.
    var stripProjects: (busy: [TabGroup], idle: [TabGroup]) {
        let rows = WorkspaceSettings.shared.layout.arranged(groups).map { ($0, isAtWork($0)) }
        return (rows.filter(\.1).map(\.0), rows.filter { !$0.1 }.map(\.0))
    }

    /// The same for all projects in one list, where the idle ones come last used first, so the one
    /// you'll come back to is on top.
    var listProjects: (busy: [TabGroup], idle: [TabGroup]) {
        let working = groups.filter { isActive($0) }
        return (working.filter(\.pinned) + working.filter { !$0.pinned },
                groups.filter { !isActive($0) }.sorted { lastActivity($0) > lastActivity($1) })
    }

    /// The projects a project can be moved among.
    func stripSection(of group: TabGroup) -> [TabGroup] {
        let (busy, idle) = stripProjects
        return idle.contains { $0.id == group.id } ? idle : busy.filter { $0.pinned == group.pinned }
    }
}
