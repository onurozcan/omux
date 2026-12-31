import SwiftUI

struct WorkspaceLinkStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View { Row(configuration: configuration) }

    private struct Row: View {
        let configuration: ButtonStyle.Configuration
        @State private var hovering = false
        var body: some View {
            configuration.label
                .background(hovering ? WorkspaceStyle.hover : .clear, in: RoundedRectangle(cornerRadius: 8))
                .opacity(configuration.isPressed ? 0.7 : 1)
                .onHover { hovering = $0 }
        }
    }
}

/// Opens the list that finds any session.
struct QuickSwitchButton: View {
    var body: some View {
        Button { Sheets.shared.quickSwitcher = true } label: {
            HStack(spacing: 7) { Image(systemName: "magnifyingglass"); Text("⌘K") }
                .font(.system(size: 12, weight: .medium)).padding(.horizontal, 8).frame(height: 26)
                .background(WorkspaceStyle.well, in: RoundedRectangle(cornerRadius: 8))
                .overlay(RoundedRectangle(cornerRadius: 8).strokeBorder(WorkspaceStyle.hairline))
        }.buttonStyle(.plain).help("Quick switch (⌘K)").accessibilityLabel("Quick switch")
    }
}

struct SidebarControls: View {
    @AppStorage(Prefs.showSidebar) private var shown = true

    var body: some View {
        HStack(spacing: 9) {
            if shown { QuickSwitchButton() }
            Button {
                RailState.shared.open = false
                withAnimation(.easeInOut(duration: 0.18)) { shown.toggle() }
            } label: {
                Image(systemName: "sidebar.leading").font(.system(size: 13))
            }.buttonStyle(IconButtonStyle(size: 28))
                .help(shown ? "Hide sidebar (⌃⌘S)" : "Show sidebar (⌃⌘S)")
        }.foregroundStyle(WorkspaceStyle.muted)
    }
}

/// The projects, at the window's edge. They stay there with the session list hidden.
struct WorkspaceRail: View {
    @EnvironmentObject private var store: Store
    @ObservedObject private var rail = RailState.shared
    @ObservedObject private var home = HomeState.shared
    @AppStorage(Prefs.showSidebar) private var sidebar = true
    @AppStorage("railShowNames") private var names = false
    @State private var hovering = false

    static let namedWidth: CGFloat = 166
    private var persistent: Bool { names && sidebar }
    private var wide: Bool { persistent || rail.open }

    var body: some View {
        // At Home it is every project's turn.
        let project = home.shown ? nil : store.selectedGroup
        VStack(spacing: 0) {
            HomeButton(named: wide).padding(8)
            WorkspaceStyle.hairline.frame(height: 1).padding(.horizontal, 8)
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
                        }.foregroundStyle(WorkspaceStyle.muted).buttonStyle(WorkspaceLinkStyle())
                            .help("Open folder as a project (⌘O)")
                            .contextMenu {
                                Button("Open Folder…") { store.openFolderPanel() }
                                Button("New Project…") { store.newGroup() }
                                Button("New Remote Project…") { Sheets.shared.remoteProject = true }
                            }
                    }.padding(8)
                }.onChange(of: project?.id, initial: true) { _, id in
                    if let id { proxy.scrollTo(id) }
                }
            }
        }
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
}

/// The house over the projects, with how many sessions wait for the user.
struct HomeButton: View {
    @EnvironmentObject private var store: Store
    @ObservedObject private var home = HomeState.shared
    @ObservedObject private var settings = WorkspaceSettings.shared
    let named: Bool

