import AppKit
import OmuxCore
import os

/// The agents' own files: which conversation a session is on, and opening an earlier one.
extension Store {
    func openGeminiSession(_ recent: RecentSession) {
        if let existing = allTabs.first(where: { $0.tab.geminiSessionID == recent.id && usesGemini($0.tab.id) }) {
            selectedTabID = existing.tab.id
            return
        }
        var tab = TabItem(name: recent.tabName, command: "gemini")
        tab.provider = .gemini; tab.geminiSessionID = recent.id
        addSession(tab, to: projectID(for: recent.cwd, .gemini))
    }

    /// A new session that carries on from a Codex conversation as it stood after `turn`.
    func forkCodex(_ id: UUID, after turn: String) {
        guard let group = group(containing: id), let source = tab(id), let thread = source.codexThreadID else { return }
        // The folder, not the worktree itself: closing the copy must not remove it.
        var copy = TabItem(name: String(source.name.prefix(50)) + " · fork", directory: source.directory, command: source.command)
        copy.provider = .codex
        copy.model = source.model; copy.effort = source.effort
        codexForks[copy.id] = CodexFork(thread: thread, turn: turn)
        addSession(copy, to: group.id, fresh: true)
    }

    /// Claude Code's project folder for the session's working directory, where its transcript
    /// and subagent folders appear. nil for a session without a folder.
    func claudeProjectFolderURL(for id: UUID) -> URL? {
        guard let tab = tab(id) else { return nil }
        // A remote session's files are copied to a folder of its own here.
        if let host = group(containing: id)?.host, !host.isEmpty { return RemoteHost.mirrorFolder(host: host, tab: id) }
        guard let folder = runtime[id]?.cwd ?? directory(of: tab) else { return nil }
        return URL(fileURLWithPath: ClaudePaths.projects(config: tab.claudeConfig) + "/" + Self.claudeProjectFolder(for: folder))
    }

    /// The transcript of the session's Claude Code conversation. The `claude` running in the
    /// terminal first (see `ClaudeProcesses`): that follows a /clear, a `claude` typed into a
    /// shell, or `claude --continue`. Else the tab's own id.
    func claudeTranscriptURL(for id: UUID) -> URL? { claudeLook(for: id)?.transcript() }

    /// The same, looked up off the main thread: for the looks that repeat.
    func findClaudeTranscript(for id: UUID) async -> URL? {
        guard let look = claudeLook(for: id) else { return nil }
        return await ProcessTree.look { look.transcript() }
    }

    /// How to find the conversation the session is on: the one its `claude` is on, else the
    /// session's own, in its project folder.
    func claudeLook(for id: UUID) -> ClaudeLook? {
        guard let tab = tab(id) else { return nil }
        let shell = terminals[id].flatMap { (runtime[id]?.exited ?? true) ? nil : $0.process.shellPid }
        return ClaudeLook(pinned: tab.claudeSessionID.uuidString.lowercased(), shell: shell, project: claudeProjectFolderURL(for: id), config: tab.claudeConfig)
    }

    /// A live conversation with a transcript, in the folder that transcript is in; else the
    /// session's own id in its project folder.
    nonisolated static func claudeConversation(pinned: String, live: [String], project: URL?,
                                               lookup: (String) -> URL?) -> (session: String, project: URL?) {
        for session in live {
            if let url = lookup(session) { return (session, url.deletingLastPathComponent()) }
        }
        return (pinned, project)
    }

    /// A background agent or a prompt left in scrollback must never authorize
    /// input to the shell. Require a live Claude record for the PTY foreground job.
    func foregroundClaude(_ id: UUID) -> pid_t? {
        guard let view = terminals[id], runtime[id]?.exited == false else { return nil }
        let pid = tcgetpgrp(view.process.childfd)
        guard pid > 0, pid != view.process.shellPid else { return nil }
        return ClaudeProcesses.shared.session(of: pid) == nil ? nil : pid
    }

    /// After /clear, /branch or /resume Claude Code is on another conversation: the session goes on
    /// with that one, also when it is started again.
    func claudeMoved(_ id: UUID, to session: String, file: String? = nil) {
        if let file {
            let config = ClaudePaths.config(of: file)
            if tab(id)?.claudeConfig != config { updateTab(id) { $0.claudeConfig = config } }
        }
        Task { @MainActor [weak self] in
            // The record of its process can be a moment behind.
            for _ in 0..<20 {
                guard let self else { return }
                let front = self.foregroundClaude(id).flatMap(ClaudeProcesses.shared.session(of:))
                if self.claudeMoved(id, to: session, front: front) { return }
                try? await Task.sleep(for: .milliseconds(100))
            }
        }
    }

