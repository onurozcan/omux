import AppKit
// The core is part of the app: its types are used everywhere without a further import.
@_exported import OmuxCore
import SwiftUI
import UniformTypeIdentifiers

@main
struct OmuxApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var appDelegate
    @StateObject private var store = Store.shared
    @ObservedObject private var systemAppearance = SystemAppearance.shared
    @AppStorage(Prefs.accent) private var accent = "neutral"
    @AppStorage(Prefs.theme) private var themeName = Theme.black.rawValue
    @AppStorage(Prefs.followSystemAppearance) private var followSystem = false
    @AppStorage(Prefs.darkTheme) private var darkThemeName = Theme.black.rawValue
    @AppStorage(Prefs.lightTheme) private var lightThemeName = Theme.light.rawValue

    private var theme: Theme {
        Theme.resolve(followSystem: followSystem, manual: themeName, dark: darkThemeName, light: lightThemeName,
                      systemIsDark: systemAppearance.isDark)
    }

    init() { Prefs.importReleaseSettingsIfBeta() }

    var body: some Scene {
        Window(Persistence.usesBetaProfile ? "omux Beta" : "omux", id: "main") {
            ContentView()
                .environmentObject(store)
                .tint(Color(nsColor: Appearance.accent(accent, theme: theme)))
                .frame(minWidth: 720, minHeight: 420)
        }
        .defaultSize(width: 1240, height: 780)
        .windowStyle(.hiddenTitleBar)
        // Folders and omux:// links go to the app delegate. Left to SwiftUI, an open event closes
        // the window to route it, and closing the main window is how omux quits.
        .handlesExternalEvents(matching: [])
        .commands { AppCommands(store: store) }

        Settings { SettingsView() }
    }
}

enum Prefs {
    static let confirmQuit = "confirmQuit"
    static let showFolderPath = "showFolderPath"
    static let sidebarDensity = "sidebarDensity"
    static let sidebarLayout = "sidebarLayout"
    static let usageInterval = "usageInterval"
    static let theme = "theme"
    static let followSystemAppearance = "followSystemAppearance"
    static let darkTheme = "darkTheme"
    static let lightTheme = "lightTheme"
    static let autoResume = "autoResume"
    static let showFiles = "showFiles"
    static let showSidebar = "showSidebar"
    static let filesByDate = "filesByDate"
    static let filesBrowserCollapsed = "filesBrowserCollapsed"
    static let previewWrapLines = "previewWrapLines"
    static let panelTab = "panelTab"
    static let fontFamily = "fontFamily"
    static let fontSize = "fontSize"
    static let notifyNeedsYou = "notifyNeedsYou"
    static let notifyDone = "notifyDone"
    static let notifyPrograms = "notifyPrograms"
    /// "banner" (default) or "sound".
    static let notifyStyle = "notifyStyle"
    /// A macOS alert sound name, or "Default".
    static let notifySound = "notifySound"
    static let welcomed = "welcomed"
    /// Sessions get the `omux` command line tool. On by default.
    static let cliEnabled = "cliEnabled"
    /// Where a link clicked in a session opens: "omux" (its Browser panel, the default) or "system" (the default browser).
    static let openLinksIn = "openLinksIn"
    /// The rail starts with Home: to-dos, sessions that need you, the week's figures. On by default.
    static let homeEnabled = "homeEnabled"
    /// Which agent ▶ starts in a plain shell session: "claude" or "codex".
    static let playAgent = "playAgent"
    /// What ▶ does for an agent with no saved conversation: "fresh" or "continue" (the folder's latest).
    static let startWithoutHistory = "startWithoutHistory"
    /// New Claude Code sessions start in bypass permissions mode. Off by default.
    static let bypassPermissions = "bypassPermissions"
    /// How agent sessions show in the main panel: "terminal" (default) or "transcript".
    static let sessionView = "sessionView"
    static let accent = "accent"
    static let colorBlindPalette = "colorBlindPalette"
    static let transcriptFont = "transcriptFont"
    static let transcriptSize = "transcriptSize"
    static let transcriptWidth = "transcriptWidth"
    static let transcriptLayout = "transcriptLayout"
    static let transcriptDensity = "transcriptDensity"
    static let transcriptBubbles = "transcriptBubbles"
    static let transcriptTimestamps = "transcriptTimestamps"

    static let all = [confirmQuit, showFolderPath, usageInterval, theme, followSystemAppearance, darkTheme, lightTheme,
                      autoResume, showFiles, showSidebar, filesByDate,
                      filesBrowserCollapsed, previewWrapLines, panelTab, fontFamily, fontSize,
                      notifyNeedsYou, notifyDone, notifyPrograms, cliEnabled, openLinksIn, homeEnabled, playAgent, startWithoutHistory, bypassPermissions,
                      sessionView, accent, transcriptFont, transcriptSize, transcriptWidth, transcriptDensity, transcriptBubbles, transcriptTimestamps]

    /// A beta build (./build.sh --beta) starts out with the release app's settings, such as
    /// the theme and font, instead of the defaults. Only on its first launch.
    static func importReleaseSettingsIfBeta() {
        let flag = "importedReleaseSettings"
        guard Persistence.usesBetaProfile, !UserDefaults.standard.bool(forKey: flag),
              let release = UserDefaults(suiteName: "net.pf1.omux") else { return }
        for key in all {
            if let value = release.object(forKey: key) { UserDefaults.standard.set(value, forKey: key) }
        }
        UserDefaults.standard.set(true, forKey: flag)
    }
}

/// File › Machines…: Settings, on its Machines page.
private struct MachinesMenuItem: View {
    @Environment(\.openSettings) private var openSettings
    var body: some View {
        Button("Machines…") {
            UserDefaults.standard.set(SettingsView.Pane.machines.rawValue, forKey: SettingsView.paneKey)
            openSettings()
        }
    }
}

/// Keeps the close, minimize and zoom buttons visible while the toolbar is hidden. Hiding the
/// window toolbar removes them on some macOS versions; keeping the toolbar instead leaves an
/// invisible strip that pushes the content down and swallows clicks on the sidebar's buttons.
/// Closing this (the main) window quits omux, so its sessions don't keep running in the background.
private struct WindowChrome: NSViewRepresentable {
    func makeNSView(context: Context) -> ChromeView { ChromeView() }

    func updateNSView(_ view: ChromeView, context: Context) {
        DispatchQueue.main.async { ChromeView.configure(view.window) }
    }

    final class ChromeView: NSView {
        private var observers: [NSObjectProtocol] = []

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            observers.forEach(NotificationCenter.default.removeObserver)
            observers = []
            guard let window else { return }
            DispatchQueue.main.async { Self.configure(window) }
            // SwiftUI hides the buttons again whenever it updates the window, which happens at no
            // fixed moment (switching sessions, opening panels, resizing). didUpdate comes after every
            // event the window handles, and configure only writes what has changed, so it stays cheap.
            let refresh: [Notification.Name] = [NSWindow.didUpdateNotification, NSWindow.didBecomeKeyNotification,
                                                NSWindow.didResizeNotification, NSWindow.didExitFullScreenNotification]
            for name in refresh {
                observers.append(NotificationCenter.default.addObserver(forName: name, object: window, queue: .main) { [weak window] _ in
                    MainActor.assumeIsolated { Self.configure(window) }
                })
            }
            observers.append(NotificationCenter.default.addObserver(forName: NSWindow.willCloseNotification, object: window, queue: .main) { [weak window] _ in
                MainActor.assumeIsolated { AppDelegate.mainWindowWillClose(window) }
            })
        }