    var body: some View {
        let waiting = store.allTabs.filter { store.runtime[$0.tab.id]?.needsDecision == true && !settings.layout.archived.contains($0.tab.id) }.count
        let says = waiting == 0 ? nil : waiting == 1 ? "1 needs you" : "\(waiting) need you"
        Button { home.open(in: store) } label: {
            HStack(spacing: 6) {
                Image(systemName: "house").font(.system(size: 15, weight: .medium))
                    .foregroundStyle(home.shown ? WorkspaceStyle.ink : WorkspaceStyle.muted)
                    .frame(width: 41, height: 38)
                    .background(WorkspaceStyle.accent.opacity(home.shown ? 0.12 : 0), in: RoundedRectangle(cornerRadius: 8))
                    .overlay(alignment: .topTrailing) {
                        if waiting > 0 {
                            Text("\(waiting)").font(.system(size: 9, weight: .bold)).monospacedDigit().foregroundStyle(Color.black)
                                .padding(.horizontal, 4).frame(minWidth: 15, minHeight: 15)
                                .background(Palette.needs, in: Capsule())
                        }
                    }
                if named {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Home").font(.system(size: 13, weight: .medium)).foregroundStyle(WorkspaceStyle.ink)
                        if let says { Text(says).font(.system(size: 11)).foregroundStyle(WorkspaceStyle.muted) }
                    }.lineLimit(1)
                    Spacer(minLength: 0)
                }
            }
            .overlay(alignment: .leading) {
                if home.shown { Capsule().fill(WorkspaceStyle.mint).frame(width: 3, height: 25).offset(x: -8) }
            }.contentShape(Rectangle())
        }
        .buttonStyle(WorkspaceLinkStyle())
        .help("Home: all sessions at once, tasks and notes (⇧⌘H)")
        .accessibilityLabel("Home").accessibilityValue(says ?? "").accessibilityAddTraits(home.shown ? .isSelected : [])
    }
}

struct WorkspaceFooter: View {
    let theme: Theme
    var compact = false
    /// Not in a strip that is wide enough for the buttons only.
    var named = true
    @AppStorage(Prefs.theme) private var manual = Theme.black.rawValue
    @AppStorage(Prefs.followSystemAppearance) private var system = false
    @AppStorage(Prefs.darkTheme) private var dark = Theme.black.rawValue
    @AppStorage(Prefs.lightTheme) private var light = Theme.light.rawValue

    var body: some View {
        Group {
            if compact {
                VStack(spacing: 4) {
                    UpdateAvailableButton()
                    UsageView()
                    menu
                }.padding(.vertical, 11)
            } else {
                HStack(spacing: 5) {
                    menu
                    Spacer(minLength: 0)
                    UpdateAvailableButton()
                    UsageView()
                    Button(action: toggleTheme) {
                        Image(systemName: theme.isLight ? "moon" : "sun.max").font(.system(size: 13))
                    }.buttonStyle(IconButtonStyle(size: 27)).foregroundStyle(WorkspaceStyle.muted)
                        .named(theme.isLight ? "Use dark appearance" : "Use light appearance")
                }.padding(.horizontal, 6).frame(height: 54)
            }
        }
        .foregroundStyle(WorkspaceStyle.ink)
        .frame(maxWidth: .infinity)
        .overlay(alignment: .top) { WorkspaceStyle.hairline.frame(height: 1) }
        .padding(.horizontal, 10).background(WorkspaceStyle.navigation)
    }

    private var menu: some View {
        Menu {
            Button("Open Recent Conversation…") { Sheets.shared.recentSessions = true }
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
                if named, !compact { Text(WorkspaceStyle.name).font(.system(size: 13, weight: .medium)).lineLimit(1) }
            }
        }.menuStyle(.button).buttonStyle(.plain).menuIndicator(.hidden).fixedSize(horizontal: compact, vertical: true)
            .help("Settings, appearance and recent conversations")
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
    @State private var hovered: UUID?