    /// Takes the conversation over once the Claude Code in the front of the terminal is on it: a copy
    /// that /fork left in the background and a `claude -p` in a command report theirs too.
    /// Every message names it again, and only another one is news: the session may have been given a
    /// fresh one for its next start.
    @discardableResult
    func claudeMoved(_ id: UUID, to session: String, front: String?) -> Bool {
        guard session.lowercased() == front, let conversation = UUID(uuidString: session), group(containing: id)?.isRemote == false else { return false }
        let link = ClaudeHooks.shared.link(id)
        guard link.followed != session else { return true }
        link.followed = session
        if tab(id)?.claudeSessionID != conversation { updateTab(id) { $0.claudeSessionID = conversation } }
        TranscriptModels.shared.existing(id)?.refreshClaudeDialog()
        return true
    }

    /// Whether `pid` is the Claude Code in the front of the session's own terminal.
    func runsClaude(_ pid: pid_t, in id: UUID) -> Bool {
        guard let view = terminals[id], let rt = runtime[id], !rt.exited, rt.provider == .claude, pid != view.process.shellPid else { return false }
        return tcgetpgrp(view.process.childfd) == pid
    }

    /// Where Claude Code records the conversation of the process `pid`.
    nonisolated static func claudePidFile(_ pid: pid_t, configDirectory: String?, home: String) -> String {
        let config = configDirectory.flatMap { $0.isEmpty ? nil : ($0 as NSString).expandingTildeInPath } ?? home + "/.claude"
        return "\(config)/sessions/\(pid).json"
    }