        deinit { observers.forEach(NotificationCenter.default.removeObserver) }

        static func configure(_ window: NSWindow?) {
            guard let window else { return }
            let style: NSWindow.StyleMask = [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView]
            if !window.styleMask.isSuperset(of: style) { window.styleMask.formUnion(style) }
            if !window.titlebarAppearsTransparent { window.titlebarAppearsTransparent = true }
            if window.titleVisibility != .hidden { window.titleVisibility = .hidden }
            // In full screen macOS slides the title bar in and out itself; forcing it visible there
            // would pin it over the sessions.
            let fullScreen = window.styleMask.contains(.fullScreen)
            let frameView = window.contentView?.superview
            // Keep AppKit's actual window buttons, including their menus and hit areas, centered in the taller header.
            if Persistence.workspaceEnabled, !fullScreen, let frameView,
               let close = window.standardWindowButton(.closeButton), let bar = close.superview?.superview,
               bar.superview === frameView, bar.frame.height <= WorkspaceStyle.headerHeight {
                let center = close.convert(close.bounds, to: frameView).midY
                let top = frameView.isFlipped ? frameView.bounds.minY : frameView.bounds.maxY
                let delta = top + (frameView.isFlipped ? 1 : -1) * (WorkspaceStyle.headerHeight / 2).rounded() - center
                if abs(delta) >= 1 { bar.setFrameOrigin(CGPoint(x: bar.frame.minX, y: bar.frame.minY + delta)) }
            }
            // The title bar also draws the light edge along the window's top. It stays there when the
            // buttons move down; moved with them, it was a line across the header.
            if let bar = window.standardWindowButton(.closeButton)?.superview?.superview,
               let edge = bar.subviews.first(where: { $0.className == "_NSTitlebarDecorationView" }) {
                var y = bar.bounds.minY
                if !fullScreen, let frameView, bar.superview === frameView {
                    let top = bar.convert(CGPoint(x: 0, y: frameView.isFlipped ? frameView.bounds.minY : frameView.bounds.maxY), from: frameView).y
                    y = bar.isFlipped ? top : top - edge.frame.height
                }
                if abs(edge.frame.minY - y) >= 0.5 { edge.setFrameOrigin(CGPoint(x: edge.frame.minX, y: y)) }
            }
            for type in [NSWindow.ButtonType.closeButton, .miniaturizeButton, .zoomButton] {
                guard let button = window.standardWindowButton(type) else { continue }
                if button.isHidden { button.isHidden = false }
                if button.alphaValue < 1 { button.alphaValue = 1 }
                guard !fullScreen else { continue }
                // Hiding the window toolbar can hide the title bar view that holds the buttons, so
                // showing the buttons alone isn't enough. Walk up to the window's frame view.
                var parent = button.superview
                while let view = parent, view !== frameView {
                    if view.isHidden { view.isHidden = false }
                    if view.alphaValue < 1 { view.alphaValue = 1 }
                    parent = view.superview
                }
            }
        }
    }
}

struct ContentView: View {
    @EnvironmentObject var store: Store
    @Environment(\.openWindow) private var openWindow
    @ObservedObject private var systemAppearance = SystemAppearance.shared
    @AppStorage(Prefs.theme) private var themeName = Theme.black.rawValue
    @AppStorage(Prefs.followSystemAppearance) private var followSystem = false
    @AppStorage(Prefs.darkTheme) private var darkThemeName = Theme.black.rawValue
    @AppStorage(Prefs.lightTheme) private var lightThemeName = Theme.light.rawValue
    @AppStorage(Prefs.fontFamily) private var fontFamily = ""
    @AppStorage(Prefs.fontSize) private var fontSize = Fonts.defaultSize
    @AppStorage(Prefs.showFiles) private var showFiles = false
    @AppStorage(Prefs.showSidebar) private var showSidebar = true
    @AppStorage(Prefs.sidebarLayout) private var sidebarLayout = "rail"
    @AppStorage(Prefs.accent) private var accentChoice = "neutral"
    @AppStorage(Prefs.colorBlindPalette) private var colorBlindPalette = false
    @AppStorage("panelWidth") private var legacyWidth = 250.0
    @AppStorage("railShowNames") private var projectNames = false
    private var namedRail: Bool { Persistence.workspaceEnabled && sidebarLayout == "rail" && projectNames }
    @AppStorage(Prefs.sessionView) private var defaultSessionView = "terminal"
    @ObservedObject private var inspector = SessionInspector.shared
    @ObservedObject private var rail = RailState.shared

    private var inspectorProject: UUID? {
        guard Persistence.workspaceEnabled else { return nil }
        if let visible = store.visibleSelection { return visible.project }
        return sidebarLayout == "rail" ? rail.shownGroup(in: store.groups, selected: store.selectedGroup)?.id : store.selectedGroup?.id
    }

    /// Keep the preview local. Publishing each step to the inspector would redraw the
    /// conversation and save settings many times a second.
    @State private var panelDrag: PanelDrag?

    private var panelOwner: PanelDrag.Owner? {
        // HQ has its own activity panel and never owns the session inspector.
        guard panelShown else { return nil }
        guard Persistence.workspaceEnabled else { return .legacy(store.selectedGroup?.id) }
        // Selection and the inspector's saved layout can change on different updates.
        guard inspector.project == inspectorProject else { return nil }
        return .project(inspector.project, expanded: inspector.expanded)
    }

    private var panelWidth: Double {
        if let panelDrag, panelDrag.owner == panelOwner { return panelDrag.width }
        guard Persistence.workspaceEnabled else { return legacyWidth }
        return inspector.expanded ? PanelHandle.maxWidth : inspector.layout.width
    }

    private func endPanelDrag(_ drag: PanelDrag) {
        drag.commit(ifCurrent: panelOwner, inspector: inspector) { legacyWidth = $0 }
    }

    /// Room for the right panel beside the session, and no more than the panel's own width.
    /// Under the panel's least width the panel is left out, until the window is wider or the
    /// session list closes. Before the first layout it has all the room it wants.
    @State private var panelRoom: CGFloat = .infinity
    /// The same room without the cap, for the handle: read while dragging, so a resize of the
    /// window redraws nothing on its account.
    @State private var panelLimit = PanelLimit()
    @ObservedObject private var home = HomeState.shared
    /// The session list is closed and the projects are on a rail: the rail stays, by itself.
    private var railAlone: Bool { !showSidebar && (Persistence.workspaceEnabled || sidebarLayout == "rail") }
    private var railWidth: CGFloat { Persistence.workspaceEnabled ? WorkspaceStyle.railWidth : ProjectRail.width }
    private var shellGap: CGFloat { Persistence.workspaceEnabled ? 0 : Glass.gap }

    /// The sidebar closes like the right panel does, and stays closed across launches.
    private var columns: Binding<NavigationSplitViewVisibility> {
        Binding(get: { showSidebar ? .all : .detailOnly }, set: { showSidebar = $0 != .detailOnly })
    }

    private var theme: Theme {
        Theme.resolve(followSystem: followSystem, manual: themeName, dark: darkThemeName, light: lightThemeName,
                      systemIsDark: systemAppearance.isDark)
    }

