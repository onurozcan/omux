import SwiftUI

/// The panes: several sessions of a project side by side.
extension Store {
    /// What the main area shows: the split while the selected session is in it, else the selected one.
    var shownIDs: [UUID] {
        guard let shown = shownLayout else { return selectedTabID.map { [$0] } ?? [] }
        return shown.ids
    }

    // Older workspaces could retain a pane after its session moved to another
    // project. Keep only this project's sessions, once each, in reading order.
    func projectLayout(_ saved: PaneLayout?, in group: TabGroup) -> PaneLayout? {
        guard let saved else { return nil }
        var members = Set(group.tabs.map(\.id))
        guard let live = saved.keeping({ members.remove($0) != nil }), live.ids.count > 1 else { return nil }
        return live
    }

    func restoreLayouts(_ saved: [String: PaneLayout]) {
        for (key, layout) in saved {
            guard let gid = UUID(uuidString: key), let group = groups.first(where: { $0.id == gid }),
                  let live = projectLayout(layout, in: group) else { continue }
            layouts[gid] = live
        }
    }

    /// The project's layout, even when this particular session is shown alone.
    func layout(near id: UUID) -> PaneLayout? {
        guard let group = group(containing: id) else { return nil }
        return projectLayout(layouts[group.id], in: group)
    }

    private func setLayout(_ new: PaneLayout?, near id: UUID) {
        guard let gid = group(containing: id)?.id else { return }
        if let new, new.ids.count > 1 {
            layouts[gid] = new
        } else {
            if let maximizedID, layouts[gid]?.contains(maximizedID) == true { self.maximizedID = nil }
            layouts[gid] = nil
        }
    }

    /// The arrangement on screen, or nil for the selected session alone.
    var shownLayout: PaneLayout? {
        guard let selected = selectedTabID, let live = layout(near: selected),
              live.ids.count > 1, live.contains(selected), maximizedID != selected else { return nil }
        return live
    }

    /// Whether the single pane on screen is a maximized member of its project's panes.
    var isMaximized: Bool {
        guard let selected = selectedTabID, maximizedID == selected, let live = layout(near: selected) else { return false }
        return live.ids.count > 1 && live.contains(selected)
    }

    /// Splits `id`'s pane and puts `other` beside (horizontal) or below it (vertical), or
    /// before it (left, above) with `before`. Both must be sessions of the same project; the
    /// project's existing panes are kept, and `id` joins them first if it wasn't among them.
    func splitPane(_ id: UUID, with other: UUID, axis: Axis, before: Bool = false) {
        guard id != other, let gid = group(containing: id)?.id, group(containing: other)?.id == gid else { return }
        var current = layout(near: id) ?? .session(id)
        if current.contains(other) { current = current.removing(other) ?? .session(id) }
        if !current.contains(id) {
            // A session shown on its own joins the project's panes as a new column.
            let share = min(max(1 / Double(current.ids.count + 1), 0.25), 0.5)
            current = .split(axis: .horizontal, fraction: 1 - share, first: current, second: .session(id))
        }
        guard current.ids.count < PaneLayout.maxPanes else { return Self.sayPanesFull() }
        // Halving a pane that is already small gives two unusable ones: then the new pane
        // becomes a column or row of the whole layout, with a fair share of it.
        let size = paneSizes[id] ?? CGSize(width: CGFloat.greatestFiniteMagnitude, height: CGFloat.greatestFiniteMagnitude)
        let room = axis == .horizontal ? size.width : size.height
        let needed = 2 * (axis == .horizontal ? Self.comfortablePane.width : Self.comfortablePane.height)
        let new: PaneLayout
        if room < needed, current.ids.count > 1 {
            let share = min(max(1 / Double(current.ids.count + 1), 0.25), 0.5)
            new = before ? .split(axis: axis, fraction: share, first: .session(other), second: current)
                         : .split(axis: axis, fraction: 1 - share, first: current, second: .session(other))
        } else {
            new = current.splitting(id, with: other, axis: axis, before: before)
        }
        setLayout(new, near: id)
        maximizedID = nil
        selectedTabID = other
    }

