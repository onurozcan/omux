import SwiftUI

/// Navigation, section labels and sessions share one icon and text column.
/// The plain list already reserves the outer gutter around the rows.
enum ProjectSidebarLayout {
    static let padding: CGFloat = 8
    static let icon: CGFloat = 16
    static let gap: CGFloat = 6
    static let action: CGFloat = 24
    static let label = padding + icon + gap

    static func insets() -> EdgeInsets { EdgeInsets(top: 3, leading: 0, bottom: 3, trailing: 0) }
}

struct SessionOrganization: View {
    @ObservedObject private var settings = WorkspaceSettings.shared
    @AppStorage(Prefs.sidebarLayout) private var layout = "rail"
    let tab: TabItem

    var body: some View {
        // All projects in one list have no Pinned and Archived sections.
        let sections = layout == "rail", archived = settings.layout.archived.contains(tab.id)
        if sections {
            Button(settings.layout.pinned.contains(tab.id) ? "Unpin Session" : "Pin Session") {
                settings.layout.togglePin(tab.id)
            }
        }
        // One archived before the layout was changed can still be brought back: ⌃Tab passes it over.
        if sections || archived {
            Button(archived ? "Restore to Sessions" : "Archive Session") {
                settings.layout.toggleArchive(tab.id)
            }.help("Archiving hides the row and keeps the session running.")
            Divider()
        }
    }
}

private struct SidebarSection: View {
    @ObservedObject private var settings = WorkspaceSettings.shared
    let title: String
    var count: Int?
    var add: (() -> Void)?
    var body: some View {
        HStack(spacing: 4) {
            Button {
                if !settings.layout.collapsed.insert(title).inserted { settings.layout.collapsed.remove(title) }
            } label: {
                HStack(spacing: ProjectSidebarLayout.gap) {
                    Image(systemName: settings.layout.collapsed.contains(title) ? "chevron.right" : "chevron.down")
                        .font(.system(size: 9, weight: .semibold)).frame(width: ProjectSidebarLayout.icon)
                    Text(title).font(.system(size: 12, weight: .semibold))
                    if let count { Text(String(count)).font(.caption.monospacedDigit()).foregroundStyle(.secondary) }
                    Spacer(minLength: 0)
                }.frame(height: 26).contentShape(Rectangle())
            }.buttonStyle(.plain)
            if let add {
                Button(action: add) { Image(systemName: "plus") }
                    .buttonStyle(IconButtonStyle(size: ProjectSidebarLayout.action)).named("New session")
            }
        }.foregroundStyle(.secondary).padding(.horizontal, ProjectSidebarLayout.padding)
    }
}

struct WorkspaceNavigation: View {
    @EnvironmentObject private var store: Store
    @ObservedObject private var settings = WorkspaceSettings.shared
    @AppStorage("railShowNames") private var names = false
    let group: TabGroup?

    var body: some View {
        // Each a row of the list.
        Group {
            if let group {
                HStack(spacing: 4) {
                    if store.renamingID == group.id {
                        // Another project's field is another field, and what was typed in this one stays its own.
                        RenameField(id: group.id, initial: group.name).id(group.id)
                    } else {
                        Menu {
                            ForEach(settings.layout.arranged(store.groups)) { item in
                                Button(item.name) { store.switchProject(item) }
                            }
                            Divider()
                            Button("Open Folder…") { store.openFolderPanel() }
                            Button("New Project…") { store.newGroup() }
                        } label: {
                            HStack(spacing: 4) {
                                Text(group.name).font(.system(size: 15, weight: .semibold)).lineLimit(1)
                                    .foregroundStyle(WorkspaceStyle.ink)
                                Image(systemName: "chevron.down").font(.system(size: 10, weight: .medium))
                                    .foregroundStyle(.secondary).frame(width: 22).accessibilityHidden(true)
                            }.frame(height: 26).contentShape(Rectangle())
                        }.menuStyle(.button).buttonStyle(.plain).menuIndicator(.hidden)
                            .help("Switch project" + (group.directory.map { "\n" + $0 } ?? ""))
                            .accessibilityLabel(group.name).accessibilityHint("Switch project")
                    }
                    if group.isRemote { Image(systemName: "network").help(group.host ?? "Remote project") }
                    if group.skipPermissions && group.provider == .claude {
                        Image(systemName: "shield.slash.fill").foregroundStyle(Palette.needs).help("Claude skips permission prompts")
                    }
                    Spacer(minLength: 0)
                    Menu {
                        Button("Edit Project…") { Sheets.shared.editingGroupID = group.id }
                        Toggle("Keep project names visible", isOn: $names)
                    } label: { Image(systemName: "slider.horizontal.3").frame(width: ProjectSidebarLayout.action, height: 24) }
                            .menuStyle(.button).buttonStyle(.plain).menuIndicator(.hidden)
                        .foregroundStyle(.secondary).fixedSize().help("Customize sidebar for " + group.name)
                        .accessibilityLabel("Customize sidebar for " + group.name)
                }.padding(.horizontal, ProjectSidebarLayout.padding).frame(height: 32).padding(.top, 9).padding(.bottom, 2)
                    .foregroundStyle(WorkspaceStyle.ink)
                    .background(SessionRows.Marker(id: group.id))
                    .contentShape(Rectangle()).contextMenu { GroupMenu(group: group) }
                WorkspaceSessionLinks(group: group, archive: false)
                SidebarSection(title: "Sessions", add: { store.newTab(in: group.id) })
                if group.tabs.isEmpty {
                    Button("New session", systemImage: "plus") { store.newTab(in: group.id) }
                        .buttonStyle(PromptButtonStyle()).padding(.horizontal, 7)
                }
            } else {
                Button("Open project", systemImage: "folder.badge.plus") { store.openFolderPanel() }
                    .buttonStyle(PromptButtonStyle()).padding(6).padding(.top, 9)
            }
        }
    }
}

struct WorkspaceSessionLinks: View {
    @ObservedObject private var settings = WorkspaceSettings.shared
    let group: TabGroup
    let archive: Bool

    var body: some View {
        let layout = settings.layout
        if archive {
            section("Archived", tabs: group.tabs.filter { layout.archived.contains($0.id) })
        } else {
            section("Pinned", tabs: group.tabs.filter { layout.pinned.contains($0.id) })
        }
    }

    @ViewBuilder private func section(_ title: String, tabs: [TabItem]) -> some View {
        if !tabs.isEmpty {
            SidebarSection(title: title, count: tabs.count)
            if !settings.layout.collapsed.contains(title) {
                ForEach(tabs) { SessionRow(tab: $0, groupID: group.id) }
            }
        }
    }
}