    /// What the session keeps for itself, whatever else is open beside it.
    static let sessionMinWidth: CGFloat = 360

    // Leave space for all visible columns before allocating the inspector.
    private var splitAllowance: CGFloat {
        guard Persistence.workspaceEnabled, let layout = store.shownLayout, !home.shown else { return 0 }
        return max(0, CGFloat(layout.tracks(.horizontal)) * 285 + 16 - Self.sessionMinWidth)
    }

    private var panelFits: Bool { panelRoom >= PanelHandle.minWidth }

    /// The right panel is on screen: asked for, and the window has the room for it.
    private var panelShown: Bool {
        guard panelFits, !home.shown, !store.showStats else { return false }
        guard Persistence.workspaceEnabled else { return showFiles }
        let own = store.selectedGroup?.sessionView
        let candidates = store.shownLayout?.ids ?? [store.selectedTabID].compactMap { $0 }
        let transcript = candidates.contains { store.composerSessions.contains($0) || store.usesGemini($0) || (own?.isEmpty == false ? own : defaultSessionView) == "transcript" }
        return inspector.layout.shown(transcript: transcript, terminalDefault: showFiles)
    }

    /// The detail column was laid out this wide: what that leaves the right panel.
    private func measure(_ width: CGFloat) {
        let room = width - Self.sessionMinWidth - Glass.gap * 2
        panelLimit.width = room
        panelRoom = min(room, panelWidth)
    }

    /// Changes follow the selected session and its folder, which may be its project's.
    private var changesKey: String {
        let tab = store.selectedTab
        return "\(tab?.id.uuidString ?? "")|\(tab.flatMap(store.gitLocation(of:)) ?? "")|\(tab?.worktree?.branch ?? "")"
    }

    private var filesProject: TabGroup? { store.filesProject(shown: inspectorProject) }

    /// Folder the file panel shows: the selected session's folder, else its project's.
    private var projectRoot: URL {
        let path = store.selectedTab?.directory ?? filesProject?.directory ?? NSHomeDirectory()
        return URL(fileURLWithPath: (path as NSString).expandingTildeInPath)
    }

    var body: some View {
        NavigationSplitView(columnVisibility: columns) {
            Sidebar(theme: theme)
                // Neutral leaves the sidebar its colour: the rest of the window goes grey.
                .tint(Color(nsColor: accentChoice == "neutral" ? .controlAccentColor : Appearance.accent(accentChoice, theme: theme)))
                .toolbar(removing: .sidebarToggle)
                // The column's width limits, set on the column itself. Inside `Sidebar` they
                // never reach the split view past the tint and toolbar modifiers on it: the
                // column came up as wide as its content, 144 points with a letter of each
                // session's name, and could be dragged past either limit.
                .navigationSplitViewColumnWidth(min: namedRail ? 354 : Persistence.workspaceEnabled ? 245 : sidebarLayout == "rail" ? 228 : 200,
                                                ideal: namedRail ? 405 : Persistence.workspaceEnabled ? WorkspaceStyle.columnWidth : sidebarLayout == "rail" ? 268 : 250, max: Persistence.workspaceEnabled ? 430 : 420)
        } detail: {
            HStack(spacing: 0) {
                // Room for the rail, which lies over this edge so it can open across the session.
                if railAlone { Color.clear.frame(width: railWidth) }
                if store.showStats {
                    StatsView(theme: theme, showSidebar: $showSidebar)
                        .frame(minWidth: 360)
                        .ignoresSafeArea(.container, edges: .top)
                } else {
                VStack(spacing: 0) {
                    Group {
                        if Persistence.workspaceEnabled && home.shown {
                            WorkspaceHeader(showSidebar: $showSidebar)
                        } else {
                            SessionHeader(theme: theme, panelShown: panelShown, showSidebar: $showSidebar)
                        }
                    }
                        // Above the panes: their layout is measured with GeometryReader, which
                        // otherwise paints over the header.
                        .zIndex(1)
                    // Over the terminal, so a notice doesn't resize the session.
                    ZStack(alignment: .top) {
                        if home.shown {
                            if Persistence.workspaceEnabled { WorkspaceContent(theme: theme) }
                            else { HomeView(theme: theme) }
                        } else if let shown = store.shownLayout {
                            VStack(spacing: 0) {
                                PaneTree(node: shown, theme: theme)
                                    .padding(.horizontal, Persistence.workspaceEnabled ? 8 : 0)
                                    .padding(.top, Persistence.workspaceEnabled ? 6 : 0)
                                PaneComposeBar(theme: theme)
                            }
                            .background(Persistence.workspaceEnabled ? WorkspaceStyle.background : Color(nsColor: theme.chrome))
                        } else if let id = store.selectedTabID, let term = store.terminal(for: id) {
                            DropIntoPane(target: id) { hooks in
                                SessionSurface(tabID: id, theme: theme, hooks: hooks) {
                                    TerminalHost(termView: term, theme: theme, onDragEdge: hooks.edgeChanged, onDropSession: hooks.dropped)
                                }
                            }
                        } else if Persistence.workspaceEnabled {
                            SessionStartView(tabID: nil)
                        } else {
                            ContentUnavailableView("No session", systemImage: "terminal", description: Text("Press ⌘T to start one."))
                                .frame(maxWidth: .infinity, maxHeight: .infinity)
                                .background(Color(nsColor: theme.background))
                        }
                        NoticeStack(theme: theme)
                    }
                    .sessionSurface()
                    .padding(.bottom, shellGap)
                    .padding(.leading, shellGap)
                    .padding(.trailing, panelShown ? 0 : shellGap)
                }
                .frame(minWidth: Self.sessionMinWidth)
                .ignoresSafeArea(.container, edges: .top)
                }
                if panelShown {
                    // As narrow as the sidebar by default; the gutter on its edge resizes it.
                    // In a window too narrow for that width it takes what the session can spare.
                    PanelHandle(width: panelWidth, limit: panelLimit, owner: panelOwner, drag: $panelDrag, onEnd: endPanelDrag)
                        .id(panelOwner)
                    RightPanel(root: projectRoot, project: filesProject, theme: theme)
                        .frame(width: min(panelWidth, panelRoom))
                        .padding(.bottom, shellGap)
                        .padding(.trailing, shellGap)
                        .ignoresSafeArea(.container, edges: .top)
                }
            }
            // The column is as wide as the window leaves it, whatever is in it. With the panel
            // counted in, the window could be narrower than its columns: the rail was cut off on
            // one side and the panel on the other. The panel is the part that gives way.
            .frame(minWidth: Self.sessionMinWidth + (railAlone ? railWidth : 0), maxWidth: .infinity)
            .onGeometryChange(for: CGFloat.self) { $0.size.width - splitAllowance - (railAlone ? railWidth : 0) } action: { measure($0) }
            // What the cards float on: the rail's own surface, carried across the window.
            .background {
                if Persistence.workspaceEnabled { WorkspaceStyle.background.ignoresSafeArea() }
                else { Glass.backdrop(theme).ignoresSafeArea() }
            }
            // Each pane ignores the title bar inset itself, so the session header and the panel's
            // tabs sit level with the sidebar's buttons. On the split view alone it doesn't reach them.
            .overlay(alignment: .leading) {
                if railAlone {
                    StandaloneRail(theme: theme) { withAnimation(.easeInOut(duration: 0.2)) { showSidebar = true } }
                        .ignoresSafeArea(.container, edges: .top)
                }
            }
        }
        .toolbar(.hidden, for: .windowToolbar)
        .overlay { if Persistence.workspaceEnabled { ThreadSwitcher() } }
        .background(WindowChrome())
        .preferredColorScheme(theme.colorScheme)
        .background(Color(nsColor: theme.chrome))
        .onChange(of: inspectorProject, initial: true) { _, id in inspector.select(id) }
        .onChange(of: panelOwner) { _, owner in
            if let active = panelDrag, active.owner != owner { panelDrag = nil }
        }
        .onChange(of: store.visibleSelection, initial: true) { _, visible in
            if inspector.turn?.tabID != store.selectedTabID { inspector.turn = nil }
            if visible != nil { RailState.shared.noteSelection(in: store) }
        }
        .onChange(of: theme) { _, _ in store.applyAppearance() }
        .onChange(of: fontFamily) { _, _ in store.applyAppearance() }
        .onChange(of: fontSize) { _, _ in store.applyAppearance() }
        .onChange(of: colorBlindPalette) { _, _ in
            store.objectWillChange.send()
            home.objectWillChange.send()
        }
        .onChange(of: store.previewRequest) { _, path in if path != nil { store.showPanel(.files) } }
        .onChange(of: panelWidth) { _, width in panelRoom = min(panelLimit.width, width) }
        // Asked for while it has no room, the panel takes the session list's place.
        .onChange(of: panelFits, initial: true) { _, fits in store.panelFits = fits }
        .onChange(of: changesKey, initial: true) { _, _ in
            let tab = store.selectedTab
            Changes.shared.track(tabID: tab?.id, dir: tab.flatMap(store.gitLocation(of:)), worktree: tab?.worktree)
        }
        .sheet(item: $store.newWorktreeGroupID) { WorktreeSheet(groupID: $0).environmentObject(store) }
        .sheet(isPresented: $store.showQuickSwitcher) {
            if Persistence.workspaceEnabled { WorkspaceSwitcher().environmentObject(store) }
            else { QuickSwitcher().environmentObject(store) }
        }
        .sheet(isPresented: $store.showConversationSearch) { ConversationSearchView().environmentObject(store) }
        .sheet(isPresented: $store.showRecentSessions) { RecentSessionsSheet().environmentObject(store) }
        .sheet(isPresented: $store.showRemoteProject) { RemoteProjectSheet().environmentObject(store) }
        .sheet(isPresented: $store.showWelcome) { WelcomeSheet().environmentObject(store) }
        .sheet(item: $store.editingTabID) { TabEditSheet(tabID: $0).environmentObject(store) }
        .sheet(item: $store.coordinatingID) { id in
            if let tab = store.tab(id), let group = store.group(containing: id),
               let access = CoordinatorAccess(tab: tab, group: group) {
                CoordinatorSheet(tab: tab, group: group, initial: access, activity: store.coordinatorActivityID == id)
                    .environmentObject(store)
                    .onDisappear { store.coordinatorActivityID = nil }
            }
        }
        .sheet(item: $store.editingGroupID) { GroupEditSheet(groupID: $0).environmentObject(store) }
        .onAppear {
            AppDelegate.openWindow = openWindow
            if Persistence.workspaceEnabled {
                WorkspaceSettings.shared.layout.prune(groups: store.groups)
                FlowHub.shared.start()
                if CommandLine.arguments.contains("--hq") {
                    store.browse(.hq)
                } else if CommandLine.arguments.contains("--home") || (store.selectedTabID == nil && UserDefaults.standard.object(forKey: Prefs.homeEnabled) as? Bool != false) {
                    store.browse(.workspace)
                }
                if CommandLine.arguments.contains("--workflows") { FlowHub.shared.show() }
            }
            // The transcript's page is loaded before the first session asks for it.
            if UserDefaults.standard.string(forKey: Prefs.sessionView) == "transcript" || store.groups.contains(where: { $0.sessionView == "transcript" }) {
                TranscriptPages.shared.warm("single")
            }
        }
    }
}