    /// The session id in a Claude Code process record.
    nonisolated static func claudeSessionID(pidFile path: String) -> String? {
        guard let data = FileManager.default.contents(atPath: path),
              let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return nil }
        // The id becomes part of a file path, and the record is whatever a process in the
        // session wrote: only a real session id is taken.
        guard let id = object["sessionId"] as? String, UUID(uuidString: id) != nil else { return nil }
        return id.lowercased()
    }

    /// Reads KERN_PROCARGS2: the argument count, the executable's path and the NULs after it,
    /// the arguments, then the environment up to an empty string.
    nonisolated static func processArguments(_ bytes: [UInt8]) -> (arguments: [String], environment: [String: String]) {
        guard bytes.count >= 4 else { return ([], [:]) }
        let argc = Int(bytes.withUnsafeBytes { $0.loadUnaligned(as: Int32.self) })
        var index = 4
        func next() -> String? {
            guard index < bytes.count else { return nil }
            let start = index
            while index < bytes.count, bytes[index] != 0 { index += 1 }
            defer { index += 1 }
            return String(decoding: bytes[start..<index], as: UTF8.self)
        }
        _ = next()
        while index < bytes.count, bytes[index] == 0 { index += 1 }
        var arguments: [String] = []
        while arguments.count < argc, let argument = next() { arguments.append(argument) }
        var environment: [String: String] = [:]
        while let entry = next(), !entry.isEmpty {
            guard let equals = entry.firstIndex(of: "=") else { continue }
            environment[String(entry[..<equals])] = String(entry[entry.index(after: equals)...])
        }
        return (arguments, environment)
    }

    /// The tab's own conversation, unless the running `claude` is on another one with a transcript.
    nonisolated static func claudeTranscriptURL(pinned: String, live: [String], lookup: (String) -> URL?) -> URL? {
        for session in live { if let url = lookup(session) { return url } }
        return lookup(pinned)
    }

    /// Claude Code's folder name for a project: its real path, links followed, with everything but
    /// ASCII letters and digits turned into "-". Asked for often, and the disk can be slow: followed once.
    nonisolated static func claudeProjectFolder(for directory: String) -> String {
        let path = ((directory as NSString).expandingTildeInPath as NSString).standardizingPath
        if let known = projectFolders.withLock({ $0[path] }) { return known }
        guard let real = realpath(path, nil) else { return ClaudePaths.projectFolder(for: path) }
        defer { free(real) }
        let name = ClaudePaths.projectFolder(for: String(cString: real))
        projectFolders.withLock { $0[path] = name }
        return name
    }
    private nonisolated static let projectFolders = OSAllocatedUnfairLock<[String: String]>(initialState: [:])

    /// The session with the conversation it starts on: without one of its own the folder's latest, when
    /// Settings say so.
    func continuing(_ tab: TabItem, in folder: String) -> TabItem {
        guard provider(of: tab) == .claude, group(containing: tab.id)?.isRemote == false,
              UserDefaults.standard.string(forKey: Prefs.startWithoutHistory) == "continue",
              !hasConversation(tab.id, with: .claude) else { return tab }
        takeLatestConversation(tab.id, in: folder)
        return self.tab(tab.id) ?? tab
    }

    /// Puts the session on the folder's latest conversation. One that another session holds stays with it:
    /// two on the same one don't see each other's messages.
    func takeLatestConversation(_ id: UUID, in folder: String) {
        let tabs = groups.flatMap(\.tabs)
        let taken = Set(tabs.filter { $0.id != id }.map(\.claudeSessionID))
        // Before its first start a session doesn't know where Claude Code keeps its files. Others do.
        for config in [tab(id)?.claudeConfig ?? tabs.compactMap(\.claudeConfig).first, nil] {
            guard let latest = Self.latestClaudeConversation(in: folder, taken: taken, projects: ClaudePaths.projects(config: config)) else { continue }
            return updateTab(id) { $0.claudeSessionID = latest; $0.claudeConfig = config }
        }
    }

    /// The folder's newest Claude conversation that has something in it, skipping the ones `taken`
    /// by other sessions and, as `claude --continue` does, those of scripts. nil for a folder
    /// Claude Code has never run in.
    nonisolated static func latestClaudeConversation(in directory: String, taken: Set<UUID> = [],
                                                      projects: String = ClaudePaths.projects()) -> UUID? {
        let folder = projects + "/" + claudeProjectFolder(for: directory)
        let fm = FileManager.default
        guard let names = try? fm.contentsOfDirectory(atPath: folder) else { return nil }
        var found: [(id: UUID, path: String, date: Date)] = []
        for name in names where name.hasSuffix(".jsonl") {
            guard let id = UUID(uuidString: String(name.dropLast(6))), !taken.contains(id),
                  let attributes = try? fm.attributesOfItem(atPath: folder + "/" + name),
                  (attributes[.size] as? Int ?? 0) > 0,
                  let date = attributes[.modificationDate] as? Date else { continue }
            found.append((id, folder + "/" + name, date))
        }
        return found.sorted { $0.date > $1.date }.first { !isScripted($0.path) }?.id
    }

    /// Whether a conversation was made by `claude -p` or the Agent SDK. Each record says so.
    private nonisolated static func isScripted(_ path: String) -> Bool {
        guard let handle = FileHandle(forReadingAtPath: path) else { return false }
        defer { try? handle.close() }
        return String(decoding: handle.readData(ofLength: 64 * 1024), as: UTF8.self).contains(#""entrypoint":"sdk"#)
    }

    /// Claude Code writes each conversation to <config>/projects/<project>/<session>.jsonl.
    static func claudeSessionExists(_ tab: TabItem) -> Bool {
        claudeTranscriptURL(tab.claudeSessionID.uuidString.lowercased(), config: tab.claudeConfig) != nil
    }

    /// The transcript file of a Claude Code session, once it has written one: in the folder the
    /// session's own Claude Code uses, else in ~/.claude.
    nonisolated static func claudeTranscriptURL(_ session: String, config: String?) -> URL? {
        for projects in [config, nil].map(ClaudePaths.projects(config:)) {
            for dir in (try? FileManager.default.contentsOfDirectory(atPath: projects)) ?? [] {
                let path = "\(projects)/\(dir)/\(session).jsonl"
                if FileManager.default.fileExists(atPath: path) { return URL(fileURLWithPath: path) }
            }
            if config == nil { break }
        }
        return RemoteHost.mirroredTranscript(session)
    }

    /// A project's folder may be typed as "~/app" or "/Users/me/app/"; Finder and agents
    /// report "/Users/me/app".
    nonisolated static func samePath(_ directory: String?, _ path: String) -> Bool {
        func normalized(_ p: String) -> String { ((p as NSString).expandingTildeInPath as NSString).standardizingPath }
        return directory.map(normalized) == normalized(path)
    }

    /// The project on this Mac with this folder. One on another machine can have the same path.
    func localProject(at path: String) -> TabGroup? {
        groups.first { !$0.isRemote && Self.samePath($0.directory, path) }
    }

    /// The project for a conversation's folder, made if there is none.
    private func projectID(for folder: String, _ provider: SessionProvider) -> UUID {
        if let group = localProject(at: folder) { return group.id }
        var group = TabGroup(name: (folder as NSString).lastPathComponent, directory: folder)
        group.provider = provider; group.command = provider.command
        groups.append(group)
        return group.id
    }

    /// Opens an existing Claude conversation as a session in the project for its folder.
    func openClaudeSession(_ recent: RecentSession) {
        if let existing = allTabs.first(where: { $0.tab.claudeSessionID == recent.id && provider(of: $0.tab) == .claude }) {
            selectedTabID = existing.tab.id
            return
        }
        var tab = TabItem(name: ConversationTitle.short(recent.prompt) ?? "Session")
        tab.autoName = true
        tab.provider = .claude
        tab.command = "claude"
        tab.claudeSessionID = recent.id
        addSession(tab, to: projectID(for: recent.cwd, .claude))
        SessionNames.refresh(self, only: tab.id)
    }

    func openCodexSession(_ recent: CodexConversation) {
        if let existing = allTabs.first(where: { $0.tab.codexThreadID == recent.id && provider(of: $0.tab) == .codex }) {
            selectedTabID = existing.tab.id
            return
        }
        var tab = TabItem(name: recent.title, command: "codex")
        tab.provider = .codex; tab.codexThreadID = recent.id
        addSession(tab, to: projectID(for: recent.cwd, .codex))
    }
}
