import SwiftUI

/// A one-line explanation under a setting.
private struct SettingNote: View {
    let text: String
    init(_ text: String) { self.text = text }
    var body: some View {
        Text(text).font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
    }
}

struct GeneralSettings: View {
    @AppStorage(Prefs.showFolderPath) private var showFolderPath = true
    @AppStorage(Prefs.sidebarDensity) private var sidebarDensity = "compact"
    @AppStorage(Prefs.sidebarLayout) private var sidebarLayout = "rail"
    @AppStorage(Prefs.usageInterval) private var usageInterval = 300.0
    @AppStorage(Prefs.previewWrapLines) private var wrapLines = true
    @AppStorage(Prefs.confirmQuit) private var confirmQuit = true
    @AppStorage(Prefs.menuBar) private var menuBar = true
    @AppStorage(Prefs.openLinksIn) private var openLinksIn = "omux"

    var body: some View {
        Form {
            Section("Sidebar") {
                Picker("Project layout", selection: $sidebarLayout) {
                    Text("On a rail").tag("rail")
                    Text("In one list").tag("list")
                }
                .pickerStyle(.segmented)
                Picker("Session spacing", selection: $sidebarDensity) {
                    Text("Comfortable").tag("comfortable")
                    Text("Compact").tag("compact")
                }
                .pickerStyle(.segmented)
                Toggle("Show folder paths in comfortable spacing", isOn: $showFolderPath)
                    .disabled(sidebarDensity == "compact")
            }
            Section("Files and links") {
                Toggle("Wrap long lines in the file preview", isOn: $wrapLines)
                Picker("Open links in", selection: $openLinksIn) {
                    Text("omux's browser").tag("omux")
                    Text("Default browser").tag("system")
                }
            }
            Section("App behavior") {
                Toggle("Show omux in the menu bar", isOn: $menuBar).onChange(of: menuBar) { MenuBar.shared.apply() }
                SettingNote("Its number says how many sessions wait for you. Click it to answer them, or to start something, from any app.")
                Picker("Check usage limits every", selection: $usageInterval) {
                    Text("Minute").tag(60.0)
                    Text("5 minutes").tag(300.0)
                    Text("30 minutes").tag(1800.0)
                    Text("Hour").tag(3600.0)
                }
                Toggle("Ask before quitting while sessions are running", isOn: $confirmQuit)
                SettingNote("Quitting stops local processes. Saved conversations can reopen on your next launch.")
            }
        }
        .formStyle(.grouped)
    }
}

/// A small picture of the window in the theme and accent being chosen, so a choice shows
/// before the window behind the settings is looked at. The list and the chat have omux's own
/// colours, light or dark; only the terminal has the theme's.
private struct AppearancePreview: View {
    let theme: Theme
    let accent: Color
    let bubbles: String

    var body: some View {
        HStack(spacing: 0) {
            VStack(alignment: .leading, spacing: 5) {
                Text("project").font(.system(size: 9, weight: .semibold)).foregroundStyle(WorkspaceStyle.muted)
                row("Session one", Palette.working, selected: true)
                row("Session two", Palette.done, selected: false)
                row("Shell", WorkspaceStyle.stroke, selected: false)
                Spacer(minLength: 0)
            }
            .padding(8)
            .frame(width: 100, alignment: .leading)
            .background(WorkspaceStyle.navigation)
            WorkspaceStyle.hairline.frame(width: 1)
            VStack(alignment: .leading, spacing: 7) {
                HStack {
                    Spacer()
                    Text("Add a dark mode toggle")
                        .padding(.horizontal, 8).padding(.vertical, 4)
                        .background(bubbles == "tinted" ? WorkspaceStyle.well : .clear, in: RoundedRectangle(cornerRadius: 8))
                        .overlay(RoundedRectangle(cornerRadius: 8).strokeBorder(bubbles == "plain" ? .clear : WorkspaceStyle.stroke))
                }
                Text("Done. The toggle is in ") + Text("settings/page.tsx").foregroundColor(accent) + Text(".")
                Spacer(minLength: 0)
                Text("Message…").foregroundStyle(WorkspaceStyle.faint)
                    .padding(.horizontal, 7)
                    .frame(maxWidth: .infinity, minHeight: 22, alignment: .leading)
                    .background(WorkspaceStyle.paper, in: RoundedRectangle(cornerRadius: 8))
                    .overlay(RoundedRectangle(cornerRadius: 8).strokeBorder(WorkspaceStyle.stroke))
            }
            .font(.system(size: 9))
            .foregroundStyle(WorkspaceStyle.ink)
            .padding(9)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            .background(WorkspaceStyle.background)
            WorkspaceStyle.hairline.frame(width: 1)
            VStack(alignment: .leading, spacing: 4) {
                Text("$ npm test").foregroundStyle(Color(nsColor: theme.foreground))
                Text("24 passed").foregroundStyle(Color(nsColor: theme.swatch[1]))
                Text("src/app.ts").foregroundStyle(Color(nsColor: theme.swatch[3]))
            }
            .font(.system(size: 9, design: .monospaced))
            .padding(9)
            .frame(width: 104, alignment: .leading)
            .frame(maxHeight: .infinity, alignment: .top)
            .background(Color(nsColor: theme.background))
        }
        .frame(height: 112)
        .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 8, style: .continuous).strokeBorder(.primary.opacity(0.12)))
        .padding(10)
    }

    private func row(_ name: String, _ dot: Color, selected: Bool) -> some View {
        HStack(spacing: 5) {
            Circle().fill(dot).frame(width: 5, height: 5)
            Text(name).font(.system(size: 9)).foregroundStyle(selected ? WorkspaceStyle.ink : WorkspaceStyle.text)
        }
        .padding(.horizontal, 5)
        .frame(maxWidth: .infinity, minHeight: 15, alignment: .leading)
        .background(selected ? WorkspaceStyle.selected : .clear, in: RoundedRectangle(cornerRadius: 6))
    }
}

