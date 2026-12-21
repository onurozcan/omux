import SwiftUI

struct WorkspaceLinkStyle: ButtonStyle {
    let selected: Bool

    func makeBody(configuration: Configuration) -> some View {
        Row(configuration: configuration, selected: selected)
    }

    private struct Row: View {
        let configuration: ButtonStyle.Configuration
        let selected: Bool
        @State private var hovering = false
        var body: some View {
            configuration.label
                .background(selected ? WorkspaceStyle.selected : hovering ? WorkspaceStyle.hover : .clear,
                            in: RoundedRectangle(cornerRadius: 8))
                .opacity(configuration.isPressed ? 0.7 : 1)
                .onHover { hovering = $0 }
        }
    }
}

struct SidebarControls: View {
    @EnvironmentObject private var store: Store
    @AppStorage(Prefs.showSidebar) private var shown = true

    var body: some View {
        HStack(spacing: 9) {
            if shown {
                Button { store.showQuickSwitcher = true } label: {
                    HStack(spacing: 7) { Image(systemName: "magnifyingglass"); Text("⌘K") }
                        .font(.system(size: 11.5, weight: .medium)).padding(.horizontal, 8).frame(height: 26)
                        .background(WorkspaceStyle.well, in: RoundedRectangle(cornerRadius: 7))
                        .overlay(RoundedRectangle(cornerRadius: 7).strokeBorder(WorkspaceStyle.hairline))
                }.buttonStyle(.plain).help("Quick switch (⌘K)")
            }
            Button {
                RailState.shared.open = false
                withAnimation(.easeInOut(duration: 0.18)) { shown.toggle() }
            } label: {
                Image(systemName: "sidebar.leading").font(.system(size: 14))
            }.buttonStyle(IconButtonStyle(size: 28))
                .help(shown ? "Hide sidebar (⌃⌘S)" : "Show sidebar (⌃⌘S)")
        }.foregroundStyle(WorkspaceStyle.muted)
    }
}

/// Global destinations stay in place while the projects scroll, even with the session list hidden.
struct WorkspaceRail: View {
    @EnvironmentObject private var store: Store
    @ObservedObject private var home = HomeState.shared
    @ObservedObject private var rail = RailState.shared
    @AppStorage(Prefs.homeEnabled) private var enabled = true
    @AppStorage(Prefs.sidebarLayout) private var layout = "rail"
    @AppStorage(Prefs.showSidebar) private var sidebar = true
    @AppStorage("railShowNames") private var names = false
    @State private var hovering = false

    static let namedWidth: CGFloat = 166
    private var persistent: Bool { names && sidebar && layout == "rail" }
    private var wide: Bool { persistent || rail.open }

    var body: some View {
        let project = store.workspaceGroup
        VStack(spacing: 0) {
            VStack(spacing: 4) {
                if enabled { link(.workspace) }
                link(.inbox)
                link(.hq)
            }.padding(.top, 10).padding(.bottom, 9)
            WorkspaceStyle.hairline.frame(height: 1).padding(.horizontal, 11)
            if layout == "rail" || !sidebar {
                ScrollViewReader { proxy in
                    ScrollView(showsIndicators: false) {
                        LazyVStack(spacing: 5) {
                            WorkspaceProjects(shownID: project?.id, named: wide)
                            Button { store.openFolderPanel() } label: {
                                HStack(spacing: 8) {
                                    Image(systemName: "plus").font(.system(size: 13))
                                        .frame(width: 27, height: 27)
                                        .overlay(RoundedRectangle(cornerRadius: 8).stroke(WorkspaceStyle.stroke,
                                                                                        style: StrokeStyle(lineWidth: 1, dash: [3, 2])))
                                        .frame(width: 41)
                                    if wide { Text("Open folder…"); Spacer(minLength: 0) }
                                }.frame(height: 38).contentShape(Rectangle())
                            }.foregroundStyle(WorkspaceStyle.muted).buttonStyle(WorkspaceLinkStyle(selected: false))
                                .help("Open folder as a project (⌘O)")
                                .contextMenu {
                                    Button("Open Folder as Project…") { store.openFolderPanel() }
                                    Button("New Project…") { store.newGroup() }
                                    Button("New Remote Project…") { store.showRemoteProject = true }
                                }
                        }.padding(.vertical, 8)
                    }.onChange(of: project?.id, initial: true) { _, id in
                        if let id { proxy.scrollTo(id) }
                    }
                }
            } else { Spacer(minLength: 0) }
        }
        .padding(.horizontal, 8)
        .frame(width: rail.open ? 206 : persistent ? Self.namedWidth : WorkspaceStyle.railWidth)
        .frame(maxHeight: .infinity, alignment: .top)
        .background(WorkspaceStyle.navigation)
        .overlay(alignment: .trailing) { WorkspaceStyle.hairline.frame(width: 1) }
        .shadow(color: .black.opacity(rail.open ? 0.19 : 0), radius: 10, x: 4)
        .contentShape(Rectangle())
        .onHover { over in
            hovering = over
            if !over && rail.open { withAnimation(.easeOut(duration: 0.12)) { rail.open = false } }
        }
        .task(id: hovering && !persistent) {
            guard hovering && !persistent else { return }
            do { try await Task.sleep(for: .milliseconds(420)) } catch { return }
            withAnimation(.easeOut(duration: 0.14)) { rail.open = true }
        }
        .onChange(of: persistent) { rail.open = false }
        .onDisappear { if rail.open { rail.open = false } }
    }