/// Slim strip above the terminal: name, live status, folder and stop/start.
struct SessionHeader: View {
    @EnvironmentObject var store: Store
    let theme: Theme
    /// The right panel is on screen. Asked for, it can still be left out of a narrow window.
    let panelShown: Bool
    @Binding var showSidebar: Bool
    @AppStorage(Prefs.sidebarLayout) private var sidebarLayout = "rail"

    var body: some View { WithRuntime(store.selectedTabID) { _ in sessionBody } }

    /// Drawn again whenever this session's live state changes; see `WithRuntime`.
    @ViewBuilder private var sessionBody: some View {
        HStack(spacing: 6) {
            if Persistence.workspaceEnabled {
                if !showSidebar { SidebarControls() }
                if showSidebar, let group = store.selectedGroup {
                    Button { store.browse(.overview, in: group) } label: {
                        HStack(spacing: 7) {
                            WorkspaceProjectIcon(group: group, size: 20)
                            Text(group.name).lineLimit(1).frame(maxWidth: 104, alignment: .leading).fixedSize(horizontal: false, vertical: true)
                                .font(.system(size: 12.5, weight: .medium)).foregroundStyle(WorkspaceStyle.text)
                        }
                    }.buttonStyle(.plain).help("Open " + WorkspacePage.overview.title)
                    Image(systemName: "chevron.right").font(.system(size: 10)).foregroundStyle(WorkspaceStyle.faint)
                }
            } else {
                Button { withAnimation(.easeInOut(duration: 0.2)) { showSidebar.toggle() } } label: { Image(systemName: "sidebar.leading") }
                    .foregroundStyle(showSidebar ? .primary : .secondary)
                .help(sidebarLayout == "rail" ? "Session list (⌃⌘S). Closed, the sessions are tabs up here and the project rail stays." : "Sidebar (⌃⌘S)")
            }
            if let shown = store.shownLayout {
                // Every pane has its own header; this one names the project they belong to.
                Image(systemName: "folder").foregroundStyle(.tertiary)
                Text(store.selectedGroup?.name ?? "Panes")
                    .font(.system(size: 11, weight: .semibold))
                    .lineLimit(1)
                Text("\(shown.ids.count) panes")
                    .font(.caption2)
                    .foregroundStyle(.secondary)
                Spacer()
            } else if let tab = store.selectedTab {
                let rt = store.runtime[tab.id] ?? TabRuntime()
                // With the session list closed, the project's sessions are tabs here.
                let tabbed = !showSidebar && sidebarLayout == "rail"
                if tabbed, let group = store.selectedGroup {
                    SessionTabs(group: group)
                } else {
                    StatusDot(color: rt.statusColor ?? tab.color.color ?? Color.secondary.opacity(0.4), pulsing: rt.statusState == .working, size: 8)
                    Text(tab.name)
                        .font(.system(size: Persistence.workspaceEnabled ? 13 : 11, weight: .semibold))
                        .lineLimit(1)
                        // In a narrow header the name is the last to be cut short.
                        .layoutPriority(1)
                    if store.provider(of: tab).isAgent {
                        // Whole, after the name has its room, or not at all: cut short it was a
                        // lone ellipsis, and before that a second line.
                        ViewThatFits(in: .horizontal) {
                            Text(store.provider(of: tab).label).font(.caption2).foregroundStyle(.tertiary).fixedSize()
                            Color.clear.frame(width: 0, height: 0)
                        }
                        .layoutPriority(0.5)
                    }
                    if let line = rt.statusLine(showFolder: false) {
                        Text(line)
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                    }
                }
                if rt.awaitsPermission {
                    PermissionButtons(tabID: tab.id).controlSize(.mini)
                }
                if !tabbed { Spacer() }
                if store.transcriptProvider(of: tab) == .claude { AgentPill(tabID: tab.id) }
                else { SessionAgents(tabID: tab.id, compact: true, activeOnly: true) }
                if let worktree = tab.worktree {
                    PullRequestChip(tabID: tab.id)
                    BranchChip(tabID: tab.id, worktree: worktree)
                } else if let cwd = rt.cwd, !tabbed {
                    Text((cwd as NSString).abbreviatingWithTildeInPath)
                        .font(.caption2)
                        .foregroundStyle(.tertiary)
                        .lineLimit(1)
                        .truncationMode(.head)
                }
                if rt.busy {
                    Button { store.stop(tab.id) } label: {
                        Image(systemName: "stop.fill").font(.system(size: 8)).frame(width: 14, height: 14).contentShape(Rectangle())
                    }
                    .help("Interrupt (Ctrl-C)")
                } else if !rt.agentConnected {
                    Button { store.start(tab.id) } label: {
                        Image(systemName: "play.fill").font(.system(size: 8)).frame(width: 14, height: 14).contentShape(Rectangle())
                    }
                    .help("Start or continue this session")
                }
            } else {
                Spacer()
            }
            if store.shownLayout == nil, let id = store.selectedTabID, SessionViewMode.showsTranscript(id, store: store),
               let transcript = TranscriptModels.shared.existing(id) {
                SessionReadout(tabID: id, model: transcript)
            }
            if store.isMaximized {
                Button { store.restoreSplit() } label: { Image(systemName: "arrow.down.right.and.arrow.up.left") }
                    .help("Back to side by side")
            }
            // One button for splitting, in plain sight: a shell beside or below this session,
            // or another session of the project next to it. Each pane has its own once there are panes.
            if store.shownLayout == nil, let id = store.selectedTabID {
                if Persistence.workspaceEnabled, !SessionViewMode.showsTranscript(id, store: store) {
                    Button { store.composerSessions.insert(id) } label: { Image(systemName: "text.bubble") }
                        .help("Open the composer for this session")
                }
                Menu {
                    Button("New Shell to the Right") { store.splitWithShell(id, axis: .horizontal) }
                    Button("New Shell Below") { store.splitWithShell(id, axis: .vertical) }
                    let others = (store.selectedGroup?.tabs ?? []).filter { $0.id != id }
                    if !others.isEmpty {
                        Section("Show beside this session") {
                            ForEach(others) { other in
                                Button(other.name) { store.splitPane(id, with: other.id, axis: .horizontal) }
                            }
                        }
                    }
                } label: {
                    Image(systemName: "rectangle.split.2x1")
                        .font(.system(size: 11.5, weight: .medium))
                        .frame(width: 22, height: 22)
                        .contentShape(Rectangle())
                }
                .menuStyle(.button)
                .buttonStyle(.plain)
                .menuIndicator(.hidden)
                .fixedSize()
                .help("Split: a shell or another session beside this one")
            }
            if Persistence.workspaceEnabled, store.promptTarget != nil {
                ReadingModeButton()
            }
            Button { store.togglePanel() } label: { Image(systemName: "sidebar.trailing") }
                .foregroundStyle(panelShown ? .primary : .secondary)
                .help("Toggle inspector (⌥⌘F)")
        }
        .buttonStyle(IconButtonStyle())
        .foregroundStyle(.secondary)
        .font(.system(size: 11))
        .padding(.horizontal, Persistence.workspaceEnabled ? 16 : 8)
        // With the sidebar closed the header reaches the window's corner: room for its buttons.
        // The rail, when it stays behind, takes the first 46 of those points itself.
        .padding(.leading, showSidebar ? 0 : Persistence.workspaceEnabled ? 17 : sidebarLayout == "rail" ? 68 - ProjectRail.width : 68)
        // On the window's own surface, level with its buttons: the card under it is the session.
        .frame(height: Persistence.workspaceEnabled ? WorkspaceStyle.headerHeight : 28)
        .overlay(alignment: .bottom) { if Persistence.workspaceEnabled { WorkspaceStyle.hairline.frame(height: 1) } }
        .actsAsTitleBar()
    }
}