struct AppearanceSettings: View {
    @ObservedObject private var systemAppearance = SystemAppearance.shared
    @AppStorage(Prefs.theme) private var theme = Theme.black.rawValue
    @AppStorage(Prefs.followSystemAppearance) private var followSystem = false
    @AppStorage(Prefs.darkTheme) private var darkTheme = Theme.black.rawValue
    @AppStorage(Prefs.lightTheme) private var lightTheme = Theme.light.rawValue
    @AppStorage(Prefs.accent) private var accent = "neutral"
    @AppStorage(Prefs.transcriptBubbles) private var transcriptBubbles = "tinted"
    @AppStorage(Prefs.colorBlindPalette) private var colorBlindPalette = false

    private var current: Theme {
        Theme.resolve(followSystem: followSystem, manual: theme, dark: darkTheme, light: lightTheme,
                      systemIsDark: systemAppearance.isDark)
    }

    /// The theme chosen for the light or the dark half of the day.
    private func chosen(isDark: Bool) -> Theme {
        Theme.resolve(followSystem: true, manual: theme, dark: darkTheme, light: lightTheme, systemIsDark: isDark)
    }

    var body: some View {
        Form {
            Section {
                AppearancePreview(theme: current, accent: Color(nsColor: Appearance.accent(accent, theme: current)), bubbles: transcriptBubbles)
                    .listRowInsets(EdgeInsets())
            }
            Section("Theme") {
                Toggle("Match system appearance", isOn: $followSystem)
                    .onChange(of: followSystem) { _, enabled in
                        guard enabled else { return }
                        let d = UserDefaults.standard
                        let manual = Theme(rawValue: theme) ?? .black
                        if d.string(forKey: Prefs.darkTheme) == nil {
                            darkTheme = (manual.isLight ? manual.counterpart : manual).rawValue
                        }
                        if d.string(forKey: Prefs.lightTheme) == nil {
                            lightTheme = (manual.isLight ? manual : manual.counterpart).rawValue
                        }
                    }
                swatches(followSystem && systemAppearance.isDark ? "Dark — Active" : "Dark", Theme.darkThemes, isLightGroup: false)
                swatches(followSystem && !systemAppearance.isDark ? "Light — Active" : "Light", Theme.lightThemes, isLightGroup: true)
                SettingNote(followSystem
                    ? "Switches between your dark and light theme as macOS changes its appearance."
                    : "A theme colors terminals and the text of files and notes. The rest of the window turns light or dark to match.")
            }
            Section("Accent") {
                Picker("Accent color", selection: $accent) {
                    ForEach(Appearance.accents, id: \.id) { choice in
                        HStack(spacing: 8) {
                            Circle().fill(Color(nsColor: Appearance.accent(choice.id, theme: current))).frame(width: 10, height: 10)
                            Text(choice.label)
                        }
                        .tag(choice.id)
                    }
                }
                SettingNote("Links and highlights in the chat and the panels.")
            }
            Section("Status colors") {
                Toggle("Color-blind friendly", isOn: $colorBlindPalette)
                HStack(spacing: 12) {
                    statusSwatch("Working", Palette.working)
                    statusSwatch("Needs you", Palette.needs)
                    statusSwatch("Done", Palette.done)
                    statusSwatch("Failed", Palette.error)
                    statusSwatch("Subagent", Palette.agent)
                }
                .id(colorBlindPalette)
                SettingNote("The Okabe–Ito palette helps distinguish status and diff colors.")
            }
        }
        .formStyle(.grouped)
    }

