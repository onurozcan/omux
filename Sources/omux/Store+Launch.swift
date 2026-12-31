import AppKit
import OmuxCore

/// Bringing a session's terminal and its agent up, and taking them down.
extension Store {
    func startAllSessions() {
        let all = allTabs
        resuming = Set(all.map(\.tab.id))
        var waiting = all.map(\.tab.id)
        // A few at a time: all at once they take the Mac for themselves, and every one of them is
        // slow to come up. The next goes when one is there, and one that takes long holds up nobody.
        Task { @MainActor [weak self] in
            var coming: [UUID: Date] = [:]
            while let self, !waiting.isEmpty {
                let now = Date()
                coming = coming.filter { now.timeIntervalSince($1) < 12 && self.isComingUp($0) }
                while let id = Self.nextToStart(waiting, selected: self.selectedTabID, coming: coming.count) {
                    waiting.removeAll { $0 == id }
                    guard self.terminals[id] == nil, let loc = self.location(of: id) else { continue }
                    _ = self.makeTerminal(tab: self.groups[loc.group].tabs[loc.tab], group: self.groups[loc.group])
                    coming[id] = now
                }
                try? await Task.sleep(for: .milliseconds(150))
            }
        }
    }

    /// Which session the launch brings up next: the one on screen at once, the others in their
    /// order while fewer than three are on their way.
    nonisolated static func nextToStart(_ waiting: [UUID], selected: UUID?, coming: Int) -> UUID? {
        if let selected, waiting.contains(selected) { return selected }
        return coming < 3 ? waiting.first : nil
    }

    private func isComingUp(_ id: UUID) -> Bool {
        guard let rt = runtime[id], !rt.exited, rt.provider == .claude || rt.provider == .codex else { return false }
        return isStarting(id) || (rt.provider == .codex ? !rt.tuiReady : rt.statusState == nil)
    }

    private func typeStart(_ command: String, into view: TermView, _ id: UUID) {
        let typed = Date()
        startTyped[id] = typed
        view.send(txt: command + "\n")
        // Another program's questions stay in its terminal: they can't be told from its output.
        if let agent = runtime[id]?.provider, agent == .claude || agent == .codex { followStart(of: id, in: view, typed: typed) }
    }

    /// What an agent asks on its way up comes before it reports anything or names its window: whether to
    /// use a project's new MCP server or to trust a hook. It is read from the screen until the prompt box is there.
    private func followStart(of id: UUID, in view: TermView, typed: Date) {
        Task { @MainActor [weak self, weak view] in
            var read: UInt64?, asks: TabRuntime.Ask?
            while true {
                try? await Task.sleep(for: .milliseconds(300))
                guard let self, let view, self.terminals[id] === view, self.startTyped[id] == typed, let rt = self.runtime[id] else { return }
                // Codex's server says how it is before its terminal is there.
                let isCodex = rt.provider == .codex
                var isUp = rt.exited || !isCodex && rt.statusState != nil
                if !isUp, view.outputGeneration != read {
                    read = view.outputGeneration
                    let lines = self.screenLines(id, count: ClaudeScreen.dialogLines)
                    asks = self.screenDialog(id).map { .start($0.title) }
                    isUp = asks == nil && (isCodex ? Self.showsCodexComposer(lines) : ClaudeScreen.showsPrompt(lines))
                    if !rt.busy, !isCodex { self.refreshBusy(id) }
                }
                let isOver = isUp || self.agentIsGone(id) || asks == nil && Date().timeIntervalSince(typed) > 120
                if isOver { asks = nil }
                // What its hooks ask by now comes first.
                if rt.asks != asks, rt.asks?.isStart ?? true { self.applyAsk(asks, for: id) }
                if isOver { return }
            }
        }
    }

