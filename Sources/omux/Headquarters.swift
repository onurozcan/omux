import SwiftUI

/// One conversation in a local folder of its own. It is never an item in
/// Store.groups, so ordinary project commands and auto-resume cannot reach it.
struct Headquarters: Codable, Identifiable {
    let id: UUID
    var tab: TabItem

    init(agent: SessionProvider) {
        id = UUID()
        tab = TabItem(name: "HQ", command: agent.command)
        tab.provider = agent
    }

    func valid(in groups: [TabGroup]) -> Bool {
        guard let agent = tab.provider, agent.isAgent, tab.command == agent.command,
              tab.directory == nil, tab.worktree == nil, id != tab.id else { return false }
        return !groups.contains { project in
            project.id == id || project.tabs.contains { $0.id == tab.id }
        }
    }

    static var directory: URL { Persistence.directory.appendingPathComponent("HQ", isDirectory: true) }

    /// Resolve the folder before the access sheet records its path. An absent
    /// leaf can prevent Foundation from resolving aliases in the parent path.
    static func prepare(agent: SessionProvider, existing: Headquarters?) throws -> Headquarters {
        try prepareDirectory()
        if let existing, existing.tab.provider == agent { return existing }
        return Headquarters(agent: agent)
    }

    static func prepareDirectory(at url: URL = directory) throws {
        let files = FileManager.default
        try files.createDirectory(at: url, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        let attrs = try files.attributesOfItem(atPath: url.path)
        guard attrs[.type] as? FileAttributeType == .typeDirectory,
              attrs[.ownerAccountID] as? NSNumber == NSNumber(value: getuid()),
              attrs[.posixPermissions] as? Int == 0o700 else {
            throw CocoaError(.fileReadNoPermission)
        }
    }

    var group: TabGroup {
        var group = TabGroup(name: "HQ", directory: Self.directory.path, tabs: [tab])
        group.id = id
        group.sessionView = "transcript"
        group.provider = tab.provider ?? .shell
        group.command = group.provider.command
        return group
    }
}

struct HQControls: View {
    @EnvironmentObject private var store: Store
    @ObservedObject private var hub = CoordinatorHub.shared
    @ObservedObject private var peek = TerminalPeek.shared
    @AppStorage("hqInspector") private var inspector = true
    @State private var confirmStop = false

    var body: some View {
        if let hq = store.headquarters, let provider = hq.tab.provider,
           hub.state.access[hq.tab.id] != nil || store.terminal(ifRunning: hq.tab.id) != nil {
            let id = hq.tab.id
            if store.terminal(ifRunning: id) != nil {
                if provider != .gemini {
                    Button {
                        if peek.tabs.contains(id) { peek.hide(id) } else { peek.show(id, store: store) }
                    } label: {
                        Image(systemName: peek.tabs.contains(id) ? "text.bubble" : "terminal")
                    }.buttonStyle(IconButtonStyle(size: 27))
                        .help(peek.tabs.contains(id) ? "Back to HQ conversation" : "Show HQ terminal")
                }
                Button { confirmStop = true } label: { Image(systemName: "stop.circle") }
                    .buttonStyle(IconButtonStyle(size: 27)).help("Stop HQ")
                    .alert("Stop HQ?", isPresented: $confirmStop) {
                        Button("Stop HQ", role: .destructive) { store.kill(id) }
                        Button("Cancel", role: .cancel) {}
                    } message: { Text("This ends the current agent process. Work already sent to other sessions may continue.") }
            }
            Button { store.coordinatingID = id } label: {
                Label("Access", systemImage: "slider.horizontal.3")
            }.buttonStyle(WorkspaceButton()).help("Project access, limits and activity")
            Button { inspector.toggle() } label: {
                Image(systemName: "sidebar.right").foregroundStyle(inspector ? WorkspaceStyle.accent : WorkspaceStyle.muted)
            }.buttonStyle(IconButtonStyle(size: 27)).help("Show projects and activity")
        }
    }
}

struct HeadquartersView: View {
    @EnvironmentObject private var store: Store
    @ObservedObject private var hub = CoordinatorHub.shared
    @AppStorage(Prefs.cliEnabled) private var enabled = true
    @AppStorage("hqInspector") private var inspector = true
    @Environment(\.openSettings) private var openSettings
    @State private var agent = SessionProvider.codex
    @State private var proposed: Headquarters?
    let theme: Theme

