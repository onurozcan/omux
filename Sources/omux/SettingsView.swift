import SwiftUI

struct SettingsView: View {
    enum Pane: String, Identifiable, CaseIterable {
        case general, appearance, text, notifications, phone, sessions, mcp, machines, migration, updates
        var id: String { rawValue }
        var title: String {
            switch self {
            case .general: "General"
            case .appearance: "Appearance"
            case .text: "Chat & terminal"
            case .notifications: "Notifications"
            case .phone: "Phone"
            case .sessions: "Sessions"
            case .mcp: "Shared MCP"
            case .machines: "Machines"
            case .migration: "Import from Muxy"
            case .updates: "Updates"
            }
        }
        var symbol: String {
            switch self {
            case .general: "sidebar.left"
            case .appearance: "paintpalette"
            case .text: "textformat.size"
            case .notifications: "bell"
            case .phone: "iphone"
            case .sessions: "rectangle.stack"
            case .mcp: "puzzlepiece.extension"
            case .machines: "network"
            case .migration: "square.and.arrow.down"
            case .updates: "arrow.triangle.2.circlepath"
            }
        }
        var subtitle: String {
            switch self {
            case .general: "Organize the sidebar, files and links."
            case .appearance: "Choose a theme, accent and status colors."
            case .text: "Adjust font sizes, conversation cards and message layout."
            case .notifications: "Choose which activity gets your attention."
            case .phone: "See and answer your sessions from your iPhone."
            case .sessions: "Choose how agents start and what they can access."
            case .mcp: "Share tools across Claude Code, Codex and Gemini."
            case .machines: "Manage remote projects and sessions over SSH."
            case .migration: "Bring projects and preferences into omux."
            case .updates: "Manage automatic updates and check your installed version."
            }
        }
        func matches(_ query: String) -> Bool {
            let terms: String
            switch self {
            case .general: terms = "workspace preview wrap browser quit usage limits density compact rail session spacing folder path"
            case .appearance: terms = "dark light macos system colour color blind contrast palette"
            case .text: terms = "transcript typography terminal editor mono plain chat cards layout code bubbles density width timestamps time"
            case .notifications: terms = "sound banner alerts done needs permission"
            case .phone: terms = "iphone ios remote mobile pair qr code relay server awake sleep"
            case .sessions: terms = "auto resume launch history permissions bypass claude codex terminal play transcript cli integration start shell"
            case .mcp: terms = "server agent model context protocol transport stdio http bearer tools"
            case .machines: terms = "host connection server"
            case .migration: terms = "migration settings"
            case .updates: terms = "download install version"
            }
            let index = title + " " + subtitle + " " + terms
            return query.split(whereSeparator: \.isWhitespace).allSatisfy { index.localizedCaseInsensitiveContains(String($0)) }
        }
    }
    static let paneKey = "settingsPane"
    @AppStorage(SettingsView.paneKey) private var savedPane = Pane.general.rawValue
    @AppStorage(Prefs.theme) private var theme = Theme.black.rawValue
    @AppStorage(Prefs.followSystemAppearance) private var followSystem = false
    @State private var query = ""
    @FocusState private var searching: Bool

    private var sections: [(String, [Pane])] {
        [("Preferences", [.general, .appearance, .text, .notifications, .phone]),
         ("Agents", [.sessions, .mcp, .machines]),
         ("Application", [.migration, .updates])]
    }

