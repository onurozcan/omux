import SwiftUI

/// Suggestions fill a draft so the user can add context before sending.
struct SessionStartView: View {
    @EnvironmentObject private var store: Store
    let tabID: UUID?

    var body: some View {
        GeometryReader { frame in
            let compact = frame.size.width < 390 || frame.size.height < 400
            ScrollView {
                VStack(alignment: .leading, spacing: compact ? 12 : 20) {
                    if !compact { WorkspaceMark().frame(width: 38, height: 38) }
                    VStack(alignment: .leading, spacing: 5) {
                        Text(tabID != nil ? "What would you like to work on?" : store.selectedGroup.map { "Start a session in " + $0.name } ?? "Start a session")
                            .font(.system(size: compact ? 17 : 22, weight: .semibold)).tracking(-0.5)
                        if tabID != nil {
                            Text("Choose a prompt to edit, or write your own below.")
                                .font(.system(size: 13)).foregroundStyle(WorkspaceStyle.muted)
                        }
                    }
                    VStack(spacing: 0) {
                        if let id = tabID {
                            ForEach(Self.suggestions) { item in
                                if item.id != Self.suggestions[0].id { divider }
                                action(item.id, item.icon, item.color) {
                                    if store.selectedTabID != id { store.selectedTabID = id }
                                    Self.suggest(item.prompt, in: id)
                                }.help(item.prompt)
                            }
                        } else {
                            action("New session", "plus", WorkspaceStyle.mint) { store.newTab() }
                            divider
                            action("Open a project", "folder", WorkspaceStyle.ice) { store.openFolderPanel() }
                            divider
                            action("Open recent conversation", "clock", WorkspaceStyle.violet) { Sheets.shared.recentSessions = true }
                        }
                    }.workspacePanel(radius: 12)
                }
                .frame(maxWidth: 430, alignment: .leading)
                .padding(compact ? 14 : 26)
                .frame(maxWidth: .infinity, minHeight: frame.size.height)
            }
        }
        .foregroundStyle(WorkspaceStyle.ink).background(WorkspaceStyle.background)
    }

    private var divider: some View { WorkspaceStyle.hairline.frame(height: 1).padding(.leading, 45) }

    struct Suggestion: Identifiable { let id: String, icon: String, color: Color, prompt: String }

    static let suggestions = [
        Suggestion(id: "Explore this project", icon: "map", color: WorkspaceStyle.ice,
                   prompt: "Walk me through this project. Show me where it starts, how the main parts fit together, and how to run it locally."),
        Suggestion(id: "Review my changes", icon: "plusminus", color: WorkspaceStyle.mint,
                   prompt: "Review the current changes for bugs and missing tests. Point to specific files and lines. Don't edit anything yet."),
        Suggestion(id: "Plan a feature", icon: "list.bullet.rectangle", color: WorkspaceStyle.violet,
                   prompt: "Help me plan a feature. Break it into small tasks and suggest how to test each one. The feature is ")
    ]

    /// A second choice takes the place of the first; words of the user's own stay.
    static func suggest(_ prompt: String, in id: UUID) {
        if suggestions.contains(where: { $0.prompt == ComposeDrafts.text[id] }) { ComposeDrafts.text[id] = "" }
        PromptShelf.shared.reuse(prompt, in: id)
    }

    private func action(_ title: String, _ icon: String, _ color: Color, perform: @escaping () -> Void) -> some View {
        Button(action: perform) {
            HStack(spacing: 12) {
                Image(systemName: icon).foregroundStyle(color).frame(width: 19)
                Text(title).fontWeight(.medium)
                Spacer(minLength: 0)
                Image(systemName: tabID == nil ? "arrow.up.right" : "arrow.down.left")
                    .font(.system(size: 11)).foregroundStyle(WorkspaceStyle.faint)
            }.font(.system(size: 13)).padding(.horizontal, 14).frame(minHeight: 44).contentShape(Rectangle())
        }.buttonStyle(StarterButton())
    }

    private struct StarterButton: ButtonStyle {
        @State private var hovering = false
        func makeBody(configuration: Configuration) -> some View {
            configuration.label
                .background(WorkspaceStyle.hover.opacity(configuration.isPressed ? 1 : hovering ? 0.7 : 0), in: RoundedRectangle(cornerRadius: 12))
                .onHover { hovering = $0 }
        }
    }
}
