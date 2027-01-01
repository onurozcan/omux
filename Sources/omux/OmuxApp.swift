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

    init() { Prefs.importReleaseSettingsIfBeta(); Prefs.moveToComfortableWidth() }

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
    /// omux in the menu bar, with what waits for you. On by default.
    static let menuBar = "menuBar"
    static let usageInterval = "usageInterval"
    static let theme = "theme"
    static let followSystemAppearance = "followSystemAppearance"
    static let darkTheme = "darkTheme"
    static let lightTheme = "lightTheme"
    static let autoResume = "autoResume"
    static let showFiles = "showFiles"  // saved by versions up to 0.13.3
    static let showSidebar = "showSidebar"
    static let filesByDate = "filesByDate"
    static let filesBrowserCollapsed = "filesBrowserCollapsed"
    static let previewWrapLines = "previewWrapLines"
    static let fontFamily = "fontFamily"
    static let fontSize = "fontSize"
    static let notifyNeedsYou = "notifyNeedsYou"
    static let notifyDone = "notifyDone"
    static let notifyPrograms = "notifyPrograms"
    /// "banner" (default) or "sound".
    static let notifyStyle = "notifyStyle"
    /// A macOS alert sound name, or "Default".
    static let notifySound = "notifySound"
    /// With a phone connected, this Mac doesn't fall asleep while an agent works. On by default.
    static let phoneKeepsAwake = "phoneKeepsAwake"
    static let welcomed = "welcomed"
    /// Sessions get the `omux` command line tool. On by default.
    static let cliEnabled = "cliEnabled"
    /// The Claude Code last found installed, such as "2.1.358".
    static let claudeVersion = "claudeVersion"
    /// Where a link clicked in a session opens: "omux" (its Browser panel, the default) or "system" (the default browser).
    static let openLinksIn = "openLinksIn"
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
                      menuBar, autoResume, showFiles, showSidebar, filesByDate,
                      filesBrowserCollapsed, previewWrapLines, fontFamily, fontSize,
                      notifyNeedsYou, notifyDone, notifyPrograms, cliEnabled, openLinksIn, phoneKeepsAwake, playAgent, startWithoutHistory, bypassPermissions,
                      sessionView, accent, transcriptFont, transcriptSize, transcriptWidth, transcriptDensity, transcriptBubbles, transcriptTimestamps]

    /// The chat used to fill the panel by default. Once, a width left at that moves to the
    /// column that is the default now; chosen again in Settings, it stays.
    static func moveToComfortableWidth(_ defaults: UserDefaults = .standard) {
        let flag = "comfortableTranscriptWidth"
        guard !defaults.bool(forKey: flag) else { return }
        if defaults.string(forKey: transcriptWidth) == "full" { defaults.removeObject(forKey: transcriptWidth) }
        defaults.set(true, forKey: flag)
    }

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
        /// The bar with the window's buttons, watched so they are back in place at once.
        private weak var titleBar: NSView?
        private static var placing = false

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            observers.forEach(NotificationCenter.default.removeObserver)
            observers = []
            titleBar = nil
            guard let window else { return }
            DispatchQueue.main.async { [weak self] in
                Self.configure(window)
                self?.holdTitleBar()
            }
            // SwiftUI hides the buttons again whenever it updates the window, which happens at no
            // fixed moment (switching sessions, opening panels, resizing). didUpdate comes after every
            // event the window handles, and configure only writes what has changed, so it stays cheap.
            let refresh: [Notification.Name] = [NSWindow.didUpdateNotification, NSWindow.didBecomeKeyNotification,
                                                NSWindow.didResizeNotification, NSWindow.didExitFullScreenNotification]
            for name in refresh {
                observers.append(NotificationCenter.default.addObserver(forName: name, object: window, queue: .main) { [weak self, weak window] _ in
                    MainActor.assumeIsolated {
                        Self.configure(window)
                        self?.holdTitleBar()
                    }
                })
            }
            observers.append(NotificationCenter.default.addObserver(forName: NSWindow.willCloseNotification, object: window, queue: .main) { [weak window] _ in
                MainActor.assumeIsolated { AppDelegate.mainWindowWillClose(window) }
            })
        }

        deinit { observers.forEach(NotificationCenter.default.removeObserver) }

        /// AppKit lays the title bar out again whenever the window's content changes. Corrected only
        /// with the next event, the buttons jumped at every switch of a session.
        private func holdTitleBar() {
            guard let bar = window?.standardWindowButton(.closeButton)?.superview?.superview, bar !== titleBar else { return }
            titleBar = bar
            bar.postsFrameChangedNotifications = true
            observers.append(NotificationCenter.default.addObserver(forName: NSView.frameDidChangeNotification, object: bar, queue: nil) { [weak self] _ in
                MainActor.assumeIsolated {
                    guard !Self.placing else { return }
                    Self.placeButtons(self?.window)
                    // The buttons follow the bar without a word of it. This view is laid out after
                    // them, before anything is drawn.
                    self?.needsLayout = true
                }
            })
        }

        override func layout() {
            super.layout()
            Self.placeButtons(window)
        }

        /// AppKit's own window buttons, with their menus, in the middle of the taller header. The bar
        /// they sit in is made as tall as the header: a button outside its bar is drawn, but no click
        /// reaches it.
        private static func placeButtons(_ window: NSWindow?) {
            guard !placing, let window, !window.styleMask.contains(.fullScreen), let frameView = window.contentView?.superview,
                  let bar = window.standardWindowButton(.closeButton)?.superview?.superview, bar.superview === frameView else { return }
            placing = true
            defer { placing = false }
            let height = WorkspaceStyle.headerHeight
            let place = CGRect(x: 0, y: frameView.isFlipped ? 0 : frameView.bounds.height - height, width: frameView.bounds.width, height: height)
            if bar.frame != place { bar.frame = place }
            for button in Self.buttons.compactMap(window.standardWindowButton) {
                let y = ((height - button.frame.height) / 2).rounded(.down)
                if button.frame.minY != y { button.setFrameOrigin(CGPoint(x: button.frame.minX, y: y)) }
            }
        }

        private static let buttons: [NSWindow.ButtonType] = [.closeButton, .miniaturizeButton, .zoomButton]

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
            placeButtons(window)
            for button in buttons.compactMap(window.standardWindowButton) {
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
    @AppStorage("railShowNames") private var projectNames = false
    private var namedRail: Bool { sidebarLayout == "rail" && projectNames }
    @AppStorage(Prefs.sessionView) private var defaultSessionView = "terminal"
    @ObservedObject private var inspector = SessionInspector.shared
    /// Without a session, it decides which project is `store.selectedGroup`.
    @ObservedObject private var rail = RailState.shared

    /// Keep the preview local. Publishing each step to the inspector would redraw the
    /// conversation and save settings many times a second.
    @State private var panelDrag: PanelDrag?

    private var panelOwner: PanelDrag.Owner? {
        // Selection and the inspector's saved layout can change on different updates.
        guard panelShown, inspector.project == store.selectedGroup?.id else { return nil }
        return .init(project: inspector.project, expanded: inspector.expanded)
    }

    private var panelWidth: Double {
        if let panelDrag, panelDrag.owner == panelOwner { return panelDrag.width }
        return inspector.expanded ? PanelHandle.maxWidth : inspector.layout.width
    }

    private func endPanelDrag(_ drag: PanelDrag) {
        drag.commit(ifCurrent: panelOwner, inspector: inspector)
    }

    /// Room for the right panel beside the session, and no more than the panel's own width.
    /// Under the panel's least width the panel is left out, until the window is wider or the
    /// session list closes. Before the first layout it has all the room it wants.
    @State private var panelRoom: CGFloat = .infinity
    /// The same room without the cap, for the handle: read while dragging, so a resize of the
    /// window redraws nothing on its account.
    @State private var panelLimit = PanelLimit()
    /// With the session list closed, the strip of projects stays at the window's edge by itself.
    private var stripWidth: CGFloat { showSidebar ? 0 : WorkspaceStyle.railWidth }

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
        guard let layout = store.shownLayout else { return 0 }
        return max(0, CGFloat(layout.tracks(.horizontal)) * 285 + 16 - Self.sessionMinWidth)
    }

    private var panelFits: Bool { panelRoom >= PanelHandle.minWidth }

    /// The right panel is on screen: asked for, and the window has the room for it.
    private var panelShown: Bool {
        guard panelFits else { return false }
        let transcript = store.shownIDs.contains { SessionViewMode.showsTranscript($0, store: store, setting: defaultSessionView) }
        return inspector.layout.shown(transcript: transcript, terminalDefault: showFiles)
    }

    /// The detail column was laid out this wide: what that leaves the right panel.
    private func measure(_ width: CGFloat) {
        let room = width - Self.sessionMinWidth - PanelHandle.gap * 2
        panelLimit.width = room
        panelRoom = min(room, panelWidth)
    }

    /// Changes follow the selected session and its folder, which may be its project's.
    private var changesKey: String {
        let tab = store.selectedTab
        return "\(tab?.id.uuidString ?? "")|\(tab.flatMap(store.gitLocation(of:)) ?? "")|\(tab?.worktree?.branch ?? "")"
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
                .navigationSplitViewColumnWidth(min: namedRail ? 354 : 245, ideal: namedRail ? 405 : WorkspaceStyle.columnWidth, max: 430)
        } detail: {
            HStack(spacing: 0) {
                // Room for the strip, which lies over this edge so it can open across the session.
                if !showSidebar { Color.clear.frame(width: stripWidth) }
                VStack(spacing: 0) {
                    SessionHeader(panelShown: panelShown, showSidebar: showSidebar)
                        // Above the panes: their layout is measured with GeometryReader, which
                        // otherwise paints over the header.
                        .zIndex(1)
                    // Over the terminal, so a notice doesn't resize the session.
                    ZStack(alignment: .top) {
                        if let shown = store.shownLayout {
                            VStack(spacing: 0) {
                                PaneTree(node: shown, theme: theme)
                                    .padding(.horizontal, 8)
                                    .padding(.top, 6)
                                PaneComposeBar()
                            }
                            .background(WorkspaceStyle.background)
                        } else if let id = store.selectedTabID, let term = store.terminal(for: id) {
                            DropIntoPane(target: id) { hooks in
                                SessionSurface(tabID: id, theme: theme, hooks: hooks) {
                                    TerminalHost(termView: term, theme: theme, onDragEdge: hooks.edgeChanged, onDropSession: hooks.dropped)
                                        .terminalMargin(theme)
                                }
                            }
                        } else {
                            SessionStartView(tabID: nil)
                        }
                        NoticeStack()
                    }
                }
                .frame(minWidth: Self.sessionMinWidth)
                .ignoresSafeArea(.container, edges: .top)
                if panelShown {
                    // As narrow as the sidebar by default; the gutter on its edge resizes it.
                    // In a window too narrow for that width it takes what the session can spare.
                    PanelHandle(width: panelWidth, limit: panelLimit, owner: panelOwner, drag: $panelDrag, onEnd: endPanelDrag)
                        .id(panelOwner)
                        .zIndex(1)
                    RightPanel(root: store.filesRoot, project: store.selectedGroup, theme: theme)
                        .frame(width: min(panelWidth, panelRoom) + RightPanel.gutter)
                        .padding(.leading, -RightPanel.gutter)
                        .ignoresSafeArea(.container, edges: .top)
                }
            }
            // The column is as wide as the window leaves it, whatever is in it. With the panel
            // counted in, the window could be narrower than its columns: the strip was cut off on
            // one side and the panel on the other. The panel is the part that gives way.
            .frame(minWidth: Self.sessionMinWidth + stripWidth, maxWidth: .infinity)
            .onGeometryChange(for: CGFloat.self) { $0.size.width - splitAllowance - stripWidth } action: { measure($0) }
            .background { WorkspaceStyle.background.ignoresSafeArea() }
            // Each pane ignores the title bar inset itself, so the session header and the panel's
            // tabs sit level with the sidebar's buttons. On the split view alone it doesn't reach them.
            .overlay(alignment: .leading) {
                if !showSidebar { StandaloneRail(theme: theme).ignoresSafeArea(.container, edges: .top) }
            }
        }
        .toolbar(.hidden, for: .windowToolbar)
        .modifier(HomeLayer(theme: theme))
        .overlay { ThreadSwitcher() }
        .background(WindowChrome())
        .preferredColorScheme(theme.colorScheme)
        .background(Color(nsColor: theme.chrome))
        .onChange(of: store.selectedGroup?.id, initial: true) { _, id in inspector.select(id) }
        .onChange(of: panelOwner) { _, owner in
            if let active = panelDrag, active.owner != owner { panelDrag = nil }
        }
        .onChange(of: store.visibleSelection, initial: true) { _, visible in
            if let turn = inspector.turn, turn.tabID != store.selectedTabID { inspector.turn = nil }
            if visible != nil { RailState.shared.noteSelection(in: store) }
        }
        .onChange(of: theme) { _, _ in store.applyAppearance() }
        .onChange(of: fontFamily) { _, _ in store.applyAppearance() }
        .onChange(of: fontSize) { _, _ in store.applyAppearance() }
        .onChange(of: colorBlindPalette) { _, _ in store.objectWillChange.send() }
        .onChange(of: store.previewRequest) { _, path in if path != nil { store.showPanel(.files) } }
        .onChange(of: panelWidth) { _, width in panelRoom = min(panelLimit.width, width) }
        // Asked for while it has no room, the panel takes the session list's place.
        .onChange(of: panelFits, initial: true) { _, fits in store.panelFits = fits }
        .onChange(of: changesKey, initial: true) { _, _ in
            let tab = store.selectedTab
            Changes.shared.track(tabID: tab?.id, dir: tab.flatMap(store.gitLocation(of:)), worktree: tab?.worktree)
        }
        .sheets(store)
        .onAppear {
            AppDelegate.openWindow = openWindow
            WorkspaceSettings.shared.layout.prune(groups: store.groups)
            // The transcript's page is loaded before the first session asks for it.
            if UserDefaults.standard.string(forKey: Prefs.sessionView) == "transcript" || store.groups.contains(where: { $0.sessionView == "transcript" }) {
                TranscriptPages.shared.warm()
            }
        }
    }
}

