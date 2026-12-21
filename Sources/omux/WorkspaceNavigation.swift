import SwiftUI

/// Navigation, section labels and sessions share one icon and text column.
/// The plain list already reserves the outer gutter around the rows.
enum ProjectSidebarLayout {
    static let padding: CGFloat = 8
    static let icon: CGFloat = 16
    static let gap: CGFloat = 6
    static let action: CGFloat = 24
    static let label = padding + icon + gap

    static func insets(top: CGFloat = 3, bottom: CGFloat = 3) -> EdgeInsets {
        EdgeInsets(top: top, leading: 0, bottom: bottom, trailing: 0)
    }
}

struct SessionOrganization: View {
    @ObservedObject private var settings = WorkspaceSettings.shared
    let tab: TabItem

    var body: some View {
        Button(settings.layout.pinned.contains(tab.id) ? "Unpin Session" : "Pin Session") {
            settings.layout.togglePin(tab.id)
        }
        Button(settings.layout.archived.contains(tab.id) ? "Restore to Sessions" : "Archive Session") {
            settings.layout.toggleArchive(tab.id)
        }.help("Archiving hides the row and keeps the session running.")
        Divider()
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
                    Text(title).font(.system(size: 11.5, weight: .semibold))
                    if let count { Text(String(count)).font(.caption.monospacedDigit()).foregroundStyle(.tertiary) }
                    Spacer(minLength: 0)
                }.frame(height: 26).contentShape(Rectangle())
            }.buttonStyle(.plain)
            if let add {
                Button(action: add) { Image(systemName: "plus") }
                    .buttonStyle(IconButtonStyle(size: ProjectSidebarLayout.action)).help("New session")
            }
        }.foregroundStyle(.secondary).padding(.horizontal, ProjectSidebarLayout.padding)
    }
}

struct WorkspaceNavigation: View {
    @EnvironmentObject private var store: Store
    @ObservedObject private var home = HomeState.shared
    @ObservedObject private var settings = WorkspaceSettings.shared
    @AppStorage("railShowNames") private var names = false
    let group: TabGroup?
    let rail: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            if let group {
                HStack(spacing: 4) {
                    if store.renamingID == group.id {
                        RenameField(initial: group.name) { store.rename(group.id, to: $0) }
                    } else {
                        Button { store.switchProject(group) } label: {
                            Text(group.name).font(.system(size: 14, weight: .semibold)).lineLimit(1)
                                .foregroundStyle(WorkspaceStyle.ink)
                                .frame(height: 26).contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .help("Open project" + (group.directory.map { "\n" + $0 } ?? ""))
                        .accessibilityLabel(group.name).accessibilityHint("Open the last session or Home")
                        Menu {
                            ForEach(settings.layout.arranged(store.groups)) { item in
                                Button(item.name) { store.switchProject(item) }
                            }
                            Divider()
                            Button("Open Folder…") { store.openFolderPanel() }
                            Button("New Project…") { store.newGroup() }
                        } label: {
                            Image(systemName: "chevron.down").font(.system(size: 10, weight: .medium))
                                .foregroundStyle(.secondary).frame(width: 22, height: 24).contentShape(Rectangle())
                        }.menuStyle(.button).buttonStyle(.plain).menuIndicator(.hidden).fixedSize()
                            .accessibilityLabel("Switch project").help("Switch project")
                    }
                    if group.isRemote { Image(systemName: "network").help(group.host ?? "Remote project") }
                    if group.skipPermissions && group.provider == .claude {
                        Image(systemName: "shield.slash.fill").foregroundStyle(Palette.needs).help("Claude skips permission prompts")
                    }
                    Spacer(minLength: 0)
                    Menu {
                        Button("Edit Project and Icon…") { store.editingGroupID = group.id }
                        if rail { Toggle("Keep project names visible", isOn: $names) }
                        Divider()
                        Section("Tabs in " + group.name) {
                            ForEach(WorkspacePage.tools) { page in
                                Toggle(page.title, isOn: Binding(
                                    get: { settings.layout.hidden[group.id]?.contains(page) != true },
                                    set: { show in
                                        if show { settings.layout.hidden[group.id]?.remove(page) }
                                        else {
                                            settings.layout.hidden[group.id, default: []].insert(page)
                                            if home.shown, !store.showStats, home.page.destination == page {
                                                store.browse(.overview, in: group)
                                            }
                                        }
                                    }))
                            }
                        }
                    } label: { Image(systemName: "slider.horizontal.3").frame(width: ProjectSidebarLayout.action, height: 24) }
                            .menuStyle(.button).buttonStyle(.plain).menuIndicator(.hidden)
                        .foregroundStyle(.secondary).fixedSize().help("Customize sidebar for " + group.name)
                        .accessibilityLabel("Customize sidebar for " + group.name)
                }.padding(.horizontal, ProjectSidebarLayout.padding).frame(height: 32).padding(.bottom, 5)
                    .foregroundStyle(WorkspaceStyle.ink)
                    .contentShape(Rectangle()).contextMenu { GroupMenu(group: group) }
                overview(for: group)
                    .padding(.bottom, 6)
                if rail {
                    WorkspaceSessionLinks(group: group, archive: false)
                    SidebarSection(title: "Sessions", add: { store.newTab(in: group.id) })
                    if group.tabs.isEmpty {
                        Button("New session", systemImage: "plus") { store.newTab(in: group.id) }
                            .buttonStyle(PromptButtonStyle()).padding(.horizontal, 7)
                    }
                }
            } else {
                Button("Open project", systemImage: "folder.badge.plus") { store.openFolderPanel() }
                    .buttonStyle(PromptButtonStyle()).padding(6)
            }
        }.padding(.top, 9).padding(.bottom, 2)
    }

    private func overview(for group: TabGroup) -> some View {
        let page = WorkspacePage.overview
        let selected = home.shown && !home.page.global && !store.showStats
        return Button { store.browse(page, in: group) } label: {
            HStack(spacing: ProjectSidebarLayout.gap) {
                Image(systemName: page.icon)
                    .font(.system(size: 13, weight: .medium)).frame(width: ProjectSidebarLayout.icon)
                    .foregroundStyle(selected ? WorkspaceStyle.accent : WorkspaceStyle.muted)
                Text(page.title).font(.system(size: 13, weight: selected ? .semibold : .regular))
                    .foregroundStyle(selected ? WorkspaceStyle.ink : WorkspaceStyle.text)
                Spacer(minLength: 0)
            }.padding(.horizontal, ProjectSidebarLayout.padding).frame(height: 34).contentShape(Rectangle())
        }.buttonStyle(WorkspaceLinkStyle(selected: selected))
            .accessibilityLabel(page.title).accessibilityAddTraits(selected ? .isSelected : [])
            .help(page.title + " · " + group.name)
    }
}