    var body: some View {
        Group {
            if let hq = store.headquarters, let access = hub.access(hq.tab.id, in: store),
               enabled, store.groups.contains(where: { access.mode($0) != .off }) {
                GeometryReader { proxy in
                    let wide = proxy.size.width >= 700
                    HStack(spacing: 0) {
                        VStack(spacing: 0) {
                            if inspector && !wide {
                                DisclosureGroup("Projects and activity") {
                                    HQActivity(owner: hq.tab.id, access: access).frame(maxHeight: 180)
                                }.padding(12).background(WorkspaceStyle.well)
                            }
                            if let term = store.terminal(ifRunning: hq.tab.id) {
                                SessionSurface(tabID: hq.tab.id, theme: theme) {
                                    TerminalHost(termView: term, theme: theme)
                                }
                            } else {
                                start(hq)
                            }
                        }.frame(maxWidth: .infinity, maxHeight: .infinity)
                        if inspector && wide {
                            WorkspaceStyle.hairline.frame(width: 1)
                            HQActivity(owner: hq.tab.id, access: access).frame(width: min(294, proxy.size.width * 0.32))
                        }
                    }
                }
            } else {
                setup
            }
        }
        .foregroundStyle(WorkspaceStyle.ink)
        .onAppear {
            store.focusHQ()
            if let saved = store.headquarters?.tab.provider { agent = saved }
        }
        .sheet(item: $proposed) { hq in
            if let initial = CoordinatorAccess(tab: hq.tab, group: hq.group) {
                CoordinatorSheet(tab: hq.tab, group: hq.group, initial: initial, proposed: hq)
                    .environmentObject(store)
            }
        }
    }