/// The layout tree as nested splits. There's no divider to see: the gutter between two
/// cards is the handle, and dragging it resizes them.
/// The window's parts as cards: the session list, the session and the right panel each stand
/// on the rail's dark surface with a gutter between them, rounded, with the faint sheen and
/// the light edge the rail's tiles have.
enum Glass {
    static let gap: CGFloat = 6
    static let radius: CGFloat = 10

    @MainActor static func backdrop(_ theme: Theme) -> some View {
        Color(nsColor: theme.chrome).overlay(Color.black.opacity(0.18))
    }
}

extension View {
    @ViewBuilder func sessionSurface() -> some View {
        if Persistence.workspaceEnabled { self }
        else { glassCard() }
    }

    func glassCard() -> some View {
        let shape = RoundedRectangle(cornerRadius: Glass.radius, style: .continuous)
        return clipShape(shape)
            .overlay(alignment: .top) {
                LinearGradient(colors: [.white.opacity(0.055), .white.opacity(0)], startPoint: .top, endPoint: .bottom)
                    .frame(height: 90)
                    .clipShape(UnevenRoundedRectangle(topLeadingRadius: Glass.radius, topTrailingRadius: Glass.radius, style: .continuous))
                    .allowsHitTesting(false)
            }
            .overlay(shape.strokeBorder(Color.primary.opacity(0.11), lineWidth: 1).allowsHitTesting(false))
            .shadow(color: .black.opacity(0.28), radius: 5, y: 2)
    }
}

/// How wide the right panel may be dragged in the window as it is now.
final class PanelLimit {
    var width: CGFloat = .infinity
}

/// One drag belongs to the layout visible at mouse-down. Cancellation only drops
/// this value, so an expanded inspector and the saved width are both unchanged.
@MainActor
struct PanelDrag {
    enum Owner: Hashable {
        case project(UUID?, expanded: Bool)
        case legacy(UUID?)
    }

    let owner: Owner
    private let start: Double
    private(set) var width: Double

    init(owner: Owner, width: Double, limit: CGFloat) {
        self.owner = owner
        // Start at the visible edge, even when the window caps the saved width.
        start = min(width, Double(limit), Double(PanelHandle.maxWidth))
        self.width = start
    }

    mutating func move(by translation: CGFloat, limit: CGFloat) {
        let most = Double(min(limit, PanelHandle.maxWidth))
        width = min(max(start - Double(translation), Double(PanelHandle.minWidth)), most)
    }

