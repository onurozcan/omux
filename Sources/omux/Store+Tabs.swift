import OmuxCore
import SwiftUI

/// Sessions: adding, closing, naming, moving and going through them.
extension Store {
    /// The new session's id, or nil when nothing was created right away (worktree sheet, cancelled folder).
    @discardableResult
    func newTab(in groupID: UUID? = nil, command: String? = nil) -> UUID? {
        let target = groupID ?? selectedGroup?.id
        guard let gi = groups.firstIndex(where: { $0.id == target }) ?? groups.indices.first else {
            newGroup()
            return nil
        }
        if command != "", groups[gi].startsInWorktree {
            Sheets.shared.newWorktreeProvider = command.map { SessionProvider.infer(command: $0) }
            Sheets.shared.newWorktreeGroupID = groups[gi].id
            return nil
        }
        var tab = TabItem(name: "", command: command)
        tab.name = groups[gi].nextName(shell: tab.resolvedProvider(in: groups[gi]) == .shell)
        tab.autoName = true
        // An agent needs a project folder; ask for it now rather than opening the shell and waiting.
        let id = groups[gi].id
        if tab.resolvedProvider(in: groups[gi]).isAgent, !askFolderIfMissing(id) { return nil }
        addSession(tab, to: id)
        return tab.id
    }

    /// Adds a ready-made session to a project and starts it. `setup` runs once before the
    /// session's command, which only starts if it succeeds.
    func addSession(_ tab: TabItem, to groupID: UUID, setup: String? = nil, select: Bool = true, fresh: Bool = false) {
        guard let gi = groups.firstIndex(where: { $0.id == groupID }) else { return }
        groups[gi].tabs.append(tab)
        groups[gi].isCollapsed = false
        var command: String?
        if let setup = setup?.trimmingCharacters(in: .whitespacesAndNewlines), !setup.isEmpty {
            if tab.resolvedProvider(in: groups[gi]) == .codex {
                // Codex starts after its app-server connects; the setup runs in front of it then.
                codexSetup[tab.id] = setup
            } else {
                let ready = continuing(tab, in: directory(of: tab) ?? NSHomeDirectory())
                command = Self.afterSetup(setup, startupCommand(tab: ready, group: groups[gi]))
            }
        }
        makeTerminal(tab: tab, group: groups[gi], command: command, fresh: fresh)
        if select { selectedTabID = tab.id }
    }

    func closeTab(_ id: UUID) {
        if closingID == id { closingID = nil }
        PaneCompose.shared.terminalDrafts[id] = nil
        SharedMCP.shared.clearLaunchFile(id)
        closeAgent(id)
        if composerSessions.contains(id) { composerSessions.remove(id) }
        ComposeDrafts.forget(id)
        guard let loc = location(of: id) else { return }
        // Closed here, a remote session is closed there: without this it would run on unseen.
        if let host = groups[loc.group].host, groups[loc.group].isRemote {
            RemoteHost.run("\(RemoteHost.remoteBinary) close \(id.uuidString.lowercased())", on: host)
            RemoteMirrors.shared.forget(tab: id, host: host)
        }
        if let view = terminals.removeValue(forKey: id) {
            killTree(view)
            view.removeFromSuperview()
        }
        forget(id)
        // Only the closed pane goes; its neighbours fill the space and one of them takes the selection.
        let nextPane = detachPane(id)
        cliChildren[id] = nil
        SessionToolbox.shared.forget(id)
        ShellGate.shared.forget(id)
        SessionReviews.shared.dismiss(id)
        for key in cliChildren.keys { cliChildren[key]?.remove(id) }
        Notifier.shared.clear(tabID: id)
        Changes.shared.forgetViewed(tab: id)
        CommitDesk.shared.forget(id)
        GoBackDesk.shared.close(id)
        PromptShelf.shared.clear(id)
        browsers.removeValue(forKey: id)?.close()
        if openAgent?.tabID == id { openAgent = nil }
        if openCodexAgent?.tabID == id { openCodexAgent = nil }
        if openGeminiAgent?.tabID == id { openGeminiAgent = nil }
        ClaudeHooks.shared.forget(id)
        AgentDesk.shared.forget(id)
        BackgroundAgents.shared.forgetGemini(id)
        let place = listedTabs(groups[loc.group]).firstIndex { $0.id == id } ?? 0
        groups[loc.group].tabs.remove(at: loc.tab)
        if selectedTabID == id {
            let siblings = listedTabs(groups[loc.group])
            // With none left the project stays on show, with its start screen.
            if siblings.isEmpty { RailState.shared.shownGroupID = groups[loc.group].id }
            selectedTabID = nextPane ?? (siblings.isEmpty ? nil : siblings[min(place, siblings.count - 1)].id)
        }
    }