    var body: some View {
        let matches = sections.flatMap(\.1).filter { $0.matches(query) }
        let selected = Pane(rawValue: savedPane) ?? .general
        HStack(spacing: 0) {
            VStack(alignment: .leading, spacing: 15) {
                HStack(spacing: 9) {
                    WorkspaceMark().frame(width: 23, height: 23)
                    Text("omux").font(.system(size: 17, weight: .semibold))
                    if Persistence.usesBetaProfile {
                        Text("Beta").font(.system(size: 10, weight: .semibold))
                            .foregroundStyle(WorkspaceStyle.accent).padding(.horizontal, 6).padding(.vertical, 2)
                            .background(WorkspaceStyle.accent.opacity(0.12), in: Capsule())
                    }
                }.padding(.horizontal, 7).padding(.top, 3)
                HStack(spacing: 6) {
                    Image(systemName: "magnifyingglass")
                    TextField("Search settings", text: $query)
                        .textFieldStyle(.plain).focused($searching)
                        .onSubmit { if let match = matches.first { choose(match) } }
                        .onExitCommand { query = ""; searching = false }
                    if !query.isEmpty {
                        Button { query = "" } label: { Image(systemName: "xmark.circle.fill") }
                            .buttonStyle(.plain).accessibilityLabel("Clear search")
                    }
                }
                .font(.system(size: 12)).padding(.horizontal, 8).frame(height: 30)
                .background(WorkspaceStyle.well, in: RoundedRectangle(cornerRadius: 8))
                .overlay(RoundedRectangle(cornerRadius: 8).strokeBorder(searching ? WorkspaceStyle.accent : WorkspaceStyle.hairline))
                ScrollView {
                    VStack(alignment: .leading, spacing: 15) {
                        ForEach(sections, id: \.0) { title, entries in
                            VStack(alignment: .leading, spacing: 2) {
                                Text(title).font(.system(size: 11, weight: .medium)).foregroundStyle(WorkspaceStyle.muted)
                                    .padding(.leading, 9).padding(.bottom, 4)
                                ForEach(entries) { item in
                                    let active = item == selected && query.isEmpty
                                    Button { choose(item) } label: {
                                        HStack(spacing: 9) {
                                            Image(systemName: item.symbol).frame(width: 17)
                                            Text(item.title).lineLimit(1)
                                            Spacer()
                                        }
                                        .font(.system(size: 13, weight: active ? .semibold : .medium))
                                        .foregroundStyle(active ? WorkspaceStyle.accent : WorkspaceStyle.text)
                                        .padding(.horizontal, 9).frame(height: 32)
                                        .background(active ? WorkspaceStyle.accent.opacity(0.11) : .clear, in: RoundedRectangle(cornerRadius: 8))
                                        .contentShape(Rectangle())
                                    }.buttonStyle(.plain).accessibilityAddTraits(active ? .isSelected : [])
                                }
                            }
                        }
                    }
                }.scrollIndicators(.hidden)
            }
            .padding(.horizontal, 13).padding(.vertical, 16).frame(width: 201)
            .background(WorkspaceStyle.navigation)
            WorkspaceStyle.hairline.frame(width: 1)
            VStack(alignment: .leading, spacing: 0) {
                if query.isEmpty {
                    heading(selected.title, selected.subtitle)
                    content(selected)
                        .id(selected).scrollContentBackground(.hidden)
                        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
                } else {
                    heading("Search results", matches.isEmpty ? "No matches. Try a control name such as font, SSH or permissions." : "Select a page to change its settings.")
                    ScrollView {
                        VStack(spacing: 8) {
                            ForEach(matches) { item in
                                Button { choose(item) } label: {
                                    HStack(spacing: 12) {
                                        Image(systemName: item.symbol).foregroundStyle(WorkspaceStyle.accent).frame(width: 22)
                                        VStack(alignment: .leading, spacing: 4) {
                                            Text(item.title).fontWeight(.medium)
                                            Text(item.subtitle).font(.callout).foregroundStyle(WorkspaceStyle.muted)
                                        }
                                        Spacer()
                                        Image(systemName: "chevron.right").foregroundStyle(WorkspaceStyle.faint)
                                    }.padding(14).workspacePanel(radius: 8).contentShape(Rectangle())
                                }.buttonStyle(.plain)
                            }
                        }.padding(20)
                    }
                }
            }.frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        }
        .background(WorkspaceStyle.background)
        .foregroundStyle(WorkspaceStyle.ink)
        .environmentObject(Store.shared)
        .preferredColorScheme(followSystem ? nil : Theme(rawValue: theme)?.isLight == true ? .light : .dark)
        .frame(minWidth: 778, idealWidth: 836, maxWidth: 1100, minHeight: 561, idealHeight: 616, maxHeight: 980)
        .background {
            Button("Find setting") { searching = true }.keyboardShortcut("f", modifiers: .command).opacity(0).accessibilityHidden(true).allowsHitTesting(false)
        }
        .onChange(of: savedPane) { _, _ in query = "" }
        .onDisappear { query = "" }
    }

    private func choose(_ item: Pane) {
        savedPane = item.rawValue
        query = ""
        searching = false
    }

    private func heading(_ title: String, _ subtitle: String) -> some View {
        VStack(alignment: .leading, spacing: 5) {
            Text(title).font(.system(size: 22, weight: .semibold)).tracking(-0.4)
            Text(subtitle).font(.callout).foregroundStyle(WorkspaceStyle.muted)
        }
        .padding(.horizontal, 22).padding(.top, 22).padding(.bottom, 15)
        .frame(maxWidth: .infinity, alignment: .leading)
        .overlay(alignment: .bottom) { WorkspaceStyle.hairline.frame(height: 1) }
    }

    @ViewBuilder private func content(_ item: Pane) -> some View {
        switch item {
        case .general: GeneralSettings()
        case .appearance: AppearanceSettings()
        case .text: TextSettings()
        case .sessions: SessionSettings()
        case .mcp: SharedMCPSettings()
        case .machines: MachinesSettings()
        case .notifications: NotificationSettings()
        case .phone: PhoneSettings()
        case .migration: MigrationSettings()
        case .updates: Form { UpdateSettings() }.formStyle(.grouped)
        }
    }
}