    func commit(ifCurrent current: Owner?, inspector: SessionInspector, setLegacy: (Double) -> Void) {
        // A vertical drag or a drag back to the original edge must not replace
        // a larger stored width with the temporary window cap.
        guard owner == current, width != start else { return }
        switch owner {
        case .legacy: setLegacy(width)
        case .project(let id, let expanded):
            guard inspector.project == id, inspector.expanded == expanded else { return }
            if expanded { inspector.expanded = false }
            inspector.change { $0.width = width }
        }
    }
}

/// The gutter between the session and the right panel: drag it to resize the panel.
struct PanelHandle: View {
    static let minWidth: CGFloat = 220
    static let maxWidth: CGFloat = 900

    let width: Double
    /// The panel stops where the session beside it would get too narrow.
    let limit: PanelLimit
    let owner: PanelDrag.Owner?
    @Binding var drag: PanelDrag?
    let onEnd: (PanelDrag) -> Void
    @GestureState private var dragging = false
    @State private var hovering = false

    private func hover(_ inside: Bool) {
        guard inside != hovering else { return }
        hovering = inside
        if inside { NSCursor.resizeLeftRight.push() } else { NSCursor.pop() }
    }

    private func cancel() {
        if let owner, drag?.owner == owner { drag = nil }
    }

    var body: some View {
        Color.clear
            .frame(width: Glass.gap)
            .overlay {
                Color.clear.frame(width: 9).contentShape(Rectangle())
                    .onHover(perform: hover)
                    // Measured in the window: the handle moves with the width it sets, and a drag
                    // measured from the handle itself jumped back and forth under the pointer.
                    .gesture(DragGesture(minimumDistance: 1, coordinateSpace: .global)
                        .updating($dragging) { _, active, _ in active = true }
                        .onChanged { value in
                            guard let owner, limit.width >= Self.minWidth else { cancel(); return }
                            if drag?.owner != owner { drag = PanelDrag(owner: owner, width: width, limit: limit.width) }
                            drag?.move(by: value.translation.width, limit: limit.width)
                        }
                        .onEnded { value in
                            guard var finished = drag, finished.owner == owner else { return }
                            drag = nil
                            guard limit.width >= Self.minWidth else { return }
                            finished.move(by: value.translation.width, limit: limit.width)
                            onEnd(finished)
                        }
                    )
                    // SwiftUI skips onEnded for a cancelled gesture.
                    .onChange(of: dragging) { _, active in if !active { cancel() } }
                    .onDisappear {
                        cancel()
                        hover(false)
                    }
            }
    }
}

/// What a terminal container reports while a session is dragged over it.
struct DropHooks {
    let edgeChanged: (Edge?) -> Void
    let dropped: (UUID, Edge) -> Void
}

/// Lets a session be dropped on the content's edges: from the sidebar, or from another pane.
struct DropIntoPane<Content: View>: View {
    @EnvironmentObject var store: Store
    let target: UUID
    @ViewBuilder let content: (DropHooks) -> Content
    @State private var dropEdge: Edge?
    @State private var size: CGSize = .zero

    var body: some View {
        content(DropHooks(edgeChanged: { dropEdge = $0 }, dropped: { id, edge in store.dropSession(id, on: target, edge: edge) }))
            .background(GeometryReader { geo in
                Color.clear
                    .onAppear { size = geo.size; store.paneSizes[target] = geo.size }
                    .onChange(of: geo.size) { _, new in size = new; store.paneSizes[target] = new }
            })
            .overlay { highlight }
            .onDrop(of: [.plainText], delegate: PaneDropDelegate(target: target, edge: $dropEdge, size: size, store: store))
            // A drop a child takes (a file onto the compose box) never reports exiting, so the
            // highlight would stay; it goes once the mouse is up.
            .task(id: dropEdge != nil) {
                guard dropEdge != nil else { return }
                while !Task.isCancelled {
                    try? await Task.sleep(for: .milliseconds(250))
                    if NSEvent.pressedMouseButtons == 0 { dropEdge = nil; return }
                }
            }
    }

    /// Where the dragged session would land: the half of this pane on that edge.
    @ViewBuilder private var highlight: some View {
        if let edge = dropEdge {
            GeometryReader { geo in
                let w = geo.size.width, h = geo.size.height
                let rect: CGRect = switch edge {
                case .leading: CGRect(x: 0, y: 0, width: w / 2, height: h)
                case .trailing: CGRect(x: w / 2, y: 0, width: w / 2, height: h)
                case .top: CGRect(x: 0, y: 0, width: w, height: h / 2)
                case .bottom: CGRect(x: 0, y: h / 2, width: w, height: h / 2)
                }
                Rectangle()
                    .fill(Color.accent.opacity(0.18))
                    .overlay(Rectangle().stroke(Color.accent.opacity(0.8), lineWidth: 1))
                    .frame(width: rect.width, height: rect.height)
                    .offset(x: rect.minX, y: rect.minY)
            }
            .allowsHitTesting(false)
        }
    }
}

/// Takes a dragged session and puts it on the edge of this pane nearest to where it was dropped.
struct PaneDropDelegate: DropDelegate {
    let target: UUID
    @Binding var edge: Edge?
    let size: CGSize
    let store: Store

    /// A session from the sidebar, not a file or image dragged in from elsewhere.
    func validateDrop(info: DropInfo) -> Bool { info.hasItemsConforming(to: [.plainText]) && !info.hasItemsConforming(to: [.fileURL, .image]) }

    func dropUpdated(info: DropInfo) -> DropProposal? {
        edge = Self.edge(at: info.location, in: size)
        return DropProposal(operation: .move)
    }

    func dropExited(info: DropInfo) { edge = nil }

    func performDrop(info: DropInfo) -> Bool {
        let landing = edge ?? Self.edge(at: info.location, in: size)
        edge = nil
        guard let item = info.itemProviders(for: [.plainText]).first else { return false }
        item.loadObject(ofClass: NSString.self) { object, _ in
            guard let text = object as? String, let id = UUID(uuidString: text) else { return }
            DispatchQueue.main.async { store.dropSession(id, on: target, edge: landing) }
        }
        return true
    }

    /// The edge of the pane the point is nearest to, each distance taken as a share of that
    /// side, so a wide pane doesn't favour its top and bottom.
    static func edge(at point: CGPoint, in size: CGSize) -> Edge {
        guard size.width > 0, size.height > 0 else { return .trailing }
        let shares: [(Edge, CGFloat)] = [(.leading, point.x / size.width), (.trailing, 1 - point.x / size.width),
                                         (.top, point.y / size.height), (.bottom, 1 - point.y / size.height)]
        return shares.min(by: { $0.1 < $1.1 })?.0 ?? .trailing
    }
}

private struct SendAndAdvanceKey: FocusedValueKey {
    typealias Value = () -> Void
}

extension FocusedValues {
    var sendAndAdvance: (() -> Void)? {
        get { self[SendAndAdvanceKey.self] }
        set { self[SendAndAdvanceKey.self] = newValue }
    }
}

struct AppCommands: Commands {
    @ObservedObject private var home = HomeState.shared
    private var hq: Bool { home.shown && home.page == .hq && !store.showStats }
    @ObservedObject var store: Store
    @FocusedValue(\.sendAndAdvance) private var sendAndAdvance