    private func link(_ page: WorkspacePage) -> some View {
        let selected = home.shown && (home.page == page || (page == .workspace && home.page == .agents)) && !store.showStats
        return Button { store.browse(page) } label: {
            HStack(spacing: 8) {
                Image(systemName: page.icon).font(.system(size: 16, weight: selected ? .medium : .regular))
                    .frame(width: 41, height: 36)
                    .foregroundStyle(selected ? WorkspaceStyle.accent : WorkspaceStyle.muted)
                if wide {
                    Text(page.rawValue).font(.system(size: 13, weight: .medium))
                        .foregroundStyle(WorkspaceStyle.text)
                    Spacer(minLength: 0)
                }
            }
            .overlay(alignment: .trailing) {
                if page == .inbox { RailInboxCount().offset(x: wide ? -8 : 1, y: wide ? 0 : -9) }
            }.contentShape(Rectangle())
        }.buttonStyle(WorkspaceLinkStyle(selected: selected))
            .accessibilityLabel(page.rawValue).accessibilityAddTraits(selected ? .isSelected : [])
            .help(page.rawValue + " · All projects")
    }
}

private struct RailInboxCount: View {
    @EnvironmentObject private var store: Store
    @ObservedObject private var hub = FlowHub.shared
    var body: some View {
        let count = store.runtime.values.lazy.filter(\.needsDecision).count
            + hub.flows.reduce(0) { $0 + $1.steps.lazy.filter { $0.phase.needsDecision }.count }
        if count > 0 {
            Text(count > 99 ? "99+" : "\(count)").font(.system(size: 10, weight: .semibold).monospacedDigit())
                .padding(.horizontal, 4).frame(minWidth: 16, minHeight: 16).foregroundStyle(WorkspaceStyle.amber)
                .background(WorkspaceStyle.amber.opacity(0.17), in: Capsule())
                .background(WorkspaceStyle.navigation, in: Capsule())
        }
    }
}

struct WorkspaceFooter: View {
    @EnvironmentObject private var store: Store
    let theme: Theme
    var compact = false
    @AppStorage(Prefs.theme) private var manual = Theme.black.rawValue
    @AppStorage(Prefs.followSystemAppearance) private var system = false
    @AppStorage(Prefs.darkTheme) private var dark = Theme.black.rawValue
    @AppStorage(Prefs.lightTheme) private var light = Theme.light.rawValue

    var body: some View {
        HStack(spacing: 5) {
            Menu {
                Button("Open Recent Conversation…") { store.showRecentSessions = true }
                Button("Statistics") { store.showStats.toggle() }
                Divider()
                Button(theme.isLight ? "Use Dark Appearance" : "Use Light Appearance") { toggleTheme() }
                Toggle("Match System Appearance", isOn: $system)
                SettingsLink { Text("Settings…") }
            } label: {
                HStack(spacing: 9) {
                    Text(WorkspaceStyle.initials).font(.system(size: 10, weight: .semibold)).foregroundStyle(.white)
                        .frame(width: 28, height: 28)
                        .background(RadialGradient(colors: [.mint, Color(red: 0.21, green: 0.49, blue: 0.49), .indigo],
                                                   center: .topTrailing, startRadius: 0, endRadius: 35), in: Circle())
                    if !compact { Text(WorkspaceStyle.name).font(.system(size: 12.5, weight: .medium)).lineLimit(1) }
                }
            }.menuStyle(.button).buttonStyle(.plain).menuIndicator(.hidden).fixedSize(horizontal: compact, vertical: true)
                .help("Settings, appearance, statistics and recent conversations")
            if !compact {
                Spacer(minLength: 0)
                UpdateAvailableButton()
                UsageView(onRail: true)
                Button(action: toggleTheme) {
                    Image(systemName: theme.isLight ? "moon" : "sun.max").font(.system(size: 14))
                }.buttonStyle(IconButtonStyle(size: 27)).foregroundStyle(WorkspaceStyle.muted)
                    .help(theme.isLight ? "Use dark appearance" : "Use light appearance")
            }
        }
        .foregroundStyle(WorkspaceStyle.ink)
        .padding(.horizontal, compact ? 0 : 6).frame(maxWidth: .infinity).frame(height: 54)
        .overlay(alignment: .top) { WorkspaceStyle.hairline.frame(height: 1) }
        .padding(.horizontal, 10).background(WorkspaceStyle.navigation)
    }

