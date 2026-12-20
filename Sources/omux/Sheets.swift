import AppKit
import SwiftUI

struct QuickSwitcher: View {
    @EnvironmentObject var store: Store
    @Environment(\.dismiss) private var dismiss
    @State private var query = ""
    @FocusState private var focused: Bool

    private struct Match: Identifiable {
        let tab: TabItem
        let group: TabGroup
        var id: UUID { tab.id }
    }

    private var matches: [Match] {
        store.allTabs
            .map { Match(tab: $0.tab, group: $0.group) }
            .filter { m in
                query.isEmpty ||
                    "\(m.tab.name) \(m.group.name) \(store.runtime[m.tab.id]?.title ?? "")"
                    .localizedCaseInsensitiveContains(query)
            }
    }

    var body: some View {
        VStack(spacing: 0) {
            TextField("Jump to session…", text: $query)
                .textFieldStyle(.plain)
                .font(.title3)
                .padding(12)
                .focused($focused)
                .onSubmit { if let first = matches.first { pick(first.id) } }
            Divider()
            List(matches.prefix(15)) { match in
                Button { pick(match.id) } label: {
                    HStack {
                        Circle()
                            .fill(store.runtime[match.id]?.statusColor ?? match.tab.color.color ?? Color.secondary.opacity(0.35))
                            .frame(width: 8, height: 8)
                        Text(match.tab.name)
                        Text(match.group.name).foregroundStyle(.secondary)
                        Spacer()
                        if let line = store.runtime[match.id]?.statusLine() {
                            Text(line).font(.caption).foregroundStyle(.secondary).lineLimit(1)
                        }
                    }
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
            }
            .listStyle(.plain)
        }
        .frame(width: 460, height: 380)
        .onAppear { focused = true }
        .onExitCommand { dismiss() }
    }

    private func pick(_ id: UUID) {
        store.selectedTabID = id
        dismiss()
    }
}

private func chooseDirectory(current: String) -> String? {
    let panel = NSOpenPanel()
    panel.canChooseDirectories = true
    panel.canChooseFiles = false
    panel.allowsMultipleSelection = false
    if !current.isEmpty {
        panel.directoryURL = URL(fileURLWithPath: (current as NSString).expandingTildeInPath)
    }
    return panel.runModal() == .OK ? panel.url?.path : nil
}

struct TabEditSheet: View {
    @EnvironmentObject var store: Store
    @Environment(\.dismiss) private var dismiss
    let tabID: UUID

    private enum CommandMode: String, CaseIterable, Identifiable {
        case inherit = "Project default", claude = "Claude Code", codex = "Codex", gemini = "Gemini", shell = "Plain shell", custom = "Custom"
        var id: String { rawValue }
    }

    @State private var name = ""
    @State private var directory = ""
    @State private var mode: CommandMode = .inherit
    @State private var customCommand = ""
    @State private var sessionID = UUID()
    @State private var codexThreadID: String?
    @State private var geminiSessionID: UUID?
    /// Only a fresh start is saved: Codex can assign or replace the thread while the sheet is open.
    @State private var freshConversation = false

    private var provider: SessionProvider {
        switch mode {
        case .inherit: return store.group(containing: tabID)?.provider ?? .shell
        case .claude: return .claude
        case .codex: return .codex
        case .gemini: return .gemini
        case .shell: return .shell
        case .custom: return .custom
        }
    }