    private var setup: some View {
        let existing = store.headquarters.map { hub.state.access[$0.tab.id] != nil || store.terminal(ifRunning: $0.tab.id) != nil } ?? false
        let projects = store.groups.filter { CoordinatorAccess.root($0) != nil }
        return GeometryReader { proxy in
            ScrollView {
                VStack(alignment: .leading, spacing: 22) {
                    VStack(alignment: .leading, spacing: 9) {
                        Image(systemName: "building.2").font(.system(size: 24, weight: .medium))
                            .foregroundStyle(WorkspaceStyle.accent).frame(width: 52, height: 52)
                            .background(WorkspaceStyle.accent.opacity(0.1), in: RoundedRectangle(cornerRadius: 15))
                        Text("Coordinate your projects").font(.system(size: 28, weight: .semibold)).tracking(-0.9)
                        Text("Use one conversation to check progress, delegate tasks and follow up with agents across local projects.")
                            .font(.system(size: 14)).foregroundStyle(WorkspaceStyle.muted)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    VStack(alignment: .leading, spacing: 14) {
                        if !enabled {
                            Text("Enable “Give sessions the omux command” in Settings → Sessions to use HQ.")
                            Button("Open Settings") { openSettings() }.buttonStyle(WorkspaceButton(primary: true))
                        } else if let issue = hub.issue {
                            Text(issue).foregroundStyle(WorkspaceStyle.amber)
                        } else if projects.isEmpty {
                            Text("Open a local project folder to get started.")
                            Button("Open folder…") { store.openFolderPanel() }.buttonStyle(WorkspaceButton(primary: true))
                        } else if existing, let hq = store.headquarters {
                            Text("Check your project connections before continuing.")
                            Button("Manage access") { store.coordinatingID = hq.tab.id }.buttonStyle(WorkspaceButton(primary: true))
                        } else {
                            Text("HQ agent").fontWeight(.semibold)
                            ViewThatFits(in: .horizontal) {
                                HStack(spacing: 8) {
                                    ForEach(SessionProvider.allCases.filter(\.isAgent)) { option in
                                        Button { agent = option } label: {
                                            HStack(spacing: 7) {
                                                if let logo = ProviderLogo.image(for: option) {
                                                    Image(nsImage: logo).resizable().scaledToFit().frame(width: 17, height: 17)
                                                }
                                                Text(option.label).fixedSize()
                                            }.padding(.horizontal, 12).frame(maxWidth: .infinity, minHeight: 40)
                                                .background(agent == option ? WorkspaceStyle.accent.opacity(0.09) : WorkspaceStyle.paper,
                                                            in: RoundedRectangle(cornerRadius: 9))
                                                .overlay(RoundedRectangle(cornerRadius: 9)
                                                    .strokeBorder(agent == option ? WorkspaceStyle.accent : WorkspaceStyle.stroke))
                                                .contentShape(Rectangle())
                                        }.buttonStyle(.plain).accessibilityAddTraits(agent == option ? .isSelected : [])
                                    }
                                }
                                Picker("HQ agent", selection: $agent) {
                                    ForEach(SessionProvider.allCases.filter(\.isAgent)) { Text($0.label).tag($0) }
                                }.labelsHidden()
                            }
                            Text("Choose which projects this agent can read or control. Access starts off for every project.")
                                .font(.callout).foregroundStyle(WorkspaceStyle.muted).fixedSize(horizontal: false, vertical: true)
                            Button("Connect projects…", systemImage: "plus") {
                                do {
                                    let hq = try Headquarters.prepare(agent: agent, existing: store.headquarters)
                                    if hq.id == store.headquarters?.id { store.coordinatingID = hq.tab.id }
                                    else { proposed = hq }
                                } catch { Store.showError("Couldn’t prepare HQ", error.localizedDescription) }
                            }.buttonStyle(WorkspaceButton(primary: true))
                        }
                    }.font(.system(size: 13)).padding(20).frame(maxWidth: .infinity, alignment: .leading).workspacePanel()
                }.frame(maxWidth: 470).padding(24).frame(maxWidth: .infinity, minHeight: proxy.size.height)
            }
        }
    }

    private func start(_ hq: Headquarters) -> some View {
        VStack(spacing: 14) {
            if let agent = hq.tab.provider, let logo = ProviderLogo.image(for: agent) {
                Image(nsImage: logo).resizable().scaledToFit().frame(width: 32, height: 32)
            }
            Text(hq.group.provider.label + " for HQ").font(.system(size: 22, weight: .semibold))
            Text("Your projects are connected. Start the agent when you’re ready to chat.")
                .foregroundStyle(WorkspaceStyle.muted).multilineTextAlignment(.center).frame(maxWidth: 320)
            Button("Start HQ", systemImage: "play.fill") { store.start(hq.tab.id) }
                .buttonStyle(WorkspaceButton(primary: true))
        }.padding(24).frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

private struct HQActivity: View {
    @EnvironmentObject private var store: Store
    @ObservedObject private var hub = CoordinatorHub.shared
    let owner: UUID
    let access: CoordinatorAccess

    var body: some View {
        let groups = store.groups.filter { access.mode($0) != .off }
        let jobs = hub.state.jobs.filter { $0.owner == owner }.sorted {
            if ($0.state == .review) != ($1.state == .review) { return $0.state == .review }
            return $0.changed > $1.changed
        }
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                Text("Connected projects · \(groups.count)").font(.headline)
                ForEach(groups) { group in
                    let sessions = group.tabs.compactMap { store.runtime[$0.id] }
                    let waiting = sessions.lazy.filter(\.needsDecision).count
                    let working = sessions.lazy.filter { $0.statusState == .working }.count
                    Button { store.browse(.overview, in: group) } label: {
                        HStack(spacing: 8) {
                            WorkspaceProjectIcon(group: group, size: 23)
                            VStack(alignment: .leading, spacing: 3) {
                                Text(group.name).fontWeight(.medium).lineLimit(1)
                                Text(waiting > 0 ? "\(waiting) need attention" : working > 0 ? "\(working) working" : "Idle")
                                    .foregroundStyle(waiting > 0 ? WorkspaceStyle.amber : working > 0 ? WorkspaceStyle.accent : WorkspaceStyle.muted)
                            }
                            Spacer(minLength: 0)
                            Text(access.mode(group).rawValue).font(.caption).foregroundStyle(WorkspaceStyle.muted)
                        }.contentShape(Rectangle())
                    }.buttonStyle(.plain).help("Open " + group.name)
                    if access.mode(group) == .control {
                        CoordinatorSessions(group: group, owner: owner)
                    }
                }
                Divider()
                Text("Activity").font(.headline)
                if jobs.isEmpty {
                    Text("Delegated prompts will appear here.").foregroundStyle(WorkspaceStyle.muted)
                } else {
                    ForEach(jobs.prefix(12)) { job in
                        Button {
                            store.coordinatorActivityID = owner
                            store.coordinatingID = owner
                        } label: {
                            VStack(alignment: .leading, spacing: 4) {
                                Text(store.tab(job.session)?.name ?? "Closed session").fontWeight(.medium).lineLimit(1)
                                Text(job.state.rawValue.capitalized + " · " + job.changed.formatted(date: .omitted, time: .shortened))
                                    .foregroundStyle(job.state == .review ? WorkspaceStyle.amber : WorkspaceStyle.muted)
                                if job.state == .review || job.state == .failed, !job.detail.isEmpty {
                                    Text(job.detail).font(.caption).foregroundStyle(WorkspaceStyle.muted)
                                        .multilineTextAlignment(.leading).fixedSize(horizontal: false, vertical: true)
                                }
                            }
                        }.buttonStyle(.plain).help("Manage delegated prompts in Activity")
                    }
                }
                if groups.contains(where: { access.mode($0) == .control }) {
                    Divider()
                    Text("\(hub.state.remaining(owner)) of \(access.daily) actions left · Rolling 24 hours")
                        .foregroundStyle(WorkspaceStyle.muted)
                }
            }.font(.system(size: 12)).padding(18).frame(maxWidth: .infinity, alignment: .leading)
        }.background(WorkspaceStyle.well)
    }
}
