import Foundation

/// Sessions arranged together in the main area. Most canvases show while their selected session
/// is one of their panes, as a project's panes always did; one opened in a new tab also has a tab
/// of its own over the main area and stays there until it is closed. Sessions of any project can
/// share a canvas, and a session is on one canvas at most.
struct PaneCanvas: Equatable, Identifiable {
    var id = UUID()
    var layout: PaneLayout
    /// Has a tab of its own over the main area.
    var isTab = false
    /// The pane selected on it last, to go back to when its tab is picked.
    var focus: UUID?

    /// A canvas without a tab is there to put two or more sessions side by side; a tab holds one too.
    var isWorthKeeping: Bool { isTab || layout.ids.count > 1 }

    /// The pane to show when the canvas is picked: the one selected there last, else the first.
    var front: UUID? { focus.flatMap { layout.contains($0) ? $0 : nil } ?? layout.ids.first }
}

extension Array where Element == PaneCanvas {
    func index(containing id: UUID) -> Int? { firstIndex { $0.layout.contains(id) } }

    /// `id` taken off the canvas it is on. A canvas left with nothing worth keeping goes.
    func removing(_ id: UUID) -> [PaneCanvas] {
        compactMap { canvas in
            guard canvas.layout.contains(id) else { return canvas }
            guard let rest = canvas.layout.removing(id) else { return nil }
            var next = canvas
            next.layout = rest
            if next.focus == id { next.focus = rest.ids.first }
            return next.isWorthKeeping ? next : nil
        }
    }

    /// Only sessions that exist, each on the first canvas that has it, and only the canvases
    /// with something left worth keeping.
    func keeping(_ exists: (UUID) -> Bool) -> [PaneCanvas] {
        var seen = Set<UUID>()
        return compactMap { canvas in
            guard let live = canvas.layout.keeping({ exists($0) && !seen.contains($0) }) else { return nil }
            seen.formUnion(live.ids)
            var next = canvas
            next.layout = live
            if let focus = next.focus, !live.contains(focus) { next.focus = live.ids.first }
            return next.isWorthKeeping ? next : nil
        }
    }

    /// The canvases from before there were tabs: each project's panes, in the order of the projects.
    static func from(layouts: [String: PaneLayout], groups: [TabGroup]) -> [PaneCanvas] {
        groups.compactMap { group in layouts[group.id.uuidString].map { PaneCanvas(layout: $0) } }
    }

    /// What a build from before tabs reads: the panes of each canvas without a tab that holds
    /// one project's sessions only, by project. A tab, or panes of several projects, it can't show.
    func layoutsByProject(_ groups: [TabGroup]) -> [String: PaneLayout] {
        var layouts: [String: PaneLayout] = [:]
        for canvas in self where !canvas.isTab && canvas.layout.ids.count > 1 {
            let projects = Set(canvas.layout.ids.compactMap { id in groups.first { $0.tabs.contains { $0.id == id } }?.id })
            guard projects.count == 1, let project = projects.first, layouts[project.uuidString] == nil else { continue }
            layouts[project.uuidString] = canvas.layout
        }
        return layouts
    }
}

/// Saved in workspace.json as {"id": …, "layout": …, "tab": true, "focus": …}.
extension PaneCanvas: Codable {
    private enum Keys: String, CodingKey { case id, layout, tab, focus }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: Keys.self)
        id = (try? c.decodeIfPresent(UUID.self, forKey: .id)) ?? UUID()
        layout = try c.decode(PaneLayout.self, forKey: .layout)
        isTab = (try? c.decodeIfPresent(Bool.self, forKey: .tab)) ?? false
        focus = try? c.decodeIfPresent(UUID.self, forKey: .focus)
    }

    func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: Keys.self)
        try c.encode(id, forKey: .id)
        try c.encode(layout, forKey: .layout)
        if isTab { try c.encode(true, forKey: .tab) }
        try c.encodeIfPresent(focus, forKey: .focus)
    }
}