    var body: some View {
        let group = store.group(containing: tabID)
        Form {
            TextField("Name", text: $name)
            HStack {
                TextField("Folder", text: $directory, prompt: Text(group?.directory ?? "~"))
                Button("Choose…") { if let dir = chooseDirectory(current: directory) { directory = dir } }
            }
            if !provider.startsAutomatically(in: directory.isEmpty ? group?.directory ?? "~" : directory) {
                HomeFolderHint(provider: provider)
            }
            Picker("Command", selection: $mode) {
                ForEach(CommandMode.allCases.filter { $0 != .gemini || (Persistence.workspaceEnabled && group?.isRemote == false) }) { Text($0.rawValue).tag($0) }
            }
            if mode == .custom {
                TextField("Command", text: $customCommand, prompt: Text("claude"))
            } else if mode == .inherit {
                Text(group?.command?.isEmpty == false ? group!.command! : "plain shell")
                    .font(.caption).foregroundStyle(.secondary)
            }
            if provider.isAgent {
                LabeledContent(provider.label + " conversation") {
                    VStack(alignment: .leading, spacing: 4) {
                        Text(provider == .gemini ? geminiSessionID?.uuidString.lowercased() ?? "New conversation" : provider == .codex ? codexThreadID ?? "New conversation" : sessionID.uuidString.lowercased())
                            .font(.caption.monospaced())
                            .textSelection(.enabled)
                            .foregroundStyle(.secondary)
                        Button("Start a fresh conversation on next restart") {
                            if provider == .gemini { geminiSessionID = nil }
                            else if provider == .codex { codexThreadID = nil }
                            else { sessionID = UUID() }
                            freshConversation = true
                        }
                        .controlSize(.small)
                    }
                }
            }
            HStack {
                Spacer()
                Button("Cancel") { dismiss() }.keyboardShortcut(.cancelAction)
                Button("Save") { save() }.keyboardShortcut(.defaultAction)
            }
        }
        .padding(20)
        .frame(width: 460)
        .onAppear {
            guard let tab = store.tab(tabID) else { return }
            name = tab.name
            directory = tab.directory ?? ""
            switch tab.provider {
            case .claude:
                if let command = tab.command, command != "claude" { mode = .custom; customCommand = command }
                else { mode = .claude }
            case .codex: mode = .codex
            case .gemini: mode = .gemini
            case .shell: mode = .shell
            case .custom: mode = .custom; customCommand = tab.command ?? ""
            case nil:
                switch tab.command {
                case nil: mode = .inherit
                case "": mode = .shell
                case "codex": mode = .codex
                case "gemini": mode = .gemini
                case "claude": mode = .claude
                case let cmd?: mode = .custom; customCommand = cmd
                }
            }
            sessionID = tab.claudeSessionID
            codexThreadID = tab.codexThreadID
            geminiSessionID = tab.geminiSessionID
        }
    }

    private func save() {
        store.updateTab(tabID) { tab in
            let trimmed = name.trimmingCharacters(in: .whitespaces)
            if !trimmed.isEmpty, trimmed != tab.name { tab.name = trimmed; tab.autoName = false }
            tab.directory = directory.isEmpty ? nil : directory
            switch mode {
            case .inherit: tab.command = nil; tab.provider = nil
            case .claude: tab.command = "claude"; tab.provider = .claude
            case .codex: tab.command = "codex"; tab.provider = .codex
            case .gemini: tab.command = "gemini"; tab.provider = .gemini
            case .shell: tab.command = ""; tab.provider = .shell
            case .custom: tab.command = customCommand; tab.provider = SessionProvider.infer(command: customCommand)
            }
            if freshConversation {
                if provider == .gemini { tab.geminiSessionID = nil }
                else if provider == .codex { tab.codexThreadID = nil } else { tab.claudeSessionID = sessionID }
            }
        }
        dismiss()
    }
}

struct GroupEditSheet: View {
    @EnvironmentObject var store: Store
    @Environment(\.dismiss) private var dismiss
    let groupID: UUID

    @State private var name = ""
    @State private var directory = ""
    @State private var command = ""
    @State private var provider = SessionProvider.claude
    @State private var useWorktrees = false
    @State private var worktreeSetup = ""
    @State private var sessionView = ""
    @State private var model = ""
    @State private var effort = ""
    @State private var skipPermissions = false
    @State private var host = ""
    /// The icon on file, a newly chosen one not yet saved, and whether the picture is to go.
    @State private var iconFile: String?
    @State private var pickedIcon: Data?
    @State private var removeIcon = false
    @State private var iconSite = ""
    @State private var fetchingIcon = false
    @State private var iconNotFound = false

    private var remote: Bool { !host.trimmingCharacters(in: .whitespaces).isEmpty }

    private var iconPreview: NSImage? {
        if removeIcon { return nil }
        return pickedIcon.flatMap(NSImage.init(data:)) ?? ProjectIcons.image(named: iconFile)
    }

    private enum Page: String, CaseIterable {
        case general = "General", sessions = "Sessions", worktrees = "Worktrees"
    }
    @State private var page = Page.general
    private var machine: String { host.trimmingCharacters(in: .whitespaces) }
    private var validation: String? {
        if name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { return "Enter a project name." }
        if remote && !RemoteMachines.isValid(machine) { return "Check the SSH address in General." }
        if remote && provider == .gemini { return "Choose a local folder or another agent." }
        return nil
    }

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 14) {
                WorkspaceProjectIcon(name: name, image: iconPreview,
                                     pinned: store.groups.first { $0.id == groupID }?.pinned == true, size: 46)
                VStack(alignment: .leading, spacing: 3) {
                    Text("Edit project").font(.title3.weight(.semibold))
                    Text(name.isEmpty ? "Untitled project" : name).foregroundStyle(.secondary).lineLimit(1)
                }
                Spacer(minLength: 6)
                Label(remote ? "SSH" : "This Mac", systemImage: remote ? "network" : "laptopcomputer")
                    .font(.caption.weight(.medium)).foregroundStyle(WorkspaceStyle.text)
                    .padding(.horizontal, 9).padding(.vertical, 5).background(WorkspaceStyle.hover, in: Capsule())
            }.padding(.horizontal, 22).padding(.top, 22)
            Picker("Project settings", selection: $page) {
                ForEach(Page.allCases, id: \.self) { Text($0.rawValue).tag($0) }
            }.labelsHidden().pickerStyle(.segmented).padding(.horizontal, 22).padding(.top, 20)