    var body: some View {
        // Pinned, then what is being worked on, then the rest, quieter. Within each the order holds.
        let (busy, idle) = store.stripProjects
        let groups = busy + idle
        let dividers = [groups.first?.pinned == true ? groups.first(where: { !$0.pinned })?.id : nil, busy.isEmpty ? nil : idle.first?.id]
        ForEach(groups) { group in
            if dividers.contains(group.id) { WorkspaceStyle.hairline.frame(height: 1).padding(.vertical, 3) }
            HStack(spacing: 3) {
                let active = group.id == shownID
                let resting = !active && !named && hovered != group.id && idle.contains { $0.id == group.id }
                Button { store.switchProject(group) } label: {
                    HStack(spacing: 6) {
                        let now = SessionCounts(group.tabs.compactMap { store.runtime[$0.id] }).first
                        WorkspaceProjectIcon(group: group)
                            .saturation(resting ? 0.35 : 1).opacity(resting ? 0.5 : 1)
                            .overlay(alignment: .bottomTrailing) {
                                if let now {
                                    Circle().fill(now.color)
                                        .frame(width: 9, height: 9)
                                        .overlay(Circle().stroke(WorkspaceStyle.navigation, lineWidth: 2))
                                        .offset(x: 2, y: 2)
                                }
                            }
                            .frame(width: 41, height: 38)
                            .background(WorkspaceStyle.accent.opacity(active ? 0.12 : 0), in: RoundedRectangle(cornerRadius: 8))
                        if named {
                            VStack(alignment: .leading, spacing: 2) {
                                Text(group.name).font(.system(size: 13, weight: .medium)).foregroundStyle(WorkspaceStyle.ink)
                                Text(now?.text ?? "\(group.tabs.count) session\(group.tabs.count == 1 ? "" : "s")")
                                    .font(.system(size: 11)).foregroundStyle(WorkspaceStyle.muted)
                            }.lineLimit(1)
                            Spacer(minLength: 0)
                        }
                    }
                    .overlay(alignment: .leading) {
                        if active { Capsule().fill(WorkspaceStyle.mint).frame(width: 3, height: 25).offset(x: -8) }
                    }.contentShape(Rectangle())
                }
                .buttonStyle(WorkspaceLinkStyle())
                .onHover { over in
                    if over { hovered = group.id } else if hovered == group.id { hovered = nil }
                }
                .help(group.name).accessibilityLabel(group.name).accessibilityAddTraits(active ? .isSelected : [])
                .accessibilityValue(SessionCounts(group.tabs.compactMap { store.runtime[$0.id] }).first?.text ?? "")
                if named {
                    Button { store.pin(group.id, !group.pinned) } label: {
                        Image(systemName: group.pinned ? "pin.fill" : "pin")
                            .font(.system(size: 10)).foregroundStyle(group.pinned ? Color.mint : .secondary)
                    }.buttonStyle(IconButtonStyle(size: 17)).help(group.pinned ? "Unpin" : "Pin to top")
                }
            }
            .overlay { if destination == group.id { RoundedRectangle(cornerRadius: 8).stroke(Color.mint, lineWidth: 2) } }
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
            .draggable(Store.projectDrag + group.id.uuidString)
            .onDrop(of: [.plainText], delegate: ProjectDropDelegate(target: group.id, destination: $destination, store: store))
        }
    }
}

/// Lights up a project of the strip under what can be dropped on it, and takes it.
private struct ProjectDropDelegate: DropDelegate {
    let target: UUID
    @Binding var destination: UUID?
    let store: Store

    func validateDrop(info: DropInfo) -> Bool {
        info.hasItemsConforming(to: [.plainText]) && info.text.map { store.stripDrop($0, on: target) != nil } ?? true
    }

    func dropEntered(info: DropInfo) { destination = target }

    /// The session list lets its rows be moved only, and refuses the copy SwiftUI proposes by itself.
    func dropUpdated(info: DropInfo) -> DropProposal? {
        info.text.flatMap(UUID.init(uuidString:)).map { _ in DropProposal(operation: .move) }
    }

    func dropExited(info: DropInfo) { if destination == target { destination = nil } }

    func performDrop(info: DropInfo) -> Bool {
        destination = nil
        return info.take { store.stripDrop($0, on: target)?() }
    }
}