/// The bar over the session: its name or the project's tabs, what waits, and the panel's button.
struct SessionHeader: View {
    @EnvironmentObject var store: Store
    /// The right panel is on screen. Asked for, it can still be left out of a narrow window.
    let panelShown: Bool
    let showSidebar: Bool

    var body: some View { WithRuntime(store.selectedTabID) { _ in sessionBody } }

    /// Drawn again whenever this session's live state changes; see `WithRuntime`.
    @ViewBuilder private var sessionBody: some View {
        HStack(spacing: 6) {
            if !showSidebar { SidebarControls() }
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
                let tabbed = !showSidebar
                if tabbed, let group = store.selectedGroup {
                    SessionTabs(group: group)
                } else {
                    StatusDot(color: rt.statusColor ?? tab.color.color ?? Color.secondary.opacity(0.4), pulsing: rt.shownState == .working, size: 8)
                    Text(tab.name)
                        .font(.system(size: 13, weight: .semibold))
                        .lineLimit(1)
                        // In a narrow header the name is the last to be cut short.
                        .layoutPriority(1)
                        .foregroundStyle(WorkspaceStyle.ink)
                        .help(SessionBarMenu.about(tab, store: store))
                    // The project, the agent, its model and what it is doing are said by the sidebar,
                    // the chat and the message box. A terminal says only the first.
                    if !SessionViewMode.showsTranscript(tab.id, store: store), let line = rt.statusLine(showFolder: false) {
                        Text(line)
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                    }
                }
                if rt.awaitsPermission { PermissionElsewhere(tabID: tab.id) }
                if !tabbed { Spacer() }
                if store.transcriptProvider(of: tab) == .claude { AgentPill(tabID: tab.id) }
                else { SessionAgents(tabID: tab.id, compact: true, activeOnly: true) }
                if let worktree = tab.worktree {
                    PullRequestChip(tabID: tab.id)
                    BranchChip(tabID: tab.id, worktree: worktree)
                }
                if !rt.busy, !rt.agentConnected {
                    Button { store.start(tab.id) } label: {
                        Image(systemName: "play.fill").font(.system(size: 9)).frame(width: 14, height: 14).contentShape(Rectangle())
                    }
                    .named("Start or continue this session")
                }
            } else {
                Spacer()
            }
            if store.shownLayout == nil, let id = store.selectedTabID, SessionViewMode.showsTranscript(id, store: store),
               let transcript = TranscriptModels.shared.existing(id) {
                SessionReadout(tabID: id, model: transcript, brief: true)
            }
            if store.isMaximized {
                Button { store.restoreSplit() } label: { Image(systemName: "arrow.down.right.and.arrow.up.left") }
                    .help("Show all panes")
            }
            // Each pane has its own menu once there are panes.
            if store.shownLayout == nil, let tab = store.selectedTab { SessionBarMenu(tab: tab) }
            if let id = store.promptTarget {
                // Panes have this in their own headers.
                if store.shownLayout == nil { TerminalButton(tabID: id) }
                ReadingModeButton()
            }
            Button { store.togglePanel() } label: { Image(systemName: "sidebar.trailing") }
                .foregroundStyle(panelShown ? .primary : .secondary)
                .help(panelShown ? "Hide the right panel (⌥⌘F)" : "Show the right panel (⌥⌘F)")
                .accessibilityLabel(panelShown ? "Hide the right panel" : "Show the right panel")
        }
        .buttonStyle(IconButtonStyle())
        .foregroundStyle(.secondary)
        .font(.system(size: 11))
        .padding(.horizontal, 16)
        // With the sidebar closed the header reaches the window's corner: room for its buttons,
        // past what the strip of projects covers of them.
        .padding(.leading, showSidebar ? 0 : 17)
        .frame(height: WorkspaceStyle.headerHeight)
        .overlay(alignment: .bottom) { WorkspaceStyle.hairline.frame(height: 1) }
        .actsAsTitleBar()
    }
}