    var body: some Commands {
        CommandGroup(after: .appInfo) { CheckForUpdatesButton() }
        CommandGroup(replacing: .newItem) {
            Button("New Session") { store.newTab() }.keyboardShortcut("t")
            Button("New Codex Session") { store.newTab(command: "codex") }
            Button("New Claude Code Session") { store.newTab(command: "claude") }
            if Persistence.workspaceEnabled { Button("New Gemini Session") { store.newTab(command: "gemini") }.disabled(store.selectedGroup?.isRemote == true) }
            Button("New Shell") { store.newTab(command: "") }.keyboardShortcut("t", modifiers: [.command, .shift])
            Button("New Session in Worktree…") {
                if let id = store.selectedGroup?.id ?? store.groups.first?.id { store.newWorktreeGroupID = id }
            }
            .keyboardShortcut("t", modifiers: [.command, .option])
            Button("New Project") { store.newGroup() }.keyboardShortcut("n", modifiers: [.command, .shift])
            Button("New Remote Project…") { store.showRemoteProject = true }.keyboardShortcut("n", modifiers: [.command, .control])
            MachinesMenuItem()
            Divider()
            Button("Open Folder…") { store.openFolderPanel() }.keyboardShortcut("o")
            Button("Open Recent Conversation…") { store.showRecentSessions = true }
                .keyboardShortcut("o", modifiers: [.command, .shift])
        }
        CommandGroup(replacing: .saveItem) {
            Button("Close Session") { if let id = store.selectedTabID { store.requestClose(id) } }
                .keyboardShortcut("w").disabled(hq)
            Button("Close Window") { NSApp.keyWindow?.performClose(nil) }
                .keyboardShortcut("w", modifiers: [.command, .shift])
        }
        CommandGroup(after: .sidebar) {
            Button("Sidebar") {
                let shown = UserDefaults.standard.object(forKey: Prefs.showSidebar) as? Bool ?? true
                UserDefaults.standard.set(!shown, forKey: Prefs.showSidebar)
            }
            .keyboardShortcut("s", modifiers: [.command, .control])
            if Persistence.workspaceEnabled {
                Button("Switch Review and Focus") { store.switchReadingMode() }
                    .disabled(store.promptTarget == nil)
            }
            Button("Files Panel") { store.togglePanel() }
                .keyboardShortcut("f", modifiers: [.command, .option])
            Button("Files") { store.showPanel(.files) }.keyboardShortcut("1", modifiers: [.command, .option])
            Button("Changes") { store.showPanel(.changes) }.keyboardShortcut("2", modifiers: [.command, .option])
            Button("Browser") { store.showPanel(.browser) }.keyboardShortcut("3", modifiers: [.command, .option])
            Button("Agents") { store.showPanel(.agents) }.keyboardShortcut("4", modifiers: [.command, .option])
            if PanelTab.offersNotes {
                Button("Notes") { store.showPanel(.notes) }.keyboardShortcut("5", modifiers: [.command, .option])
            }
            Button("Terminal Behind Transcript") {
                guard let id = store.foregroundSessionID else { return }
                if TerminalPeek.shared.tabs.contains(id) { TerminalPeek.shared.hide(id) } else { TerminalPeek.shared.show(id, store: store) }
            }
            .keyboardShortcut("p", modifiers: [.command, .option])
            Divider()
            Button(store.selectedTabID.map { store.splitIDs.contains($0) } == true ? "Remove from Side by Side" : "Show Side by Side") {
                if let id = store.selectedTabID { store.toggleSplit(id) }
            }
            .keyboardShortcut("s", modifiers: [.command, .option])
            // A shell is added before it is placed, so with the panes full it would be left over.
            // A session shown alone joins the panes first, which takes one more place.
            let panesFull = store.selectedTabID.map {
                store.splitIDs.count + (store.splitIDs.contains($0) ? 0 : 1) >= PaneLayout.maxPanes
            } ?? true
            Button("Split Right") { if let id = store.selectedTabID { store.splitWithShell(id, axis: .horizontal) } }
                .keyboardShortcut("d")
                .disabled(panesFull)
            Button("Split Down") { if let id = store.selectedTabID { store.splitWithShell(id, axis: .vertical) } }
                .keyboardShortcut("d", modifiers: [.command, .shift])
                .disabled(panesFull)
            // Disabled with one pane on screen, so the keys reach the terminal then.
            let onePane = store.shownLayout == nil
            Button("Focus Pane Left") { store.focusPane(toward: .leading) }
                .keyboardShortcut(.leftArrow, modifiers: [.command, .option])
                .disabled(onePane)
            Button("Focus Pane Right") { store.focusPane(toward: .trailing) }
                .keyboardShortcut(.rightArrow, modifiers: [.command, .option])
                .disabled(onePane)
            Button("Focus Pane Up") { store.focusPane(toward: .top) }
                .keyboardShortcut(.upArrow, modifiers: [.command, .option])
                .disabled(onePane)
            Button("Focus Pane Down") { store.focusPane(toward: .bottom) }
                .keyboardShortcut(.downArrow, modifiers: [.command, .option])
                .disabled(onePane)
            Button("Tidy Panes") { store.tidyPanes() }
                .disabled(store.splitIDs.isEmpty)
            Button("Clear Panes") { store.clearSplit() }
                .keyboardShortcut("s", modifiers: [.command, .option, .shift])
                .disabled(store.splitIDs.isEmpty)
            Divider()
            Button("Bigger") { Fonts.adjustSize(by: 1) }.keyboardShortcut("+")
            Button("Smaller") { Fonts.adjustSize(by: -1) }.keyboardShortcut("-")
            Button("Default Font Size") { Fonts.adjustSize(by: nil) }.keyboardShortcut("0")
        }
        CommandGroup(before: .windowList) {
            Button("Statistics") { store.showStats.toggle() }.keyboardShortcut("y", modifiers: [.command, .shift])
            Divider()
        }
        CommandMenu("Session") {
            if Persistence.workspaceEnabled {
                Button("Workflows…") { FlowHub.shared.show() }
                    .keyboardShortcut("w", modifiers: [.command, .option, .shift])
                Button("Coordinate projects…") { store.coordinatingID = store.selectedTabID }
                    .disabled(hq || store.selectedGroup?.workflowRoot == nil || store.selectedTab.map { store.provider(of: $0) == .custom } != false)
                Button("Review Session with Another Agent") {
                    FlowHub.shared.reviewSession(store)
                    FlowHub.shared.show()
                }.disabled(hq || store.selectedTab == nil || store.selectedGroup?.isRemote == true)
            }
            Button("Rename") { store.renamingID = store.selectedTabID }.keyboardShortcut("r").disabled(hq)
            Button("Edit Session…") { store.editingTabID = store.selectedTabID }.keyboardShortcut("i").disabled(hq)
            Button("Restart Session") { if let id = store.foregroundSessionID { store.restart(id) } }
                .keyboardShortcut("r", modifiers: [.command, .shift])
            Button("Interrupt (Ctrl-C)") { if let id = store.foregroundSessionID { store.stop(id) } }
                .keyboardShortcut(".", modifiers: [.command, .shift])
            Button("Clear Terminal") { store.foregroundSessionID.flatMap(store.terminal(ifRunning:))?.clearHistory() }
                .keyboardShortcut("k", modifiers: [.command, .shift])
                .disabled(store.foregroundSessionID.flatMap(store.terminal(ifRunning:)) == nil)
            Button("Kill Session") { if let id = store.foregroundSessionID { store.kill(id) } }
            if let sendAndAdvance {
                Button("Send and Go to Next Inbox Item", action: sendAndAdvance)
                    .keyboardShortcut(.return, modifiers: [.command, .shift])
            } else {
                Button("Start or Continue Session") { if let id = store.foregroundSessionID { store.start(id) } }
                    .keyboardShortcut(.return, modifiers: [.command, .shift])
            }
            Divider()
            Button(Persistence.workspaceEnabled ? "Quick Switch…" : "Jump to Session…") { store.showQuickSwitcher = true }.keyboardShortcut("k")
            if Persistence.workspaceEnabled {
                Button("Search Conversations…") {
                    AppDelegate.showMainWindow()
                    store.showConversationSearch = true
                }.keyboardShortcut("f", modifiers: [.command, .shift])
                .disabled(store.showQuickSwitcher)
            }
        }
        CommandGroup(replacing: .help) {
            Button("Welcome to omux…") { store.showWelcome = true }
            Button("omux on GitHub") { NSWorkspace.shared.open(URL(string: "https://github.com/onurozcan/omux")!) }
            if Persistence.workspaceEnabled {
                Button("Last Used Session") {
                    if let id = store.recentThreads.dropFirst().first { store.selectedTabID = id }
                }.keyboardShortcut(.tab, modifiers: .control)
                Button("Next Inbox Item") { store.nextInboxItem() }
                    .keyboardShortcut("]", modifiers: [.command, .option, .shift])
            }
            Button("Next Session") { store.selectRelative(1) }.keyboardShortcut("]", modifiers: [.command, .shift])
            Button("Previous Session") { store.selectRelative(-1) }.keyboardShortcut("[", modifiers: [.command, .shift])
            Divider()
            ForEach(1 ..< 10, id: \.self) { n in
                Button("Session \(n)") { store.selectIndex(n - 1) }
                    .keyboardShortcut(KeyEquivalent(Character(String(n))))
            }
        }
    }
}