    /// Opens a name field for a session or project: on its row, or in its sheet when the row can't be seen.
    func startRenaming(_ id: UUID) {
        if SessionRows.isVisible(id) {
            // Open, the strip of projects lies over the names.
            RailState.shared.open = false
            renamingID = id
        } else if tab(id) != nil {
            Sheets.shared.editingTabID = id
        } else {
            Sheets.shared.editingGroupID = id
        }
    }

    func rename(_ id: UUID, to name: String) {
        let trimmed = name.trimmingCharacters(in: .whitespaces)
        guard !trimmed.isEmpty else { return }
        if let loc = location(of: id) {
            if groups[loc.group].tabs[loc.tab].name != trimmed { CodexManager.shared.rename(id, to: trimmed) }
            groups[loc.group].tabs[loc.tab].name = trimmed
            groups[loc.group].tabs[loc.tab].autoName = false
        } else if let gi = groups.firstIndex(where: { $0.id == id }) {
            groups[gi].name = trimmed
        }
    }

    func updateTab(_ id: UUID, _ mutate: (inout TabItem) -> Void) {
        guard let loc = location(of: id) else { return }
        mutate(&groups[loc.group].tabs[loc.tab])
    }

    func updateGroup(_ id: UUID, _ mutate: (inout TabGroup) -> Void) {
        guard let gi = groups.firstIndex(where: { $0.id == id }) else { return }
        mutate(&groups[gi])
    }

    /// Where a session can move: its folder and its conversation stay on the machine they are on.
    func projectsToMove(from groupID: UUID) -> [TabGroup] {
        guard let from = groups.first(where: { $0.id == groupID }) else { return [] }
        return groups.filter { $0.id != groupID && ($0.host ?? "") == (from.host ?? "") }
    }

    func moveTab(_ id: UUID, toGroup groupID: UUID) {
        guard let loc = location(of: id), let gi = groups.firstIndex(where: { $0.id == groupID }), groups[loc.group].id != groupID else { return }
        detachPane(id)
        let tab = groups[loc.group].tabs.remove(at: loc.tab)
        groups[gi].tabs.append(tab)
        groups[gi].isCollapsed = false
    }

    /// A project's sessions as the sidebar lists them, for what counts or steps through them.
    func listedTabs(_ group: TabGroup) -> [TabItem] {
        oneList ? group.tabs : WorkspaceSettings.shared.layout.listed(group.tabs, selected: selectedTabID, order: runningFirst)
    }

    func selectIndex(_ index: Int) {
        guard let tabs = selectedGroup.map(listedTabs), tabs.indices.contains(index) else { return }
        selectedTabID = tabs[index].id
    }

    /// Down or up the list, and from project to project as the sidebar has them.
    func selectRelative(_ offset: Int) {
        let (busy, idle) = oneList ? listProjects : stripProjects
        let tabs = (busy + idle).flatMap(listedTabs).map(\.id)
        guard !tabs.isEmpty else { return }
        selectedTabID = tabs[ThreadOrder.step(offset, from: selectedTabID.flatMap(tabs.firstIndex(of:)), of: tabs.count)]
    }
}