/// What the bar over a session doesn't need to show all the time: splitting, and where and with
/// what it runs.
struct SessionBarMenu: View {
    @EnvironmentObject private var store: Store
    let tab: TabItem

    static func about(_ tab: TabItem, store: Store) -> String {
        let model = TranscriptModels.shared.existing(tab.id)?.lastModel.map(TranscriptPanel.shortModel)
        let agent = [store.provider(of: tab).label, model].compactMap { $0 }.joined(separator: " · ")
        return [tab.name, agent, folder(tab, store: store)].compactMap { $0 }.joined(separator: "\n")
    }

    private static func folder(_ tab: TabItem, store: Store) -> String? {
        (store.runtime[tab.id]?.cwd ?? store.directory(of: tab)).map { ($0 as NSString).abbreviatingWithTildeInPath }
    }

    var body: some View {
        let id = tab.id, chat = SessionViewMode.showsTranscript(id, store: store)
        let remote = store.group(containing: id)?.isRemote == true
        Menu {
            if !chat {
                Button("Open the Message Box", systemImage: "text.bubble") { store.composerSessions.insert(id) }
                Divider()
            }
            Button("New Shell to the Right", systemImage: "rectangle.split.2x1") { store.splitWithShell(id, axis: .horizontal) }
            Button("New Shell Below", systemImage: "rectangle.split.1x2") { store.splitWithShell(id, axis: .vertical) }
            let others = (store.selectedGroup?.tabs ?? []).filter { $0.id != id }
            if !others.isEmpty {
                Menu("Show Beside This Session") {
                    ForEach(others) { other in
                        Button(other.name) { store.splitPane(id, with: other.id, axis: .horizontal) }
                    }
                }
            }
            Divider()
            if let folder = Self.folder(tab, store: store) {
                Section(folder) {
                    if !remote {
                        Button("Show in Finder", systemImage: "folder") {
                            NSWorkspace.shared.open(URL(fileURLWithPath: (folder as NSString).expandingTildeInPath))
                        }
                    }
                    Button("Copy Path", systemImage: "doc.on.doc") {
                        NSPasteboard.general.clearContents()
                        NSPasteboard.general.setString(remote ? folder : (folder as NSString).expandingTildeInPath, forType: .string)
                    }
                }
            }
            Button("Edit Session…", systemImage: "pencil") { Sheets.shared.editingTabID = id }
        } label: {
            Image(systemName: "ellipsis").font(.system(size: 13, weight: .medium))
                .frame(width: 26, height: 24).contentShape(Rectangle())
        }
        .menuStyle(.button).buttonStyle(.plain).menuIndicator(.hidden).fixedSize()
        .named("Session actions")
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
    /// The project whose layout is dragged, and whether its panel was widened.
    struct Owner: Hashable {
        let project: UUID?
        let expanded: Bool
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

    func commit(ifCurrent current: Owner?, inspector: SessionInspector) {
        // A vertical drag or a drag back to the original edge must not replace
        // a larger stored width with the temporary window cap.
        guard owner == current, width != start,
              inspector.project == owner.project, inspector.expanded == owner.expanded else { return }
        if owner.expanded { inspector.expanded = false }
        inspector.change { $0.width = width }
    }
}

/// The gutter between the session and the right panel: drag it to resize the panel.
struct PanelHandle: View {
    static let gap: CGFloat = 6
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
            .frame(width: Self.gap)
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

extension DropInfo {
    /// What is dragged, while it still is. SwiftUI tells only the kind, and omux drags its sessions
    /// and projects as text.
    var text: String? { NSPasteboard(name: .drag).string(forType: .string) }

    /// Hands over the text once it was dropped.
    func take(_ use: @escaping (String) -> Void) -> Bool {
        guard let item = itemProviders(for: [.plainText]).first else { return false }
        item.loadObject(ofClass: NSString.self) { object, _ in
            guard let text = object as? String else { return }
            DispatchQueue.main.async { use(text) }
        }
        return true
    }
}

/// Takes a dragged session and puts it on the edge of this pane nearest to where it was dropped.
struct PaneDropDelegate: DropDelegate {
    let target: UUID
    @Binding var edge: Edge?
    let size: CGSize
    let store: Store

    /// A session from the sidebar or another pane, not a file or image dragged in from elsewhere,
    /// some other text or a project of the strip.
    func validateDrop(info: DropInfo) -> Bool {
        info.hasItemsConforming(to: [.plainText]) && !info.hasItemsConforming(to: [.fileURL, .image])
            && info.text.map { UUID(uuidString: $0) != nil } ?? true
    }

    func dropUpdated(info: DropInfo) -> DropProposal? {
        edge = Self.edge(at: info.location, in: size)
        return DropProposal(operation: .move)
    }

    func dropExited(info: DropInfo) { edge = nil }

    func performDrop(info: DropInfo) -> Bool {
        let landing = edge ?? Self.edge(at: info.location, in: size)
        edge = nil
        return info.take { text in
            if let id = UUID(uuidString: text) { store.dropSession(id, on: target, edge: landing) }
        }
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
    @ObservedObject var store: Store
    @ObservedObject private var sheets = Sheets.shared
    @FocusedValue(\.sendAndAdvance) private var sendAndAdvance

    var body: some Commands {
        CommandGroup(after: .appInfo) { CheckForUpdatesButton() }
        CommandGroup(replacing: .newItem) {
            Button("New Session") { store.newTab() }.keyboardShortcut("t")
            Button("New Codex Session") { store.newTab(command: "codex") }
            Button("New Claude Code Session") { store.newTab(command: "claude") }
            Button("New Gemini Session") { store.newTab(command: "gemini") }.disabled(store.selectedGroup?.isRemote == true)
            Button("New Shell") { store.newTab(command: "") }.keyboardShortcut("t", modifiers: [.command, .shift])
            Button("New Session in Worktree…") {
                if let id = store.selectedGroup?.id { Sheets.shared.newWorktreeGroupID = id }
            }
            .keyboardShortcut("t", modifiers: [.command, .option])
            .disabled(store.selectedGroup?.isRemote != false)
            Button("New Project…") { store.newGroup() }.keyboardShortcut("n", modifiers: [.command, .shift])
            Button("New Remote Project…") { Sheets.shared.remoteProject = true }.keyboardShortcut("n", modifiers: [.command, .control])
            MachinesMenuItem()
            Divider()
            Button("Open Folder…") { store.openFolderPanel() }.keyboardShortcut("o")
            Button("Open Recent Conversation…") { Sheets.shared.recentSessions = true }
                .keyboardShortcut("o", modifiers: [.command, .shift])
        }
        CommandGroup(replacing: .saveItem) {
            Button("Close Session") {
                AppDelegate.closeFront(NSApp.keyWindow ?? AppDelegate.mainWindow) {
                    if let id = store.selectedTabID { store.requestClose(id) } else { HomeState.shared.close(in: store) }
                }
            }
            .keyboardShortcut("w")
            Button("Close Window") { NSApp.keyWindow?.performClose(nil) }
                .keyboardShortcut("w", modifiers: [.command, .shift])
        }
        CommandGroup(after: .sidebar) {
            Button("Home") { HomeState.shared.toggle(in: store) }
                .keyboardShortcut("h", modifiers: [.command, .shift])
            Button("Sidebar") {
                let shown = UserDefaults.standard.object(forKey: Prefs.showSidebar) as? Bool ?? true
                UserDefaults.standard.set(!shown, forKey: Prefs.showSidebar)
            }
            .keyboardShortcut("s", modifiers: [.command, .control])
            Button("Switch Review and Focus") { store.switchReadingMode() }
                .disabled(store.promptTarget == nil)
            Button("Right Panel") { store.togglePanel() }
                .keyboardShortcut("f", modifiers: [.command, .option])
            Button("Files") { store.showPanel(.files) }.keyboardShortcut("1", modifiers: [.command, .option])
            Button("Changes") { store.showPanel(.changes) }.keyboardShortcut("2", modifiers: [.command, .option])
            Button("Browser") { store.showPanel(.browser) }.keyboardShortcut("3", modifiers: [.command, .option])
            Button("Agents") { store.showPanel(.agents) }.keyboardShortcut("4", modifiers: [.command, .option])
            Button("Notes") { store.showPanel(.notes) }.keyboardShortcut("5", modifiers: [.command, .option])
            Button("Messages") { store.showPanel(.messages) }.keyboardShortcut("6", modifiers: [.command, .option])
            Button("Switch Chat and Terminal") {
                guard let id = store.selectedTabID else { return }
                TerminalPeek.shared.toggle(id, store: store)
            }
            .keyboardShortcut("p", modifiers: [.command, .option])
            .disabled(store.selectedTabID == nil)
            Divider()
            let inPanes = store.selectedTabID.map(store.splitIDs.contains) == true
            Button(inPanes ? "Remove from Panes" : "Show in Panes") {
                if let id = store.selectedTabID { store.toggleSplit(id) }
            }
            .keyboardShortcut("s", modifiers: [.command, .option])
            .disabled(!inPanes && store.selectedTabID.flatMap(store.lastUsed(beside:)) == nil)
            // A shell is added before it is placed, so with the panes full it would be left over.
            // A session shown alone joins the panes first, which takes one more place.
            let panesFull = store.selectedTabID.map {
                store.splitIDs.count + (store.splitIDs.contains($0) ? 0 : 1) >= PaneLayout.maxPanes
            } ?? true
            Button("New Shell to the Right") { if let id = store.selectedTabID { store.splitWithShell(id, axis: .horizontal) } }
                .keyboardShortcut("d")
                .disabled(panesFull)
            Button("New Shell Below") { if let id = store.selectedTabID { store.splitWithShell(id, axis: .vertical) } }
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
            Button("Balance Panes") { store.tidyPanes() }
                .disabled(store.splitIDs.isEmpty)
            Button("Clear Panes") { store.clearSplit() }
                .keyboardShortcut("s", modifiers: [.command, .option, .shift])
                .disabled(store.splitIDs.isEmpty)
            Divider()
            Button("Bigger") { Fonts.adjustShown(by: 1) }.keyboardShortcut("+")
            Button("Smaller") { Fonts.adjustShown(by: -1) }.keyboardShortcut("-")
            Button("Default Font Size") { Fonts.adjustShown(by: nil) }.keyboardShortcut("0")
        }
        CommandMenu("Session") {
            Button("Commit Changes…") { if let id = store.selectedTabID { CommitDesk.shared.open(id, in: store) } }
                .disabled(!CommitDesk.offers(store.selectedTabID, in: store))
            Button("Go Back to a Message…") { store.showPanel(.messages) }
                .disabled(!GoBackDesk.offers(store.selectedTabID, in: store))
            Button("Review Changes with Another Agent") {
                guard let tab = store.selectedTab else { return }
                SessionReviews.shared.start(tab, in: store)
                store.showPanel(.changes)
            }.disabled(store.selectedTab.map { !SessionReviews.available($0, in: store) } ?? true)
            let none = store.selectedTabID == nil
            Button("Rename") { if let id = store.selectedTabID { store.startRenaming(id) } }.keyboardShortcut("r").disabled(none)
            Button("Edit Session…") { Sheets.shared.editingTabID = store.selectedTabID }.keyboardShortcut("i").disabled(none)
            Button("Restart Session") { if let id = store.selectedTabID, store.confirmsStop(id, "Restart") { store.restart(id) } }
                .keyboardShortcut("r", modifiers: [.command, .shift])
                .disabled(none)
            Button("Interrupt (Ctrl-C)") { if let id = store.selectedTabID { store.stop(id) } }
                .keyboardShortcut(".", modifiers: [.command, .shift])
                .disabled(none)
            Button("Clear Terminal") { store.selectedTabID.flatMap(store.terminal(ifRunning:))?.clearHistory() }
                .keyboardShortcut("k", modifiers: [.command, .shift])
                .disabled(store.selectedTabID.flatMap(store.terminal(ifRunning:)) == nil)
            Button("Kill Session") { if let id = store.selectedTabID, store.confirmsStop(id, "Kill") { store.kill(id) } }
                .disabled(none)
            if let sendAndAdvance {
                Button("Send and Go to Next Waiting Session", action: sendAndAdvance)
                    .keyboardShortcut(.return, modifiers: [.command, .shift])
            } else {
                Button("Start or Continue Session") { if let id = store.selectedTabID { store.start(id) } }
                    .keyboardShortcut(.return, modifiers: [.command, .shift])
                    .disabled(none)
            }
            Divider()
            Button("Quick Switch…") { Sheets.shared.quickSwitcher = true }.keyboardShortcut("k")
            Button("Search Conversations…") {
                AppDelegate.showMainWindow()
                Sheets.shared.conversationSearch = true
            }.keyboardShortcut("f", modifiers: [.command, .shift])
            .disabled(sheets.quickSwitcher)
            Divider()
            Button("Last Used Session") {
                if let id = store.recentThreads.first(where: { $0 != store.selectedTabID }) { store.selectedTabID = id }
            }.keyboardShortcut(.tab, modifiers: .control)
            Button("Next Waiting Session") { store.nextWaitingSession() }
                .keyboardShortcut("]", modifiers: [.command, .option, .shift])
            Button("Next Session") { store.selectRelative(1) }.keyboardShortcut("]", modifiers: [.command, .shift])
            Button("Previous Session") { store.selectRelative(-1) }.keyboardShortcut("[", modifiers: [.command, .shift])
            Menu("Go to Session") {
                ForEach(1 ..< 10, id: \.self) { n in
                    Button("Session \(n)") { store.selectIndex(n - 1) }
                        .keyboardShortcut(KeyEquivalent(Character(String(n))))
                }
            }
        }
        CommandGroup(replacing: .help) {
            Button("Welcome to omux…") { Sheets.shared.welcome = true }
            Button("omux on GitHub") { NSWorkspace.shared.open(URL(string: "https://github.com/onurozcan/omux")!) }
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
        MenuBar.shared.apply()
        PhoneServer.shared.start()
        _ = Updater.shared
        NSEvent.addLocalMonitorForEvents(matching: [.keyDown, .flagsChanged]) { event in
            if ThreadNavigator.shared.handle(event, store: Store.shared) { return nil }
            guard event.type == .keyDown else { return event }
            if BrowserSession.handle(event, in: Store.shared.browsers.values) { return nil }
            guard Fonts.isBiggerKey(event.charactersIgnoringModifiers, event.modifierFlags) else {
                return TermView.handle(event) ? nil : event
            }
            Fonts.adjustShown(by: 1)
            return nil
        }
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { false }

    /// The window with the sessions, while it is up.
    @MainActor static var mainWindow: NSWindow? {
        NSApp.windows.first { $0.isVisible && !($0 is NSPanel) && $0.identifier?.rawValue.hasPrefix("main") == true }
    }

    /// ⌘W closes what is in front: the session on show, or another window such as Settings.
    /// Nothing behind a sheet is closed; macOS beeps.
    @MainActor static func closeFront(_ window: NSWindow?, session: () -> Void) {
        guard let window else { return }
        let hasSessions = window.identifier?.rawValue.hasPrefix("main") == true
        if hasSessions, window.attachedSheet == nil { session() } else { window.performClose(nil) }
    }

    /// Brings the main window forward, opening it only when none is up.
    @MainActor static func showMainWindow() {
        if let window = mainWindow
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
        // Not on the main queue, which the question about quitting would hold up; see `NSAlert.answer`.
        RunLoop.main.perform { MainActor.assumeIsolated {
            // Another window of the app is still up: this wasn't the last one.
            if NSApp.windows.contains(where: { $0 !== window && $0.isVisible && !($0 is NSPanel) && $0.styleMask.contains(.titled) }) { return }
            NSApp.terminate(nil)
            // Still here: the quit was cancelled.
            openWindow?(id: "main")
        } }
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
        let confirm = UserDefaults.standard.object(forKey: Prefs.confirmQuit) as? Bool ?? true
        let running = confirm ? store.runningSessionCount : 0
        let unsaved = FileDocument.unsaved.map { ($0 as NSString).lastPathComponent }
        if running > 0 || !unsaved.isEmpty {
            let update = Updater.shared.installingVersion
            if Self.quitAlert(running: running, update: update, unsaved: unsaved).runModal() != .alertFirstButtonReturn {
                // Sparkle still installs the update when omux quits.
                Updater.shared.installingVersion = nil
                return .terminateCancel
            }
        }
        store.prepareForTermination()
        return .terminateNow
    }

    /// Asks before quitting stops running sessions or drops what was typed into files. When
    /// Sparkle is quitting omux to install an update, says so, and that the update can wait.
    static func quitAlert(running: Int, update: String?, unsaved: [String] = []) -> NSAlert {
        let alert = NSAlert()
        var lines: [String] = []
        if !unsaved.isEmpty {
            let more = unsaved.count > 3 ? " and \(unsaved.count - 3) more" : ""
            lines.append("Unsaved changes will be lost: \(unsaved.prefix(3).joined(separator: ", "))\(more).")
        }
        let sessions = "\(running) session\(running == 1 ? " is" : "s are") running."
        if let update {
            alert.messageText = "Relaunch to install omux \(update)?"
            if running > 0 { lines.append("\(sessions) Relaunching stops them; agent conversation IDs are saved so you can continue them after the update.") }
            lines.append("Choose Later to install it the next time you quit omux.")
            alert.addButton(withTitle: "Relaunch")
            alert.addButton(withTitle: "Later")
        } else {
            alert.messageText = "Quit omux?"
            if running > 0 { lines.append("\(sessions) Agent conversation IDs are saved so you can continue them next launch.") }
            alert.addButton(withTitle: "Quit")
            alert.addButton(withTitle: "Cancel")
        }
        alert.informativeText = lines.joined(separator: " ")
        return alert
    }
}