/// Finder's right-click "Open in omux" on folders (declared under NSServices in Info.plist).
final class ServiceProvider: NSObject {
    @objc func openFolders(_ pboard: NSPasteboard, userData: String, error: AutoreleasingUnsafeMutablePointer<NSString>) {
        let urls = pboard.readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) as? [URL] ?? []
        DispatchQueue.main.async {
            NSApp.activate(ignoringOtherApps: true)
            AppDelegate.showMainWindow()
            urls.forEach { Store.shared.openFolder($0.path) }
        }
    }
}

final class AppDelegate: NSObject, NSApplicationDelegate {
    @MainActor static var openWindow: OpenWindowAction?
    private let services = ServiceProvider()

    func applicationDidFinishLaunching(_ notification: Notification) {
        SystemAppearance.shared.startObserving()
        ShellPath.warmUp()
        Timing.logToSystem()
        SessionTranscript.playAgentName = { UserDefaults.standard.string(forKey: Prefs.playAgent) == "codex" ? "Codex" : "Claude Code" }
        // The sidebar says when a project's machine can't be reached.
        RemoteMachines.shared.watch { Set(Store.shared.groups.compactMap { $0.isRemote ? $0.host : nil }) }
        ClaudeModels.shared.refresh()
        NSApp.servicesProvider = services
        NSUpdateDynamicServices()
        Notifier.shared.activate()
        _ = Updater.shared
        NSEvent.addLocalMonitorForEvents(matching: [.keyDown, .flagsChanged]) { event in
            if Persistence.workspaceEnabled, ThreadNavigator.shared.handle(event, store: Store.shared) { return nil }
            guard event.type == .keyDown else { return event }
            guard Fonts.isBiggerKey(event.charactersIgnoringModifiers, event.modifierFlags) else {
                return TermView.handle(event) ? nil : event
            }
            Fonts.adjustSize(by: 1)
            return nil
        }
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { false }

    /// Brings the main window forward, opening it only when none is up.
    @MainActor static func showMainWindow() {
        if let window = NSApp.windows.first(where: { $0.isVisible && !($0 is NSPanel) && $0.identifier?.rawValue.hasPrefix("main") == true })
            ?? NSApp.windows.first(where: { $0.isVisible && !($0 is NSPanel) && $0.contentView != nil && $0.styleMask.contains(.titled) }) {
            window.makeKeyAndOrderFront(nil)
        } else {
            openWindow?(id: "main")
        }
    }

    /// Closing the main window quits omux, which stops every session, instead of leaving them
    /// running with no window. If the quit is cancelled in the confirmation, the window comes back.
    /// When a folder is opened from Finder, the Dock or `open -a omux`, SwiftUI also makes a window
    /// it never shows to route the event and closes it at once; that close must not quit omux.
    @MainActor static func mainWindowWillClose(_ window: NSWindow?) {
        guard let window, window.isVisible else { return }
        DispatchQueue.main.async {
            // Another window of the app is still up: this wasn't the last one.
            if NSApp.windows.contains(where: { $0 !== window && $0.isVisible && !($0 is NSPanel) && $0.styleMask.contains(.titled) }) { return }
            NSApp.terminate(nil)
            // Still here: the quit was cancelled.
            openWindow?(id: "main")
        }
    }

    /// Folders dropped on the Dock icon, opened via Finder's "Open With", or `open -a omux <dir>`,
    /// and `omux://reveal` links from other apps (see RevealLink).
    func application(_ application: NSApplication, open urls: [URL]) {
        for url in urls where !url.isFileURL {
            if let link = RevealLink(url), let id = Store.shared.tabID(for: link) { Store.shared.reveal(id) }
        }
        let folders = urls.filter(\.isFileURL)
        guard !folders.isEmpty else { return }
        Self.showMainWindow()
        folders.forEach { Store.shared.openFolder($0.path) }
    }

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows: Bool) -> Bool {
        if !hasVisibleWindows { Self.showMainWindow() }
        return true
    }

    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        let store = Store.shared
        let running = store.runningSessionCount
        let confirm = UserDefaults.standard.object(forKey: Prefs.confirmQuit) as? Bool ?? true
        if confirm, running > 0 {
            let update = Updater.shared.installingVersion
            if Self.quitAlert(running: running, update: update).runModal() != .alertFirstButtonReturn {
                // Sparkle still installs the update when omux quits.
                Updater.shared.installingVersion = nil
                return .terminateCancel
            }
        }
        if Persistence.workspaceEnabled { FlowHub.shared.flush() }
        store.prepareForTermination()
        return .terminateNow
    }

    /// Asks before quitting stops running sessions. When Sparkle is quitting omux to install an
    /// update, says so, and that the update can wait.
    static func quitAlert(running: Int, update: String?) -> NSAlert {
        let alert = NSAlert()
        let sessions = "\(running) session\(running == 1 ? " is" : "s are") running."
        if let update {
            alert.messageText = "Relaunch to install omux \(update)?"
            alert.informativeText = "\(sessions) Relaunching stops them; agent conversation IDs are saved so you can continue them after the update. Choose Later to install it the next time you quit omux."
            alert.addButton(withTitle: "Relaunch")
            alert.addButton(withTitle: "Later")
        } else {
            alert.messageText = "Quit omux?"
            alert.informativeText = "\(sessions) Agent conversation IDs are saved so you can continue them next launch."
            alert.addButton(withTitle: "Quit")
            alert.addButton(withTitle: "Cancel")
        }
        return alert
    }
}