struct WorkspaceSessionLinks: View {
    @ObservedObject private var settings = WorkspaceSettings.shared
    @ObservedObject private var home = HomeState.shared
    @EnvironmentObject var store: Store
    let group: TabGroup
    let archive: Bool

    var body: some View {
        let layout = settings.layout
        VStack(spacing: 1) {
            if archive {
                section("Archived", tabs: group.tabs.filter { layout.archived.contains($0.id) })
            } else {
                section("Pinned", tabs: group.tabs.filter { layout.pinned.contains($0.id) })
            }
        }
    }

    @ViewBuilder private func section(_ title: String, tabs: [TabItem]) -> some View {
        if !tabs.isEmpty {
            SidebarSection(title: title, count: tabs.count)
            if !settings.layout.collapsed.contains(title) {
                ForEach(tabs) { tab in
                    HStack(spacing: 0) {
                        Button { store.selectedTabID = tab.id } label: {
                            HStack(spacing: ProjectSidebarLayout.gap) {
                                let state = store.runtime[tab.id]
                                StatusDot(color: state?.statusColor ?? Color.secondary.opacity(0.4), pulsing: false, size: 7)
                                    .frame(width: ProjectSidebarLayout.icon)
                                if store.renamingID == tab.id {
                                    RenameField(initial: tab.name) { store.rename(tab.id, to: $0) }
                                } else { Text(tab.name).lineLimit(1) }
                                Spacer(minLength: 0)
                                if title == "Pinned" {
                                    Image(systemName: "pin.fill").font(.caption2).foregroundStyle(.secondary)
                                        .frame(width: ProjectSidebarLayout.action)
                                }
                            }.font(.system(size: 12)).padding(.horizontal, ProjectSidebarLayout.padding).frame(height: 28)
                            .background(.primary.opacity(!home.shown && store.selectedTabID == tab.id ? 0.09 : 0), in: RoundedRectangle(cornerRadius: 6))
                            .contentShape(Rectangle())
                        }.buttonStyle(.plain).help(tab.name)
                            .contextMenu { TabMenu(tab: tab, groupID: group.id) }
                            .draggable(tab.id.uuidString)
                        if !archive {
                            WithRuntime(tab.id) { rt in
                                if rt.awaitsPermission {
                                    PermissionButtons(tabID: tab.id, presentation: .sidebar)
                                        .padding(.trailing, ProjectSidebarLayout.padding)
                                }
                            }
                        }
                    }
                    if !archive {
                        SessionAgents(tabID: tab.id, activeOnly: true).padding(.leading, ProjectSidebarLayout.label)
                    }
                }
            }
        }
    }
}
