import SwiftUI

// What the strip of projects (`WorkspaceRail`) shows, and its place at the window's edge while
// the session list is closed.

/// What the rail shows and whether it is open. Shared, because the rail has two homes: beside
/// the session list in the sidebar, and on its own at the window's edge when the list is closed.
@MainActor
final class RailState: ObservableObject {
    static let shared = RailState()
    /// The project the list shows. It follows the selected session, and a click on the strip
    /// moves it, also to a project with no sessions to select.
    @Published var shownGroupID: UUID?
    /// Open under the pointer, lying over what is beside it.
    @Published var open = false

    private static let lastKey = "railLastSession"
    /// Per project, the session that was on show when the project was last left: kept across
    /// launches, so coming back to a project comes back to where you were in it.
    private var last: [String: String] = UserDefaults.standard.dictionary(forKey: RailState.lastKey) as? [String: String] ?? [:]

    /// Project-level views follow the rail even when the project has no session to select.
    func shownGroup(in groups: [TabGroup]) -> TabGroup? {
        groups.first { $0.id == shownGroupID } ?? groups.first
    }

    /// The selection moved: its project is the one on show, and it is that project's last session.
    func noteSelection(in store: Store) {
        guard let tab = store.selectedTabID, let group = store.selectedGroup else { return }
        if shownGroupID != group.id { shownGroupID = group.id }
        if WorkspaceSettings.shared.layout.recent.first != tab {
            WorkspaceSettings.shared.layout.visit(tab)
        }
        guard last[group.id.uuidString] != tab.uuidString else { return }
        last[group.id.uuidString] = tab.uuidString
        UserDefaults.standard.set(last, forKey: Self.lastKey)
    }

    func lastSession(in project: UUID) -> UUID? {
        last[project.uuidString].flatMap(UUID.init(uuidString:))
    }
}

/// The strip by itself, for when the session list is closed: it stays at the window's edge.
struct StandaloneRail: View {
    @ObservedObject private var state = RailState.shared
    let theme: Theme
    /// Wider at Home while the projects' names stay visible.
    var width = WorkspaceStyle.railWidth

    var body: some View {
        ZStack(alignment: .leading) {
            if state.open {
                // Whatever misses the strip lands here, not on the session behind it.
                Color.black.opacity(0.001).onTapGesture { state.open = false }
            }
            VStack(alignment: .leading, spacing: 0) {
                // As the header beside it: the window's buttons are wider than the strip.
                Color.clear.workspaceHeader().frame(width: width)
                WorkspaceRail()
                WorkspaceFooter(theme: theme, compact: width == WorkspaceStyle.railWidth, named: false).frame(width: width)
                    .overlay(alignment: .trailing) { WorkspaceStyle.hairline.frame(width: 1) }
            }.frame(width: width, alignment: .leading)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
    }
}