    private func toggleTheme() {
        if theme.isLight { light = theme.rawValue } else { dark = theme.rawValue }
        manual = theme.isLight ? dark : light
        system = false
    }
}

private struct WorkspaceProjects: View {
    @EnvironmentObject private var store: Store
    @ObservedObject private var settings = WorkspaceSettings.shared
    let shownID: UUID?
    let named: Bool
    @State private var destination: UUID?

    var body: some View {
        let groups = settings.layout.arranged(store.groups)
        let divider = groups.first?.pinned == true ? groups.first(where: { !$0.pinned })?.id : nil
        ForEach(groups) { group in
            if group.id == divider { WorkspaceStyle.hairline.frame(height: 1).padding(.vertical, 3) }
            HStack(spacing: 3) {
                let active = group.id == shownID
                Button { store.switchProject(group) } label: {
                    HStack(spacing: 6) {
                        let sessions = group.tabs.compactMap { store.runtime[$0.id] }
                        let waiting = sessions.lazy.filter(\.needsDecision).count
                        let working = sessions.lazy.filter { $0.statusState == .working }.count
                        WorkspaceProjectIcon(group: group)
                            .overlay(alignment: .bottomTrailing) {
                                if waiting + working > 0 {
                                    Circle().fill(waiting > 0 ? WorkspaceStyle.amber : WorkspaceStyle.mint)
                                        .frame(width: 9, height: 9)
                                        .overlay(Circle().stroke(WorkspaceStyle.navigation, lineWidth: 2))
                                        .offset(x: 2, y: 2)
                                }
                            }
                            .frame(width: 41, height: 38)
                            .background(WorkspaceStyle.accent.opacity(active ? 0.12 : 0), in: RoundedRectangle(cornerRadius: 10))
                        if named {
                            VStack(alignment: .leading, spacing: 2) {
                                Text(group.name).font(.system(size: 12.5, weight: .medium)).foregroundStyle(WorkspaceStyle.ink)
                                Text(waiting > 0 ? "\(waiting) waiting" : working > 0 ? "\(working) active" :
                                     "\(group.tabs.count) session\(group.tabs.count == 1 ? "" : "s")")
                                    .font(.system(size: 10.5)).foregroundStyle(WorkspaceStyle.muted)
                            }.lineLimit(1)
                            Spacer(minLength: 0)
                        }
                    }
                    .overlay(alignment: .leading) {
                        if active { Capsule().fill(WorkspaceStyle.mint).frame(width: 3, height: 25).offset(x: -8) }
                    }.contentShape(Rectangle())
                }
                .buttonStyle(WorkspaceLinkStyle(selected: false))
                .help(group.name).accessibilityLabel(group.name).accessibilityAddTraits(active ? .isSelected : [])
                if named {
                    Button { store.pin(group.id, !group.pinned) } label: {
                        Image(systemName: group.pinned ? "pin.fill" : "pin")
                            .font(.system(size: 10)).foregroundStyle(group.pinned ? Color.mint : .secondary)
                    }.buttonStyle(IconButtonStyle(size: 17)).help(group.pinned ? "Unpin" : "Pin to top")
                }
            }
            .overlay { if destination == group.id { RoundedRectangle(cornerRadius: 9).stroke(Color.mint, lineWidth: 2) } }
            .id(group.id)
            .contextMenu {
                GroupMenu(group: group)
                Divider()
                Toggle("Keep project names visible", isOn: Binding(
                    get: { UserDefaults.standard.bool(forKey: "railShowNames") },
                    set: { UserDefaults.standard.set($0, forKey: "railShowNames"); RailState.shared.open = false }))
                if !settings.layout.order.isEmpty {
                    Button("Use automatic project order") { settings.layout.order = [] }
                }
            }
            .draggable("omux-project:" + group.id.uuidString)
            .dropDestination(for: String.self) { items, _ in
                guard let value = items.first, value.hasPrefix("omux-project:"),
                      let id = UUID(uuidString: String(value.dropFirst("omux-project:".count))),
                      id != group.id, groups.contains(where: { $0.id == id }) else { return false }
                store.moveGroup(id, onto: group.id)
                destination = nil
                return true
            } isTargeted: { over in
                if over { destination = group.id }
                else if destination == group.id { destination = nil }
            }
        }
    }
}