    /// The agent has quit or was killed, and its shell is back at the prompt: what is typed there
    /// now would run as a command.
    func agentIsGone(_ id: UUID) -> Bool {
        guard let rt = runtime[id], !rt.exited else { return true }
        // Gemini doesn't run in the session's shell.
        if usesGemini(id) { return false }
        if isLaunching(id) || startTyped[id].map({ Date().timeIntervalSince($0) < 3 }) == true { return false }
        return terminalAtShell(id)
    }

    @discardableResult
    func makeTerminal(tab: TabItem, group: TabGroup, command: String? = nil, fresh: Bool = false) -> TermView {
        let view = TermView(tabID: tab.id)
        terminals[tab.id] = view
        // A replaced view (restart) still reports its exit; only the current one may update the tab.
        view.onEvent = { [weak self, weak view] event in
            guard let self, let view, self.terminals[tab.id] === view else { return }
            self.handle(event, for: tab.id)
        }
        launch(view, tab: tab, group: group, command: command, fresh: fresh)
        return view
    }

    func launch(_ view: TermView, tab: TabItem, group: TabGroup, command: String?, fresh: Bool) {
        if let host = group.host, group.isRemote { launchRemote(view, tab: tab, group: group, host: host, command: command); return }
        let home = NSHomeDirectory()
        var dir = ((tab.directory ?? group.directory) as NSString?)?.expandingTildeInPath ?? home
        var isDir: ObjCBool = false
        if !FileManager.default.fileExists(atPath: dir, isDirectory: &isDir) || !isDir.boolValue { dir = home }

        let inherited = ProcessInfo.processInfo.environment
        let shell = inherited["SHELL"] ?? "/bin/zsh"
        // A clean login environment, like Terminal.app: nothing leaks in from whoever
        // launched omux (e.g. a Claude session's CLAUDE_CODE_* markers).
        var env: [String: String] = [
            "HOME": home,
            "USER": inherited["USER"] ?? NSUserName(),
            "LOGNAME": inherited["LOGNAME"] ?? NSUserName(),
            "SHELL": shell,
            "TMPDIR": inherited["TMPDIR"] ?? NSTemporaryDirectory(),
            "LANG": inherited["LANG"] ?? "en_US.UTF-8",
            "TERM": "xterm-256color",
            "COLORTERM": "truecolor",
            "TERM_PROGRAM": "omux",
        ]
        if let enc = inherited["__CF_USER_TEXT_ENCODING"] { env["__CF_USER_TEXT_ENCODING"] = enc }
        env.merge(cliEnvironment(for: tab.id, path: "/opt/homebrew/bin:/usr/local/bin:/usr/bin:/bin:/usr/sbin:/sbin")) { $1 }
        if let codexHome = inherited["CODEX_HOME"] { env["CODEX_HOME"] = codexHome }
        if let geminiHome = inherited["GEMINI_CLI_HOME"] { env["GEMINI_CLI_HOME"] = geminiHome }
        let provider = tab.resolvedProvider(in: group)
        if provider == .codex {
            env["OMUX_CODEX_TOKEN"] = CodexManager.shared.connection(for: tab.id).token
        }
        // Lets a worktree's setup reach the main checkout, e.g. `cp "$OMUX_REPO/.env" .`.
        if let worktree = tab.worktree { env["OMUX_REPO"] = worktree.repo }

        view.startProcess(
            executable: shell,
            args: ["-l"],
            environment: env.map { "\($0.key)=\($0.value)" },
            execName: "-" + (shell as NSString).lastPathComponent,
            currentDirectory: dir
        )
        ClaudeHooks.shared.reset(tab.id)
        update(tab.id) { $0.started(provider, in: dir) }

        // A tab without a project folder (or whose folder is gone) opens in the home folder;
        // there the agent waits until the user starts it.
        if command == nil, !provider.startsAutomatically(in: dir, home: home) {
            // Once per project, and quietly: the shell is open, only the agent waits.
            if !folderNoticed.contains(group.id) {
                folderNoticed.insert(group.id)
                Notices.shared.post("Pick a folder for \(group.name)",
                                    detail: "\(provider.label) starts only in a project folder. Right-click the project › Edit Project… to set one, or press ▶ to start it in your home folder anyway.",
                                    isError: false)
            }
            return
        }

        if provider == .gemini {
            // Setup runs in the visible shell with OMUX_REPO. The separate ACP
            // process must wait for that shell to report success.
            if let command, !command.isEmpty {
                let token = UUID()
                pendingCommands[tab.id] = token
                applyStatus(.working, kind: "setup", message: "Setting up the worktree…", children: [], for: tab.id)
                view.send(txt: Self.geminiSetup(command, token: token) + "\n")
            } else if selectedTabID == tab.id { prepareGemini(tab.id) }
        } else if provider == .codex, command == nil {
            startCodex(view, tab: tab, cwd: dir, fresh: fresh)
        } else if let command = command ?? startupCommand(tab: fresh ? tab : continuing(tab, in: dir), group: group), !command.isEmpty {
            let token = UUID()
            pendingCommands[tab.id] = token
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) { [weak self, weak view] in
                guard let self, self.pendingCommands[tab.id] == token else { return }
                self.pendingCommands[tab.id] = nil
                guard let view, self.terminal(ifRunning: tab.id) === view else { return }
                self.typeStart(command, into: view, tab.id)
            }
        }
    }

    /// A session of a project on another machine: the terminal runs SSH attached to the session
    /// there. The host starts the agent, once, when it starts the session; attached again after
    /// a restart of omux or a dropped connection, the session is as it was left.
    private func launchRemote(_ view: TermView, tab: TabItem, group: TabGroup, host: String, command: String?) {
        let inherited = ProcessInfo.processInfo.environment
        let home = NSHomeDirectory()
        var env: [String: String] = [
            "HOME": home, "USER": inherited["USER"] ?? NSUserName(), "LOGNAME": inherited["LOGNAME"] ?? NSUserName(),
            "PATH": "/usr/bin:/bin:/usr/sbin:/sbin:/opt/homebrew/bin:/usr/local/bin",
            "LANG": inherited["LANG"] ?? "en_US.UTF-8", "TERM": "xterm-256color", "COLORTERM": "truecolor", "TERM_PROGRAM": "omux",
        ]
        // The user's keys, and whatever asks for a passphrase in a window.
        for key in ["SSH_AUTH_SOCK", "SSH_ASKPASS", "DISPLAY"] { if let value = inherited[key] { env[key] = value } }
        let directory = tab.directory ?? group.directory
        let provider = tab.resolvedProvider(in: group)
        let run = command ?? remoteStartupCommand(tab: tab, group: group)
        let script = RemoteHost.script(host: host, tab: tab.id, name: tab.name, directory: directory, run: run)
        view.startProcess(executable: "/bin/sh", args: ["-c", script], environment: env.map { "\($0.key)=\($0.value)" },
                          execName: "sh", currentDirectory: home)
        // As it is saved: "~" is the home folder there, not this Mac's.
        update(tab.id) { $0.started(provider, in: directory) }
        if provider == .claude {
            RemoteMirrors.shared.follow(tab: tab.id, host: host, directory: directory ?? "~", session: tab.claudeSessionID.uuidString.lowercased())
        }
        // Codex is driven through its app-server, started on the machine and reached through a
        // tunnel; its TUI is then typed into the session's shell, as it is locally.
        if provider == .codex, command == nil { startCodex(view, tab: tab, cwd: directory ?? "~") }
    }

    /// What the host types into a new remote session's shell. For Claude Code, the session's
    /// own conversation: resumed when its copy here shows it exists, and when there is no copy
    /// to tell by, resumed if it can be and started if it can't.
    private func remoteStartupCommand(tab: TabItem, group: TabGroup) -> String? {
        let provider = tab.resolvedProvider(in: group)
        let raw = (tab.command ?? group.command ?? "").trimmingCharacters(in: .whitespaces)
        // Codex is started through its app-server, not by typing its name.
        guard provider != .shell, provider != .codex, !raw.isEmpty else { return nil }
        guard provider == .claude else { return raw }
        let flags = Self.claudeFlags(for: raw, tab: tab, group: group)
        let resume = Self.bypassIfEnabled(SessionProvider.claudeCommand(raw, sessionID: tab.claudeSessionID, conversationExists: true) + flags)
        let fresh = Self.bypassIfEnabled(SessionProvider.claudeCommand(raw, sessionID: tab.claudeSessionID, conversationExists: false) + flags)
        if RemoteHost.mirroredTranscript(tab.claudeSessionID.uuidString.lowercased()) != nil || resume == fresh { return resume }
        return "\(resume) || \(fresh)"
    }

    func usesGemini(_ id: UUID) -> Bool {
        guard let tab = tab(id), let group = group(containing: id), !group.isRemote else { return false }
        return tab.resolvedProvider(in: group) == .gemini
    }

    func releaseIdleGemini(_ id: UUID) -> Bool {
        guard let session = gemini[id], !session.working, !session.changing, !session.connecting,
              !isWatching(id) else { return false }
        setGemini(nil, for: id)
        update(id) { $0.agentConnected = false }
        return true
    }

    /// Connect only a visible tab. Restoring a workspace must not start a CLI for
    /// every dormant conversation, or run the provider in a missing project's place.
    func prepareGemini(_ id: UUID) {
        guard usesGemini(id), pendingCommands[id] == nil, runtime[id]?.statusKind != "setup", runtime[id]?.exited != true,
              let tab = tab(id), let group = group(containing: id) else { return }
        if let existing = gemini[id] {
            Task { await existing.connect() }
            return
        }
        let folder = configurationFolder(id)
        guard SessionProvider.gemini.startsAutomatically(in: folder),
              FileManager.default.fileExists(atPath: folder) else {
            applyStatus(.error, kind: nil, message: "Choose an existing project folder for Gemini.", children: [], for: id)
            return
        }
        let model = TranscriptModels.shared.model(for: tab, provider: .gemini,
            claudeFile: { [weak self] in self?.claudeTranscriptURL(for: id) },
            claudeFolder: { [weak self] in self?.claudeProjectFolderURL(for: id) },
            codexThread: { [weak self] in self?.tab(id)?.codexThreadID })
        let preferred = tab.model ?? (group.provider == .gemini ? group.model : nil)
        let session = GeminiSession(folder: folder, sessionID: tab.geminiSessionID, model: preferred, transcript: model)
        session.sharedServers = { [weak self] in
            guard let project = self?.group(containing: id) else { return [] }
            return self?.sessionServers(for: id, provider: .gemini, group: project) ?? []
        }
        session.onStatus = { [weak self, weak session] state, text in
            guard let self, let session, self.gemini[id] === session else { return }
            self.update(id) {
                $0.provider = .gemini; $0.agentConnected = session.ready; $0.busy = session.working
            }
            let kind = state == .blocked ? "permission" : state == .idle && model.endsWithInterruption ? "interrupted" : nil
            self.applyStatus(state, kind: kind, message: text, children: [], for: id)
        }
        session.onConversation = { [weak self] conversation, prompt in
            self?.updateTab(id) {
                $0.geminiSessionID = conversation
                if $0.autoName, let name = ConversationTitle.short(prompt) { $0.name = name }
            }
        }
        session.onModel = { [weak self] value in self?.updateTab(id) { $0.model = value } }
        session.onUnsent = { ComposeDrafts.giveBack($0, to: id) }
        setGemini(session, for: id)
        objectWillChange.send()
        Task { await session.connect() }
    }

    /// Keep interactive sign-in in Gemini CLI, away from transcript storage.
    func openGeminiCLI(for id: UUID) {
        guard usesGemini(id), let group = group(containing: id) else { return }
        var tab = TabItem(name: "Gemini CLI", directory: configurationFolder(id), command: "")
        tab.provider = .shell
        addSession(tab, to: group.id, setup: "gemini")
        TerminalPeek.shared.show(tab.id, store: self)
    }

    private func startCodex(_ view: TermView, tab: TabItem, cwd: String, fresh: Bool = false) {
        guard codexStarts[tab.id] == nil else { return }
        let host = group(containing: tab.id).flatMap { $0.isRemote ? $0.host : nil }
        update(tab.id) { $0.busy = true; $0.statusState = .working; $0.statusDetail = "Connecting to Codex…" }
        // As for Claude Code: ▶ in a shell continues what the folder has, and so does any session
        // without a conversation when Settings say so. One that another session holds stays with it.
        let continues = !fresh && (codexContinues.remove(tab.id) != nil || UserDefaults.standard.string(forKey: Prefs.startWithoutHistory) == "continue")
        let taken = Set(groups.flatMap(\.tabs).filter { $0.id != tab.id }.compactMap(\.codexThreadID))
        codexStarts[tab.id] = Task { [weak self, weak view] in
            defer {
                if let self, let view, self.terminals[tab.id] === view { self.codexStarts[tab.id] = nil }
            }
            do {
                let choice = self?.codexChoice(tabID: tab.id) ?? (model: nil, effort: nil)
                var cwd = cwd
                // Codex wants the folder's real path: on another machine, "~" is worked out there.
                if let host, let resolved = try? await RemoteMachines.folders(on: host, in: cwd).get().path { cwd = resolved }
                let shared = host == nil ? self?.group(containing: tab.id).flatMap { self?.sessionServers(for: tab.id, provider: .codex, group: $0) } : nil
                let launch = try await CodexManager.shared.prepare(tabID: tab.id, threadID: tab.codexThreadID, cwd: cwd, name: self?.tab(tab.id)?.name ?? tab.name, model: choice.model, effort: choice.effort, host: host,
                                                                           continuing: continues, taken: taken, fork: self?.codexForks[tab.id], sharedServers: shared ?? [])
                try Task.checkCancellation()
                guard let self, let view, self.terminals[tab.id] === view else { return }
                self.codexForks[tab.id] = nil
                self.updateTab(tab.id) { $0.codexThreadID = launch.threadID }
                CodexManager.shared.refreshTranscript(tab.id)
                self.save()
                self.update(tab.id) { $0.agentConnected = true; $0.agentConnectedAt = Date(); $0.busy = false }
                let setup = self.codexSetup.removeValue(forKey: tab.id)
                let command = self.codexFlags(launch.command, tabID: tab.id)
                self.typeStart(setup.map { Self.afterSetup($0, command) } ?? command, into: view, tab.id)
            } catch {
                guard !Task.isCancelled, let self, let view, self.terminals[tab.id] === view else { return }
                self.update(tab.id) { $0.busy = false; $0.statusState = .error; $0.statusDetail = Self.codexStartFailure(error) }
            }
        }
    }

    func closeAgent(_ id: UUID) {
        pendingCommands[id] = nil
        setGemini(nil, for: id)
        codexStarts.removeValue(forKey: id)?.cancel()
        CodexManager.shared.close(id)
    }

    /// Kills the shell and everything it spawned (claude, node, …), not just the shell.
    func killTree(_ view: TermView) {
        let pid = view.process.shellPid
        if pid > 0 { Darwin.kill(-pid, SIGHUP) }
        view.terminate()
        view.keepUntilExit()
    }

    /// Whether omux is still bringing the session's agent up: its command not yet typed, or
    /// Codex not yet connected.
    func isStarting(_ id: UUID) -> Bool {
        codexStarts[id] != nil || pendingCommands[id] != nil
    }

    /// The Codex server connects just before the terminal client is spawned: its command may
    /// not have reached the shell yet.
    private func isLaunching(_ id: UUID) -> Bool {
        if isStarting(id) { return true }
        guard let rt = runtime[id], rt.agentConnected, !rt.tuiReady, let since = rt.agentConnectedAt else { return false }
        return Date().timeIntervalSince(since) < 4
    }

    /// Codex's own words for a thread another Codex holds open, made actionable.
    nonisolated static func codexStartFailure(_ error: Error) -> String {
        let text = error.localizedDescription
        guard text.contains("already has an active writer") else { return text }
        return "Another Codex has this conversation open: a terminal, another omux, or an app-server left from a crash. Close it there, or start a new session."
    }

    /// ▶: brings the session forward, so what it starts is what you're looking at, and starts it.
    func start(_ id: UUID) {
        guard location(of: id) != nil, pendingCommands[id] == nil else { return }
        selectedTabID = id
        if SessionViewMode.showsTranscript(id, store: self), !TerminalPeek.shared.tabs.contains(id) {
            PromptShelf.shared.focus.send(id)
        } else if let view = terminals[id] { view.window?.makeFirstResponder(view) }
        launch(id)
    }

    /// Starts the selected provider in an idle shell or resumes its exact saved chat, leaving
    /// the selection alone.
    func launch(_ id: UUID) {
        // Claude Code updates itself in place: a start is a good moment to learn its new models.
        ClaudeModels.shared.refresh()
        guard let loc = location(of: id), pendingCommands[id] == nil else { return }
        if usesGemini(id) {
            if runtime[id]?.provider != .gemini || runtime[id]?.exited != false { restart(id) }
            prepareGemini(id)
            return
        }
        // ▶ in a plain shell turns it into an agent session, the one chosen in Settings.
        if groups[loc.group].tabs[loc.tab].resolvedProvider(in: groups[loc.group]) == .shell {
            let agent: SessionProvider = UserDefaults.standard.string(forKey: Prefs.playAgent) == "codex" ? .codex : .claude
            groups[loc.group].tabs[loc.tab].provider = agent
            groups[loc.group].tabs[loc.tab].command = agent.command
            // A folder that already has conversations goes on from its latest one, not from
            // nothing: the project's history outlives the sessions that were closed. One that
            // another session holds stays with it. Codex's are looked up as it starts.
            if agent == .codex { codexContinues.insert(id) }
            if agent == .claude, let folder = runtime[id]?.cwd ?? directory(of: groups[loc.group].tabs[loc.tab]) {
                takeLatestConversation(id, in: folder)
            }
        }
        var tab = groups[loc.group].tabs[loc.tab]
        var left = false
        if let view = terminals[id], !(runtime[id]?.exited ?? true) {
            if runtime[id]?.provider == .codex, runtime[id]?.statusState == .error,
               !CodexManager.shared.isConnected(id) {
                restart(id)
                return
            }
            let remote = groups[loc.group].isRemote
            // One that was up and has quit leaves its shell free, also with a job in the background.
            left = runtime[id]?.statusState != nil && agentIsGone(id)
            guard remote || left || !ProcessTree.hasChild(view.process.shellPid), codexStarts[id] == nil else { return }
            if remote, runtime[id]?.statusState != nil { return }
            if runtime[id]?.provider != tab.resolvedProvider(in: groups[loc.group]) { restart(id); return }
        }
        if tab.resolvedProvider(in: groups[loc.group]) != .claude {
            if let view = terminals[id], !(runtime[id]?.exited ?? true) {
                // A live Codex TUI is not an idle shell, even when its agent is idle.
                if provider(of: tab) == .codex {
                    startCodex(view, tab: tab, cwd: runtime[id]?.cwd ?? directory(of: tab) ?? NSHomeDirectory())
                } else if let command = startupCommand(tab: tab, group: groups[loc.group]), !command.isEmpty {
                    typeStart(command, into: view, id)
                }
            } else {
                restart(id)
            }
            return
        }
        tab = continuing(tab, in: runtime[id]?.cwd ?? directory(of: tab) ?? NSHomeDirectory())
        let session = tab.claudeSessionID.uuidString.lowercased()
        let command = startupCommand(tab: tab, group: groups[loc.group]) ?? Self.bypassIfEnabled("claude --session-id \(session)")
        if let view = terminals[id], !(runtime[id]?.exited ?? true) {
            // Asked now, not remembered: the flag is last set while the login shell was still
            // running its start-up helpers, and nothing refreshes it once the shell is idle.
            refreshBusyNow(id)
            guard left || !(runtime[id]?.busy ?? false) else { return }
            // What the one before it reported says nothing about this one.
            ClaudeHooks.shared.reset(id)
            update(id) { $0.statusState = nil; $0.statusKind = nil; $0.statusDetail = nil; $0.statusChildren = [] }
            typeStart(command, into: view, id)
        } else {
            terminals.removeValue(forKey: id)?.removeFromSuperview()
            makeTerminal(tab: tab, group: groups[loc.group], command: command)
            objectWillChange.send()
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) { [weak self] in self?.refreshBusy(id) }
    }

    /// Resolves the tab's command and, for `claude`, pins it to the tab's session id so the
    /// conversation resumes on relaunch.
    func startupCommand(tab: TabItem, group: TabGroup) -> String? {
        let raw = (tab.command ?? group.command ?? "").trimmingCharacters(in: .whitespaces)
        if tab.resolvedProvider(in: group) == .shell { return nil }
        guard !raw.isEmpty else { return nil }
        if !group.isRemote && tab.resolvedProvider(in: group) == .gemini { return nil }
        guard tab.resolvedProvider(in: group) == .claude else { return raw }
        let exists = Self.claudeSessionExists(tab)
        // No saved conversation: start fresh, or pick up the folder's latest if Settings say so. Here that one
        // has been looked up (see `continuing`); on another machine only Claude Code knows it.
        let continueLatest = group.isRemote && !exists && UserDefaults.standard.string(forKey: Prefs.startWithoutHistory) == "continue"
        var command = SessionProvider.claudeCommand(raw, sessionID: tab.claudeSessionID, conversationExists: exists, continueLatest: continueLatest)
        command += Self.claudeFlags(for: raw, tab: tab, group: group)
        if Self.cliEnabled, !group.isRemote {
            command = ClaudeHooks.adding(plugin: ClaudeHooks.pluginFolder, to: command, version: ClaudeHooks.currentVersion())
        }
        if !group.isRemote, !raw.contains("--strict-mcp-config") {
            do {
                let servers = sessionServers(for: tab.id, provider: .claude, group: group)
                if let argument = try SharedMCP.shared.claudeArgument(tab: tab.id, group: group, servers: servers) { command += " " + argument }
                return SharedMCPServer.guardClaudeTokens(Self.bypassIfEnabled(command), servers: servers)
            } catch {
                Notices.shared.post("Shared MCP unavailable", detail: error.localizedDescription, isError: true)
            }
        }
        return Self.bypassIfEnabled(command)
    }

    /// What is added to a session's Claude Code command: its model and effort, unless the command
    /// names its own, then the project's permission switch. Settings' switch comes after these and
    /// leaves a command that has a mode alone.
    nonisolated static func claudeFlags(for command: String, tab: TabItem, group: TabGroup) -> String {
        let choice = tab.modelAndEffort(in: group)
        var flags = ""
        if let model = choice.model, !command.contains("--model") { flags += " --model \(Git.quote(model))" }
        if let effort = choice.effort, !command.contains("--effort") { flags += " --effort \(effort)" }
        if tab.skipsPermissions(in: group) { flags += " --dangerously-skip-permissions" }
        return flags
    }

    /// Adds bypass permissions mode to a Claude Code command when Settings ask for it.
    static func bypassIfEnabled(_ command: String) -> String {
        UserDefaults.standard.bool(forKey: Prefs.bypassPermissions) ? SessionProvider.withBypassPermissions(command) : command
    }

    private func codexChoice(tabID: UUID) -> (model: String?, effort: String?) {
        guard let tab = tab(tabID), let group = group(containing: tabID) else { return (nil, nil) }
        return tab.modelAndEffort(in: group)
    }

    /// The same choice on the TUI's command line, for what it shows in its status line.
    private func codexFlags(_ command: String, tabID: UUID) -> String {
        let choice = codexChoice(tabID: tabID)
        var flags: [String] = []
        if let model = choice.model { flags.append("-c model=\(Git.quote(model))") }
        if let effort = choice.effort { flags.append("-c model_reasoning_effort=\(Git.quote(effort))") }
        return flags.isEmpty ? command : command + " " + flags.joined(separator: " ")
    }

    nonisolated static func geminiSetup(_ setup: String, token: UUID) -> String {
        let ok = "printf '\\033]7502;\(token):ok\\007'"
        let failed = "printf '\\033]7502;\(token):failed\\007'"
        return afterSetup(setup, ok) + " || " + failed
    }

    /// `command` after `setup`, only if it succeeds. A trailing ";" or "&" can't stand in
    /// front of "&&", and "&" already ends the setup by putting it in the background.
    nonisolated static func afterSetup(_ setup: String, _ command: String?) -> String {
        var setup = setup.trimmingCharacters(in: .whitespacesAndNewlines)
        // An escaped "\;" (find -exec) is an argument, not a separator.
        while setup.hasSuffix(";"), !setup.hasSuffix("\\;") { setup = String(setup.dropLast()).trimmingCharacters(in: .whitespaces) }
        guard let command else { return setup }
        let background = setup.hasSuffix("&") && !setup.hasSuffix("&&") && !setup.hasSuffix("\\&")
        return setup + (background ? " " : " && ") + command
    }

    /// Makes the session run the other agent, with a model if one was picked: a running session
    /// restarts into it, a stopped or plain shell session starts it. Each agent keeps its own
    /// conversation on the session, so coming back to one resumes where it left off; the hand-off
    /// the compose box sends carries what happened meanwhile.
    func switchProvider(_ id: UUID, to provider: SessionProvider, model: String?) {
        guard location(of: id) != nil, provider.isAgent, provider != .gemini || group(containing: id)?.isRemote == false else { return }
        updateTab(id) {
            $0.provider = provider
            $0.command = provider.command
            $0.model = model
        }
        if terminals[id] != nil, !(runtime[id]?.exited ?? true) { restart(id) } else { start(id) }
    }

    /// Whether the session has a conversation with the agent to resume: Codex's thread, or a
    /// transcript file for the Claude Code session id.
    func hasConversation(_ id: UUID, with provider: SessionProvider) -> Bool {
        guard let tab = tab(id) else { return false }
        switch provider {
        case .codex: return tab.codexThreadID != nil
        case .gemini: return tab.geminiSessionID != nil
        case .claude: return Self.claudeSessionExists(tab)
        default: return false
        }
    }

    /// `fresh` starts on the session's own conversation also when it has nothing in it yet, whatever
    /// Settings say about sessions without one.
    func restart(_ id: UUID, fresh: Bool = false, in folder: String? = nil) {
        PromptDelivery.shared.agentLeft(id, in: self)
        closeAgent(id)
        guard let loc = location(of: id) else { return }
        if let view = terminals.removeValue(forKey: id) {
            killTree(view)
            view.removeFromSuperview()
        }
        var tab = groups[loc.group].tabs[loc.tab]
        if let folder { tab.directory = folder }
        makeTerminal(tab: tab, group: groups[loc.group], fresh: fresh)
        objectWillChange.send()
    }
}