    private func statusSwatch(_ label: String, _ color: Color) -> some View {
        HStack(spacing: 5) {
            Circle().fill(color).frame(width: 8, height: 8)
            Text(label).font(.caption)
        }
    }

    /// A row of theme cards: background, chrome strip, sample text and six palette colours.
    private func swatches(_ title: String, _ themes: [Theme], isLightGroup: Bool) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(title).font(.caption).foregroundStyle(.secondary)
            LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 6), count: 5), spacing: 6) {
                ForEach(themes) { option in
                    let isSelected = followSystem
                        ? option == chosen(isDark: !isLightGroup)
                        : option == current
                    Button {
                        if followSystem {
                            if isLightGroup { lightTheme = option.rawValue } else { darkTheme = option.rawValue }
                        } else {
                            theme = option.rawValue
                        }
                    } label: {
                        VStack(alignment: .leading, spacing: 0) {
                            // Five cards share the row: the sample keeps its width and the
                            // dots sit closer, or "Aa" breaks in two and loses half a letter.
                            HStack(spacing: 0) {
                                Text("Aa").font(.system(size: 12, weight: .semibold)).foregroundStyle(Color(nsColor: option.foreground))
                                    .fixedSize()
                                Spacer(minLength: 4)
                                HStack(spacing: 3) {
                                    ForEach(Array(option.swatch.enumerated()), id: \.offset) { _, color in
                                        Circle().fill(Color(nsColor: color)).frame(width: 6, height: 6)
                                    }
                                }
                            }
                            .padding(.horizontal, 7)
                            .padding(.vertical, 7)
                            .background(Color(nsColor: option.background))
                            Text(option.label)
                                .font(.system(size: 10))
                                .lineLimit(1)
                                .minimumScaleFactor(0.85)
                                .foregroundStyle(Color(nsColor: option.foreground))
                                .frame(maxWidth: .infinity, alignment: .leading)
                                .padding(.horizontal, 7)
                                .padding(.vertical, 4)
                                .background(Color(nsColor: option.chrome))
                        }
                        .clipShape(RoundedRectangle(cornerRadius: 8))
                        .overlay(RoundedRectangle(cornerRadius: 8).strokeBorder(isSelected ? Color.accent : Color.primary.opacity(0.12), lineWidth: isSelected ? 2 : 1))
                    }
                    .buttonStyle(.plain)
                    .help(option.label)
                }
            }
        }
        .padding(.vertical, 2)
    }
}

struct SessionSettings: View {
    @AppStorage(Prefs.sessionView) private var sessionView = "terminal"
    @AppStorage(Prefs.playAgent) private var playAgent = "claude"
    @AppStorage(Prefs.startWithoutHistory) private var startWithoutHistory = "fresh"
    @AppStorage(Prefs.autoResume) private var autoResume = false
    @AppStorage(Prefs.bypassPermissions) private var bypassPermissions = false
    @AppStorage(Prefs.cliEnabled) private var cliEnabled = true

    var body: some View {
        Form {
            Section("View") {
                Picker("Show agent sessions as", selection: $sessionView) {
                    Text("Terminal").tag("terminal")
                    Text("Chat").tag("transcript")
                }
                .pickerStyle(.segmented)
                SettingNote("Projects can override this view. Gemini opens in chat. Press ⌥⌘P to peek at the terminal.")
            }
            Section("Startup") {
                Picker("Play in a shell starts", selection: $playAgent) {
                    Text("Claude Code").tag("claude")
                    Text("Codex").tag("codex")
                }
                Picker("Without saved history", selection: $startWithoutHistory) {
                    Text("Starts fresh").tag("fresh")
                    Text("Continue latest in folder").tag("continue")
                }
                SettingNote("Claude Code and Codex can resume the latest conversation in the folder.")
                Toggle("Resume agent sessions at launch", isOn: $autoResume)
                SettingNote("When off, open a restored session and press Play to start its agent.")
            }
            Section("Permissions") {
                Toggle("Let Claude Code skip permission requests", isOn: $bypassPermissions)
                SettingNote("Claude Code can edit files and run commands without asking. Only enable this in trusted folders. Explicit permission flags take precedence.")
            }
            Section("Integration") {
                Toggle("Give sessions the omux command", isOn: $cliEnabled)
                SettingNote("The omux command can list sessions, read terminal output and start sessions in the same project. omux asks you before an agent opens a shell or types into one. Changes apply at launch.")
            }
        }
        .formStyle(.grouped)
    }
}

