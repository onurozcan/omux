import SwiftUI

/// Suggestions fill a draft so the user can add context before sending.
struct SessionStartView: View {
    @EnvironmentObject private var store: Store
    let tabID: UUID?
    private var hq: Bool { tabID != nil && store.headquarters?.tab.id == tabID }

    var body: some View {
        GeometryReader { frame in
            let compact = frame.size.width < 390 || frame.size.height < 400
            ScrollView {
                VStack(alignment: .leading, spacing: compact ? 12 : 20) {
                    if !compact { WorkspaceMark().frame(width: 38, height: 38) }
                    VStack(alignment: .leading, spacing: 5) {
                        Text(hq ? "What should HQ check?" : tabID == nil ? "Start a session" : "What would you like to work on?")
                            .font(.system(size: compact ? 18 : 23, weight: .semibold)).tracking(-0.5)
                        if tabID != nil {
                            Text("Choose a prompt to edit, or write your own below.")
                                .font(.system(size: 13)).foregroundStyle(WorkspaceStyle.muted)
                        }
                    }
                    VStack(spacing: 0) {
                        if hq, let id = tabID {
                            suggestion("Summarize activity", "list.bullet", WorkspaceStyle.ice, id,
                                       "Use the omux coordinator tools to summarize activity in connected projects. Don’t make any changes.")
                            divider
                            suggestion("Find blockers", "exclamationmark.bubble", WorkspaceStyle.amber, id,
                                       "Use the omux coordinator tools to list unresolved questions, failed tasks and requests waiting for my approval. Leave decisions to me.")
                            divider
                            suggestion("Plan the next steps", "arrow.triangle.branch", WorkspaceStyle.violet, id,
                                       "Review connected projects with the omux coordinator tools. Suggest the next task for each project and wait for me before delegating.")
                        } else if let id = tabID {
                            suggestion("Explore this project", "map", WorkspaceStyle.ice, id,
                                       "Walk me through this project. Show me where it starts, how the main parts fit together, and how to run it locally.")
                            divider
                            suggestion("Review my changes", "plusminus", WorkspaceStyle.mint, id,
                                       "Review the current changes for bugs and missing tests. Point to specific files and lines. Don't edit anything yet.")
                            divider
                            suggestion("Plan a feature", "list.bullet.rectangle", WorkspaceStyle.violet, id,
                                       "Help me plan a feature. Break it into small tasks and suggest how to test each one. The feature is ")
                        } else {
                            action("New session", "plus", WorkspaceStyle.mint) { store.newTab() }
                            divider
                            action("Open a project", "folder", WorkspaceStyle.ice) { store.openFolderPanel() }
                            divider
                            action("Open recent conversation", "clock", WorkspaceStyle.violet) { store.showRecentSessions = true }
                        }
                    }.workspacePanel(radius: 13)
                    if !hq, let tabID, let group = store.group(containing: tabID) {
                        ViewThatFits(in: .horizontal) {
                            links(group, iconsOnly: false)
                            links(group, iconsOnly: true)
                        }
                    }
                }
                .frame(maxWidth: 430, alignment: .leading)
                .padding(compact ? 14 : 26)
                .frame(maxWidth: .infinity, minHeight: frame.size.height)
            }
        }
        .foregroundStyle(WorkspaceStyle.ink).background(WorkspaceStyle.background)
    }

    private var divider: some View { WorkspaceStyle.hairline.frame(height: 1).padding(.leading, 45) }

    private func suggestion(_ label: String, _ icon: String, _ color: Color, _ id: UUID, _ prompt: String) -> some View {
        action(label, icon, color) {
            if store.foregroundSessionID != id { store.showConversation(id) }
            PromptShelf.shared.reuse(prompt, in: id)
        }.help(prompt)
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

    private func links(_ group: TabGroup, iconsOnly: Bool) -> some View {
        HStack(spacing: 16) {
            ForEach(WorkspacePage.tools) { page in
                Button { store.browse(page, in: group) } label: {
                    HStack(spacing: 6) {
                        Image(systemName: page.icon)
                        if !iconsOnly { Text(page.rawValue) }
                    }.fixedSize()
                }.buttonStyle(.plain).accessibilityLabel(page.rawValue).help("Open project " + page.rawValue.lowercased())
            }
        }.font(.system(size: 12, weight: .medium)).foregroundStyle(WorkspaceStyle.muted)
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