            Form {
                switch page {
                case .general: general
                case .sessions: sessions
                case .worktrees: worktrees
                }
            }
            .formStyle(.grouped).scrollContentBackground(.hidden)
            .id(page)
            Divider()
            HStack(spacing: 10) {
                if let validation { Text(validation).font(.caption).foregroundStyle(WorkspaceStyle.amber) }
                Spacer()
                Button("Cancel") { dismiss() }.keyboardShortcut(.cancelAction)
                Button("Save Changes") { save() }.keyboardShortcut(.defaultAction)
                    .disabled(validation != nil || fetchingIcon)
            }.padding(.horizontal, 22).padding(.vertical, 15)
        }
        .frame(width: 524, height: 508)
        .background(WorkspaceStyle.background)
        .onAppear {
            guard let group = store.groups.first(where: { $0.id == groupID }) else { return }
            name = group.name
            directory = group.directory ?? ""
            command = group.command ?? ""
            provider = command == group.provider.command ? group.provider : .custom
            useWorktrees = group.useWorktrees
            worktreeSetup = group.worktreeSetup
            sessionView = group.sessionView ?? ""
            model = group.model ?? ""
            effort = group.effort ?? ""
            skipPermissions = group.skipPermissions
            host = group.host ?? ""
            iconFile = group.icon
        }
    }

    @ViewBuilder private var general: some View {
        Section {
            TextField("Project name", text: $name, prompt: Text("Project name"))
            LabeledContent("Icon") {
                if iconPreview != nil {
                    Button("Use initials") { pickedIcon = nil; removeIcon = true }
                }
                Button("Choose image…") {
                    if let data = ProjectIcons.choose() { pickedIcon = data; removeIcon = false; iconNotFound = false }
                }.disabled(fetchingIcon)
            }
            HStack(spacing: 8) {
                TextField("Website", text: $iconSite, prompt: Text("example.com"))
                    .autocorrectionDisabled().onSubmit(fetchIcon)
                Button(fetchingIcon ? "Fetching…" : "Get icon", action: fetchIcon)
                    .disabled(fetchingIcon || iconSite.trimmingCharacters(in: .whitespaces).isEmpty)
            }
            if iconNotFound { Text("No icon found for this site.").font(.caption).foregroundStyle(.secondary) }
        }
        Section("Location") {
            MachineField(host: $host)
            if remote {
                RemoteFolderField(host: machine, folder: $directory)
                HStack {
                    MachineCheck(host: machine, folder: directory.isEmpty ? nil : directory, provider: provider)
                    Spacer()
                    Button("Test connection") {
                        Task { await RemoteMachines.shared.check(machine, folder: directory.isEmpty ? nil : directory) }
                    }.disabled(!RemoteMachines.isValid(machine))
                }
            } else {
                HStack {
                    TextField("Folder", text: $directory, prompt: Text("~"))
                    Button("Choose…") { if let dir = chooseDirectory(current: directory) { directory = dir } }
                }
            }
        }
        Text(remote ? "Choose a folder on \(machine). Sessions run there over SSH and continue when omux closes."
                    : "Leave Machine empty for this Mac, or enter an SSH host to work remotely.")
            .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
    }

    @ViewBuilder private var sessions: some View {
        Section("Session defaults") {
            Picker("Default agent", selection: $provider) {
                ForEach(SessionProvider.allCases.filter { $0 != .gemini || (Persistence.workspaceEnabled && !remote) }) { Text($0.label).tag($0) }
            }
            if provider == .custom {
                TextField("Command", text: $command)
            }
            if provider == .gemini {
                TextField("Model", text: $model, prompt: Text("Gemini CLI default"))
                Text("Gemini opens in chat. Choose the model and approval mode in the composer.").font(.caption).foregroundStyle(.secondary)
            }
            if provider == .claude || provider == .codex {
                TextField("Model", text: $model, prompt: Text(provider == .codex ? "Codex's default" : "claude-opus-5-5, or the plan's default"))
                    .font(.system(.body, design: .monospaced))
                Picker("Effort", selection: $effort) {
                    Text("Default").tag("")
                    ForEach(provider == .codex ? ["low", "medium", "high", "xhigh"] : ["auto", "low", "medium", "high", "xhigh", "max"], id: \.self) { Text($0).tag($0) }
                }
            }
            if provider == .claude {
                Toggle("Skip permission prompts", isOn: $skipPermissions)
                Text("Claude Code will run commands and edit files without asking. Only use this in an isolated environment.")
                    .font(.caption).foregroundStyle(skipPermissions ? AnyShapeStyle(Palette.needs) : AnyShapeStyle(.secondary))
                    .fixedSize(horizontal: false, vertical: true)
            }
            Picker("View", selection: $sessionView) {
                Text("Use app settings").tag("")
                Text("Terminal").tag("terminal")
                Text("Transcript").tag("transcript")
            }
        }
        if !remote, !provider.startsAutomatically(in: directory.isEmpty ? "~" : directory) {
            HomeFolderHint(provider: provider)
        }
        Text("Changes apply the next time a session starts. Running sessions keep their current settings.")
            .font(.caption).foregroundStyle(.secondary)
    }

    @ViewBuilder private var worktrees: some View {
        Section {
            Toggle("Give new sessions their own Git worktree", isOn: $useWorktrees)
            Text("Keep parallel changes in separate folders and branches within this repository.")
                .font(.caption).foregroundStyle(.secondary)
        }
        Section("Setup command") {
            TextField("Setup command", text: $worktreeSetup, prompt: Text("cp \"$OMUX_REPO/.env\" . && npm install"), axis: .vertical)
                .labelsHidden().font(.system(.body, design: .monospaced)).lineLimit(2...5)
            Text(WorktreeSetupHint.text).font(.caption).foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    /// Takes the icon of the website typed in. The only time omux contacts the site.
    private func fetchIcon() {
        let site = iconSite.trimmingCharacters(in: .whitespaces)
        guard !site.isEmpty, !fetchingIcon else { return }
        fetchingIcon = true; iconNotFound = false
        Task { @MainActor in
            let data = await ProjectIcons.fetch(site: site)
            fetchingIcon = false
            if let data { pickedIcon = data; removeIcon = false } else { iconNotFound = true }
        }
    }

    private func save() {
        let previousIcon = iconFile
        var newIcon = iconFile
        if let pickedIcon, let file = ProjectIcons.save(pickedIcon) { newIcon = file } else if removeIcon { newIcon = nil }
        if newIcon != previousIcon { ProjectIcons.remove(previousIcon) }
        store.updateGroup(groupID) { group in
            group.icon = newIcon
            let machine = host.trimmingCharacters(in: .whitespaces)
            // Only what ssh takes as a destination: never something it would read as an option.
            if machine.isEmpty { group.host = nil } else if RemoteMachines.isValid(machine) { group.host = machine; RemoteMachines.shared.remember(machine) }
            group.name = name.trimmingCharacters(in: .whitespaces).isEmpty ? group.name : name
            group.directory = directory.isEmpty ? nil : directory
            group.command = provider == .custom ? command : provider.command
            group.provider = provider == .custom ? SessionProvider.infer(command: command) : provider
            group.useWorktrees = useWorktrees
            group.worktreeSetup = worktreeSetup.trimmingCharacters(in: .whitespacesAndNewlines)
            group.sessionView = sessionView.isEmpty ? nil : sessionView
            let trimmedModel = model.trimmingCharacters(in: .whitespaces)
            group.model = trimmedModel.isEmpty ? nil : trimmedModel
            group.effort = effort.isEmpty ? nil : effort
            group.skipPermissions = skipPermissions && group.provider == .claude
        }
        dismiss()
    }
}

struct RecentSessionsSheet: View {
    @EnvironmentObject var store: Store
    @Environment(\.dismiss) private var dismiss
    @State private var sessions: [RecentConversation] = []
    @State private var loaded = false
    @State private var query = ""
    @State private var byFolder = false
    @State private var provider = SessionProvider.claude
    @State private var error: String?
    @FocusState private var focused: Bool

    private var matches: [RecentConversation] {
        sessions.filter { query.isEmpty || "\($0.prompt) \($0.folder)".localizedCaseInsensitiveContains(query) }
    }

    /// Folders ordered by their most recent session; sessions stay newest-first within each.
    private var folders: [(folder: String, sessions: [RecentConversation])] {
        var order: [String] = []
        var grouped: [String: [RecentConversation]] = [:]
        for session in matches {
            if grouped[session.folder] == nil { order.append(session.folder) }
            grouped[session.folder, default: []].append(session)
        }
        return order.map { ($0, grouped[$0]!) }
    }

    private var openIDs: Set<String> {
        Set(store.allTabs.compactMap { entry in
            switch store.provider(of: entry.tab) {
            case .claude: return "claude:" + entry.tab.claudeSessionID.uuidString.lowercased()
            case .gemini: return entry.tab.geminiSessionID.map { "gemini:" + $0.uuidString.lowercased() }
            case .codex: return entry.tab.codexThreadID.map { "codex:" + $0 }
            case .shell, .custom: return nil
            }
        })
    }

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 12) {
                TextField("Search recent conversations…", text: $query)
                    .textFieldStyle(.plain)
                    .font(.title3)
                    .focused($focused)
                    .onSubmit { if let first = matches.first { pick(first) } }
                Picker("", selection: $byFolder) {
                    Text("Recent").tag(false)
                    Text("By folder").tag(true)
                }
                .pickerStyle(.segmented)
                .labelsHidden()
                .fixedSize()
            }
            .padding(12)
            Picker("Agent", selection: $provider) {
                Text("Claude Code").tag(SessionProvider.claude)
                Text("Codex").tag(SessionProvider.codex)
                if Persistence.workspaceEnabled { Text("Gemini").tag(SessionProvider.gemini) }
            }
            .pickerStyle(.segmented)
            .padding(.horizontal, 12)
            .padding(.bottom, 10)
            Divider()
            if !loaded {
                ProgressView().frame(maxWidth: .infinity, maxHeight: .infinity)
            } else if matches.isEmpty {
                Text(error ?? (sessions.isEmpty ? "No \(provider.label) conversations found" : "No matches"))
                    .foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                List {
                    if byFolder {
                        ForEach(folders, id: \.folder) { entry in
                            Section(entry.folder) {
                                ForEach(entry.sessions) { row($0, showFolder: false) }
                            }
                        }
                    } else {
                        ForEach(matches) { row($0, showFolder: true) }
                    }
                }
                .listStyle(.plain)
            }
        }
        .frame(width: 560, height: 440)
        .onAppear { provider = store.selectedProvider.isAgent ? store.selectedProvider : .claude }
        .onExitCommand { dismiss() }
        .task(id: provider) {
            focused = true
            loaded = false; error = nil; sessions = []
            do {
                let result: [RecentConversation]
                if provider == .gemini {
                    result = await Task.detached { GeminiHistory.recent().map(RecentConversation.gemini) }.value
                } else if provider == .codex {
                    result = try await CodexManager.shared.recent().map(RecentConversation.codex)
                } else {
                    result = await Task.detached { RecentSession.load().map(RecentConversation.claude) }.value
                }
                guard !Task.isCancelled else { return }
                sessions = result; loaded = true
            } catch {
                guard !Task.isCancelled else { return }
                self.error = error.localizedDescription; loaded = true
            }
        }
    }

    private func row(_ session: RecentConversation, showFolder: Bool) -> some View {
        Button { pick(session) } label: {
            VStack(alignment: .leading, spacing: 2) {
                HStack {
                    Text(session.prompt).lineLimit(1)
                    Spacer()
                    if openIDs.contains(session.id) {
                        Text("open").font(.caption2).foregroundStyle(.secondary)
                    }
                }
                HStack {
                    if showFolder { Text(session.folder) }
                    Spacer()
                    Text(session.date, format: .relative(presentation: .named))
                }
                .font(.caption)
                .foregroundStyle(.secondary)
                .lineLimit(1)
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }

    private func pick(_ session: RecentConversation) {
        switch session {
        case .claude(let recent): store.openClaudeSession(recent)
        case .codex(let recent): store.openCodexSession(recent)
        case .gemini(let recent): store.openGeminiSession(recent)
        }
        dismiss()
    }
}

/// Shown when an agent would open in the home folder, where omux doesn't start it.
private struct HomeFolderHint: View {
    let provider: SessionProvider

    var body: some View {
        Text("Choose a project folder. In your home folder \(provider.label) doesn't start on its own: it would read Downloads, Documents, Pictures and Music, and macOS would ask you about each.")
            .font(.caption).foregroundStyle(.secondary)
            .fixedSize(horizontal: false, vertical: true)
    }
}
