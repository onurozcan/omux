import SwiftUI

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
                HStack(spacing: 6) {
                    Image(systemName: settings.layout.collapsed.contains(title) ? "chevron.right" : "chevron.down")
                        .font(.system(size: 9, weight: .semibold)).frame(width: 10)
                    Text(title).font(.system(size: 11.5, weight: .semibold))
                    if let count { Text(String(count)).font(.caption.monospacedDigit()).foregroundStyle(.tertiary) }
                    Spacer(minLength: 0)
                }.frame(height: 26).contentShape(Rectangle())
            }.buttonStyle(.plain)
            if let add {
                Button(action: add) { Image(systemName: "plus") }.buttonStyle(IconButtonStyle(size: 23)).help("New session")
            }
        }.foregroundStyle(.secondary).padding(.horizontal, 6)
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
                        let overview = home.shown && !store.showStats && home.page == .overview
                        Button { store.browse(.overview, in: group) } label: {
                            Text(group.name).font(.system(size: 14, weight: .semibold)).lineLimit(1)
                                .foregroundStyle(overview ? WorkspaceStyle.mint : WorkspaceStyle.ink)
                                .frame(height: 26).contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .help("Open project overview" + (group.directory.map { "\n" + $0 } ?? ""))
                        .accessibilityLabel("Overview for " + group.name)
                        .accessibilityAddTraits(overview ? .isSelected : [])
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
                        Section("Tools in " + group.name) {
                            ForEach(WorkspacePage.tools) { page in
                                Toggle(page.rawValue, isOn: Binding(
                                    get: { settings.layout.hidden[group.id]?.contains(page) != true },
                                    set: { show in
                                        if show { settings.layout.hidden[group.id]?.remove(page) }
                                        else { settings.layout.hidden[group.id, default: []].insert(page) }
                                    }))
                            }
                        }
                    } label: { Image(systemName: "slider.horizontal.3").frame(width: 23, height: 24) }
                            .menuStyle(.button).buttonStyle(.plain).menuIndicator(.hidden)
                        .foregroundStyle(.secondary).fixedSize().help("Customize sidebar for " + group.name)
                }.padding(.leading, 9).padding(.trailing, 4).frame(height: 32).padding(.bottom, 5)
                    .foregroundStyle(WorkspaceStyle.ink)
                    .contentShape(Rectangle()).contextMenu { GroupMenu(group: group) }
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
}

/// Project shortcuts stay above the account footer while the sessions scroll.
struct WorkspaceProjectTools: View {
    let projectName: String
    let pages: [WorkspacePage]
    let selected: WorkspacePage?
    let open: (WorkspacePage) -> Void

    var body: some View {
        if !pages.isEmpty {
            HStack(spacing: 4) {
                ForEach(pages) { page in
                    let active = selected == page
                    Button { open(page) } label: {
                        Image(systemName: page.icon)
                            .font(.system(size: 14, weight: active ? .semibold : .medium))
                            .foregroundStyle(active ? WorkspaceStyle.mint : WorkspaceStyle.muted)
                            .frame(width: 32, height: 28).contentShape(Rectangle())
                    }
                    .buttonStyle(WorkspaceLinkStyle(selected: active))
                    .help(page.rawValue + " · " + projectName)
                    .accessibilityLabel(page.rawValue + " for " + projectName)
                    .accessibilityAddTraits(active ? .isSelected : [])
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, 12).padding(.vertical, 5)
            .overlay(alignment: .top) { WorkspaceStyle.hairline.frame(height: 1).padding(.horizontal, 10) }
        }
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
                    Button { store.selectedTabID = tab.id } label: {
                        HStack(spacing: 8) {
                            let state = store.runtime[tab.id]
                            StatusDot(color: state?.statusColor ?? Color.secondary.opacity(0.4), pulsing: false, size: 7)
                            if store.renamingID == tab.id {
                                RenameField(initial: tab.name) { store.rename(tab.id, to: $0) }
                            } else { Text(tab.name).lineLimit(1) }
                            Spacer(minLength: 0)
                            if title == "Pinned" { Image(systemName: "pin.fill").font(.caption2).foregroundStyle(.secondary) }
                        }.font(.system(size: 12)).padding(.horizontal, 10).frame(height: 28)
                        .background(.primary.opacity(!home.shown && store.selectedTabID == tab.id ? 0.09 : 0), in: RoundedRectangle(cornerRadius: 6))
                        .contentShape(Rectangle())
                    }.buttonStyle(.plain).help(tab.name)
                        .contextMenu { TabMenu(tab: tab, groupID: group.id) }
                        .draggable(tab.id.uuidString)
                    if !archive {
                        SessionAgents(tabID: tab.id, activeOnly: true).padding(.leading, 24)
                    }
                }
            }
        }
    }
}