struct NotificationSettings: View {
    @AppStorage(Prefs.notifyNeedsYou) private var notifyNeedsYou = true
    @AppStorage(Prefs.notifyDone) private var notifyDone = false
    @AppStorage(Prefs.notifyPrograms) private var notifyPrograms = true
    @AppStorage(Prefs.notifyStyle) private var notifyStyle = "banner"
    @AppStorage(Prefs.notifySound) private var notifySound = "Default"

    var body: some View {
        Form {
            Section("Notify me") {
                Toggle("When a session needs me or fails", isOn: $notifyNeedsYou)
                Toggle("When a session finishes", isOn: $notifyDone)
                Toggle("When a program in a session sends one", isOn: $notifyPrograms)
                SettingNote("Alerts apply to sessions in the background. Terminal notifications use OSC 9 or OSC 777.")
            }
            Section("Style") {
                Picker("Show as", selection: $notifyStyle) {
                    Text("Banner and sound").tag("banner")
                    Text("Sound only").tag("sound")
                }
                HStack {
                    Picker("Sound", selection: $notifySound) {
                        ForEach(Notifier.sounds, id: \.self) { Text($0).tag($0) }
                    }
                    Button("Play") { Notifier.shared.playSound() }.controlSize(.small)
                }
            }
        }
        .formStyle(.grouped)
    }
}


struct TextSettings: View {
    @AppStorage(Prefs.fontFamily) private var fontFamily = ""
    @AppStorage(Prefs.fontSize) private var fontSize = Fonts.defaultSize
    @AppStorage(Prefs.transcriptFont) private var transcriptFont = ""
    @AppStorage(Prefs.transcriptSize) private var transcriptSize = 12.0
    @AppStorage(Prefs.transcriptWidth) private var transcriptWidth = TranscriptStyle.defaultWidth
    @AppStorage(Prefs.transcriptDensity) private var transcriptDensity = "comfortable"
    @AppStorage(Prefs.transcriptLayout) private var transcriptLayout = TranscriptStyle.defaultLayout
    @AppStorage(Prefs.transcriptBubbles) private var transcriptBubbles = "tinted"
    @AppStorage(Prefs.transcriptTimestamps) private var transcriptTimestamps = true

    var body: some View {
        Form {
            Section("Terminal and code") {
                Picker("Font", selection: $fontFamily) {
                    Text("System Mono").tag("")
                    ForEach(Fonts.monospaceFamilies, id: \.self) { Text($0).tag($0) }
                }
                LabeledContent("Size") { Stepper("\(Int(fontSize)) pt", value: $fontSize, in: Fonts.sizes) }
                SettingNote("The file editor and code in the chat use this font too. ⌘+ and ⌘− change the size of the terminal or the chat, whichever is on show.")
            }
            Section("Chat") {
                Picker("Font", selection: $transcriptFont) {
                    ForEach(Appearance.transcriptFonts, id: \.id) { Text($0.label).tag($0.id) }
                }
                LabeledContent("Size") { Stepper("\(Int(transcriptSize)) pt", value: $transcriptSize, in: Appearance.transcriptSizes) }
                Picker("Layout", selection: $transcriptLayout) {
                    Text("Chat").tag("chat")
                    Text("Cards").tag("cards")
                    Text("Plain").tag("plain")
                }
                SettingNote("Chat and Cards fold an answer's steps and the older turns. Plain shows everything as it came.")
                Picker("Width", selection: $transcriptWidth) {
                    ForEach(Appearance.widths, id: \.id) { Text($0.label).tag($0.id) }
                }
                .pickerStyle(.segmented)
                Picker("Density", selection: $transcriptDensity) {
                    ForEach(Appearance.densities, id: \.id) { Text($0.label).tag($0.id) }
                }
                .pickerStyle(.segmented)
                Picker("Your messages", selection: $transcriptBubbles) {
                    ForEach(Appearance.bubbles, id: \.id) { Text($0.label).tag($0.id) }
                }
                .pickerStyle(.segmented)
                // A card's header has no bubble to style.
                .disabled(transcriptLayout == "cards")
                Toggle("Show the time on your messages", isOn: $transcriptTimestamps)
                if transcriptLayout == "cards" { SettingNote("Cards have no message bubble to style.") }
            }
        }
        .formStyle(.grouped)
    }
}
