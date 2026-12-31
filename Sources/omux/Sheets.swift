import AppKit
import SwiftUI

private extension String {
    /// The whole path of a folder shown from the home folder on.
    var expandedFolder: String { (self as NSString).expandingTildeInPath }
}

private func chooseDirectory(current: String) -> String? {
    let panel = NSOpenPanel()
    panel.canChooseDirectories = true
    panel.canCreateDirectories = true
    panel.canChooseFiles = false
    panel.allowsMultipleSelection = false
    if !current.isEmpty {
        panel.directoryURL = URL(fileURLWithPath: (current as NSString).expandingTildeInPath)
    }
    return panel.runModal() == .OK ? panel.url?.path.tildeAbbreviated : nil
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

    @ViewBuilder private var fields: some View {
        let group = store.group(containing: tabID)
        Form {
            TextField("Name", text: $name)
            if let group, group.isRemote {
                RemoteFolderField(host: group.host ?? "", folder: $directory, prompt: group.directory ?? "~")
            } else {
                HStack {
                    TextField("Folder", text: $directory, prompt: Text(group?.directory?.tildeAbbreviated ?? "~")).help(directory)
                    Button("Choose…") { if let dir = chooseDirectory(current: directory) { directory = dir } }
                }
                if !provider.startsAutomatically(in: directory.isEmpty ? group?.directory ?? "~" : directory) {
                    HomeFolderHint(provider: provider)
                }
            }
            Picker("Command", selection: $mode) {
                ForEach(CommandMode.allCases.filter { $0 != .gemini || group?.isRemote == false }) { Text($0.rawValue).tag($0) }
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
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("Edit session").font(.headline)
            fields
            Text("A new folder or command applies the next time the session starts.")
                .font(.caption).foregroundStyle(.secondary)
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
            directory = store.group(containing: tabID)?.isRemote == true ? tab.directory ?? "" : (tab.directory ?? "").tildeAbbreviated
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
        if name.trimmingCharacters(in: .whitespaces) != store.tab(tabID)?.name { store.rename(tabID, to: name) }
        store.updateTab(tabID) { tab in
            // On another machine "~" is the home folder there.
            tab.directory = directory.isEmpty ? nil : store.group(containing: tabID)?.isRemote == true ? directory : directory.expandedFolder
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
    @State private var agentTools = false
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
                ForEach(Page.allCases.filter { $0 != .worktrees || !remote }, id: \.self) { Text($0.rawValue).tag($0) }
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
        .onAppear {
            guard let group = store.groups.first(where: { $0.id == groupID }) else { return }
            name = group.name
            directory = group.isRemote ? group.directory ?? "" : (group.directory ?? "").tildeAbbreviated
            command = group.command ?? ""
            provider = command == group.provider.command ? group.provider : .custom
            useWorktrees = group.useWorktrees
            worktreeSetup = group.worktreeSetup
            sessionView = group.sessionView ?? ""
            model = group.model ?? ""
            effort = group.effort ?? ""
            skipPermissions = group.skipPermissions
            agentTools = group.agentTools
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
                    TextField("Folder", text: $directory, prompt: Text("~")).help(directory)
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
                ForEach(SessionProvider.allCases.filter { $0 != .gemini || !remote }) { Text($0.label).tag($0) }
            }
            if provider == .custom {
                TextField("Command", text: $command)
            }
            if provider == .gemini {
                TextField("Model", text: $model, prompt: Text("Gemini CLI default"))
                Text("Gemini opens in chat. Choose the model and approval mode in the composer.").font(.caption).foregroundStyle(.secondary)
            }
            if provider == .claude || provider == .codex {
                TextField("Model", text: $model, prompt: Text(provider == .codex ? "Codex's default" : "claude-opus-5-6, or the plan's default"))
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
                Text("Chat").tag("transcript")
            }
        }
        if !remote {
            Section("omux tools") {
                Toggle("Let agents use omux", isOn: $agentTools)
                Text("Agents can open this project's local pages in the Browser and look at them, show you files and changes, notify you, and use the project's notes. Starting or messaging another session follows the agent's own permission settings.")
                    .font(.caption).foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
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
            group.directory = directory.isEmpty ? nil : group.isRemote ? directory : directory.expandedFolder
            group.command = provider == .custom ? command : provider.command
            group.provider = provider == .custom ? SessionProvider.infer(command: command) : provider
            group.useWorktrees = useWorktrees
            group.worktreeSetup = worktreeSetup.trimmingCharacters(in: .whitespacesAndNewlines)
            group.sessionView = sessionView.isEmpty ? nil : sessionView
            let trimmedModel = model.trimmingCharacters(in: .whitespaces)
            group.model = trimmedModel.isEmpty ? nil : trimmedModel
            group.effort = effort.isEmpty ? nil : effort
            group.skipPermissions = skipPermissions && group.provider == .claude
            group.agentTools = agentTools && !group.isRemote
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
    /// The marked row, counted from the top: the arrow keys move it and Return opens it.
    @State private var index = 0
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

    /// The rows from top to bottom. The text field's actions read them and the marked one as they
    /// are when a key is pressed: SwiftUI may still hold the closure of an earlier drawing.
    private var rows: [RecentConversation] { byFolder ? folders.flatMap(\.sessions) : matches }
    private var marked: RecentConversation? {
        let rows = rows
        return rows.indices.contains(index) ? rows[index] : nil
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
        let mark = marked?.id
        VStack(spacing: 0) {
            HStack(spacing: 12) {
                TextField("Search recent conversations…", text: $query)
                    .textFieldStyle(.plain)
                    .font(.title3)
                    .focused($focused)
                    .onKeyPress(.upArrow) { index = max(0, index - 1); return .handled }
                    .onKeyPress(.downArrow) { index = max(0, min(index + 1, rows.count - 1)); return .handled }
                    .onSubmit { if let marked { pick(marked) } }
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
                Text("Gemini").tag(SessionProvider.gemini)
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
                ScrollViewReader { proxy in
                    List {
                        if byFolder {
                            ForEach(folders, id: \.folder) { entry in
                                Section(entry.folder) {
                                    ForEach(entry.sessions) { row($0, showFolder: false, marked: $0.id == mark) }
                                }
                            }
                        } else {
                            ForEach(matches) { row($0, showFolder: true, marked: $0.id == mark) }
                        }
                    }
                    .listStyle(.plain)
                    .onChange(of: index) { if let marked { proxy.scrollTo(marked.id) } }
                }
            }
        }
        .frame(width: 560, height: 440)
        .onAppear { provider = store.selectedProvider.isAgent ? store.selectedProvider : .claude }
        .onExitCommand { dismiss() }
        .onChange(of: query) { index = 0 }
        .onChange(of: byFolder) { index = 0 }
        .task(id: provider) {
            focused = true
            loaded = false; error = nil; sessions = []; index = 0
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

    private func row(_ session: RecentConversation, showFolder: Bool, marked: Bool) -> some View {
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
            .padding(6)
            .contentShape(Rectangle())
            .background(.primary.opacity(marked ? 0.09 : 0), in: RoundedRectangle(cornerRadius: 8))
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