    /// A session dropped on `edge` of `target`'s pane: moved there if it's among the panes,
    /// otherwise added there from the sidebar. Only within one project.
    func dropSession(_ id: UUID, on target: UUID, edge: Edge) {
        guard let gid = group(containing: id)?.id, group(containing: target)?.id == gid else {
            Self.showError("Panes hold one project", "Sessions of different projects can't share the window.")
            return
        }
        if id == target {
            // Picking a session up in the sidebar selects it, so the main area shows it alone and
            // the drop lands on itself: that means "put me on the project's canvas", on that side.
            guard let canvas = layout(near: id), !canvas.contains(id) else { return }
            let axis: Axis = (edge == .leading || edge == .trailing) ? .horizontal : .vertical
            let share = min(max(1 / Double(canvas.ids.count + 1), 0.25), 0.5)
            guard canvas.ids.count < PaneLayout.maxPanes else { return Self.sayPanesFull() }
            let before = edge == .leading || edge == .top
            setLayout(before ? .split(axis: axis, fraction: share, first: .session(id), second: canvas)
                             : .split(axis: axis, fraction: 1 - share, first: canvas, second: .session(id)), near: id)
            maximizedID = nil
            selectedTabID = id
            return
        }
        if layout(near: id)?.contains(id) == true { movePane(id, to: target, edge: edge); return }
        let axis: Axis = (edge == .leading || edge == .trailing) ? .horizontal : .vertical
        splitPane(target, with: id, axis: axis, before: edge == .leading || edge == .top)
    }

    private static func sayPanesFull() {
        showError("Up to \(PaneLayout.maxPanes) sessions in the window", "Close a pane first.")
    }

    func resizePane(path: [Bool], fraction: Double) {
        guard let selected = selectedTabID, let current = layout(near: selected) else { return }
        setLayout(current.resizing(path, to: fraction), near: selected)
    }

    /// A new shell in the same folder as `id`'s session, placed beside or below it.
    func splitWithShell(_ id: UUID, axis: Axis) {
        guard let tab = tab(id), let group = group(containing: id) else { return }
        // Before the shell is made, which would be left over. A session that isn't among the panes joins them first.
        let panes = Set(layout(near: id)?.ids ?? []).union([id])
        guard panes.count < PaneLayout.maxPanes else { return Self.sayPanesFull() }
        let shell = Self.shell(beside: tab, in: group)
        addSession(shell, to: group.id, select: false)
        splitPane(id, with: shell.id, axis: axis)
    }

    /// Its folder stays as it is saved: on another machine "~" is the home folder there.
    nonisolated static func shell(beside tab: TabItem, in group: TabGroup) -> TabItem {
        var shell = TabItem(name: group.nextName(shell: true), directory: tab.directory, command: "")
        shell.provider = .shell
        return shell
    }

    /// Moves `id` to `edge` of `target`'s pane.
    func movePane(_ id: UUID, to target: UUID, edge: Edge) {
        guard let current = layout(near: id), current.contains(id), current.contains(target) else { return }
        setLayout(current.moving(id, to: target, edge: edge), near: id)
        maximizedID = nil
        selectedTabID = id
    }

    /// Selects the pane across `edge` of the selected one; it takes keyboard focus as on a click.
    /// Nothing happens with one pane on screen, a maximized one included, since there is no
    /// neighbour in sight to go to.
    func focusPane(toward edge: Edge) {
        guard let selected = selectedTabID, let next = shownLayout?.neighbour(of: selected, toward: edge) else { return }
        selectedTabID = next
    }

    func maximize(_ id: UUID) {
        selectedTabID = id
        maximizedID = id
    }

    func restoreSplit() { maximizedID = nil }

    /// Takes a session out of its project's panes, or lets one shown alone join them. Without
    /// panes yet, the session used last comes beside it.
    func toggleSplit(_ id: UUID) {
        if let panes = layout(near: id) {
            if panes.contains(id) { removeFromSplit(id) } else { dropSession(id, on: id, edge: .trailing) }
        } else if let other = lastUsed(beside: id) {
            splitPane(other, with: id, axis: .horizontal, before: true)
        }
    }

    /// The other session of its project that was used last.
    func lastUsed(beside id: UUID) -> UUID? {
        let others = Set(group(containing: id)?.tabs.map(\.id) ?? []).subtracting([id])
        return recentThreads.first(where: others.contains)
    }

    func removeFromSplit(_ id: UUID) {
        guard let next = detachPane(id), selectedTabID == id else { return }
        selectedTabID = next
    }

    /// Moving a session also detaches its pane, but keeps the moved session selected.
    @discardableResult func detachPane(_ id: UUID) -> UUID? {
        guard let current = layout(near: id), current.contains(id) else { return nil }
        let remaining = current.removing(id)
        setLayout(remaining, near: id)
        if maximizedID == id { maximizedID = nil }
        // Capture the sole survivor even when setLayout discarded the collapsed split.
        return remaining?.ids.first
    }

    /// Evens out the selected project's panes.
    func tidyPanes() {
        guard let gid = selectedGroup?.id, let current = layouts[gid] else { return }
        layouts[gid] = current.balanced
    }

    /// Clears the selected project's panes.
    func clearSplit() {
        if let gid = selectedGroup?.id { layouts[gid] = nil }
        maximizedID = nil
    }
}
