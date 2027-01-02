import AppKit
import OmuxCore

/// What a session's terminal and agent report, and telling the user about it.
extension Store {
    /// Re-checks, off the main thread, whether the shell has a child process (claude, a build, …).
    func refreshBusy(_ id: UUID) {
        guard let view = localShell(id) else { return }
        guard busyLooks.insert(id).inserted else { busyLooksAgain.insert(id); return }
        let pid = view.process.shellPid, connected = runtime[id]?.agentConnectedAt
        Task { [weak self, weak view] in
            let busy = await ProcessTree.look { ProcessTree.hasChild(pid) }
            guard let self else { return }
            self.busyLooks.remove(id)
            var again = self.busyLooksAgain.remove(id) != nil
            if let view, self.localShell(id) === view {
                // Restarted or connected anew while it was looked at: the answer is about the past.
                if view.process.shellPid == pid, self.runtime[id]?.agentConnectedAt == connected { self.setBusy(busy, id) }
                else { again = true }
            }
            if again { self.refreshBusy(id) }
        }
    }

    /// The same, answered before it returns: for what types into the shell depending on it.
    func refreshBusyNow(_ id: UUID) {
        guard let view = localShell(id) else { return }
        setBusy(ProcessTree.hasChild(view.process.shellPid), id)
    }

    /// The session's terminal while its shell runs as a process on this Mac.
    private func localShell(_ id: UUID) -> TermView? {
        if usesGemini(id) { return nil }
        guard let view = terminals[id], !(runtime[id]?.exited ?? true) else { return nil }
        // A remote session's shell isn't a process here: its agent says so itself when it runs.
        if group(containing: id)?.isRemote == true {
            update(id) { $0.busy = $0.statusState != nil }
            return nil
        }
        return view
    }

    private func setBusy(_ busy: Bool, _ id: UUID) {
        if runtime[id]?.provider == .codex {
            guard codexStarts[id] == nil else { return }
            // Just connected: the shell hasn't spawned the TUI yet.
            if !busy, let since = runtime[id]?.agentConnectedAt, Date().timeIntervalSince(since) < 4 { return }
            if !busy {
                update(id) { $0.agentConnected = false; $0.busy = false; $0.tuiReady = false }
                // Codex updates itself on launch when a new version is out, then quits with
                // "Please restart Codex." Do that once, so the session doesn't sit in a shell.
                if Self.asksForRestart(screenLines(id, count: 8)), !codexRelaunched.contains(id) {
                    codexRelaunched.insert(id)
                    // In the background: the session the user is in keeps the window.
                    launch(id)
                }
            }
            return
        }
        if !busy, agentIsGone(id) { PromptDelivery.shared.agentLeft(id, in: self) }
        update(id) { $0.busy = busy }
    }

    /// A terminal title without the spinner the agents animate in front of it.
    nonisolated static func cleanTitle(_ title: String) -> String {
        let spinners: Set<Character> = ["✢", "✳", "✶", "✻", "✽", "·", "⏺", "◐", "◓", "◑", "◒", "⋮"]
        return String(title.drop { character in
            character == " " || spinners.contains(character)
                || character.unicodeScalars.first.map { (0x2800...0x28FF).contains($0.value) } == true
        })
    }

    /// A prompt in the foreground shell is different from a background job
    /// being present somewhere in the process tree.
    func terminalAtShell(_ id: UUID) -> Bool {
        guard let view = terminal(ifRunning: id), view.process.shellPid > 0,
              group(containing: id)?.isRemote == false else { return false }
        return tcgetpgrp(view.process.childfd) == view.process.shellPid
    }

    /// Whether what is typed into the session's terminal now goes to its agent: that is in front there,
    /// not a shell or something else that was started since. On another machine nobody can tell.
    func agentIsInFront(_ id: UUID) -> Bool {
        guard let view = terminal(ifRunning: id), group(containing: id)?.isRemote == false else { return false }
        let shell = view.process.shellPid, front = tcgetpgrp(view.process.childfd)
        return shell > 0 && front > 0 && front != shell && ProcessTree.isAgent(front, under: shell)
    }

    /// Whether an agent runs under the session's shell: `claude` or `codex` themselves, or the
    /// node that runs them. Not the helpers a login shell spawns while it starts up.
    func shellRunsAgent(_ id: UUID) -> Bool {
        guard let view = terminals[id], !(runtime[id]?.exited ?? true) else { return false }
        return ProcessTree.runsAgent(under: view.process.shellPid)
    }

    /// The same, looked up off the main thread: for waiting on an agent to come up.
    func findShellAgent(_ id: UUID) async -> Bool {
        guard let view = terminals[id], !(runtime[id]?.exited ?? true) else { return false }
        let pid = view.process.shellPid
        return await ProcessTree.look { ProcessTree.runsAgent(under: pid) }
    }

    nonisolated static func isAgentProcess(_ name: String) -> Bool {
        ["claude", "codex", "node", "bun"].contains(name)
    }

    func handle(_ event: TermEvent, for id: UUID) {
        switch event {
        case .setupFinished(let token, let success):
            guard pendingCommands[id] == token, usesGemini(id) else { return }
            pendingCommands[id] = nil
            guard success else {
                applyStatus(.error, kind: "setup", message: "Worktree setup failed. Check the terminal before restarting Gemini.", children: [], for: id)
                return
            }
            applyStatus(.idle, kind: nil, message: nil, children: [], for: id)
            if selectedTabID == id { prepareGemini(id) }
        case .bell:
            if !isWatching(id) { update(id) { $0.needsAttention = true } }
        case .title(let raw):
            // Claude Code and Codex spin a glyph in the title while they work, ten times a
            // second: not a change, and not worth a redraw of the window each time.
            let title = Self.cleanTitle(raw)
            guard runtime[id]?.title != title else { return }
            refreshBusy(id)
            // Claude Code rewrites the title as its state changes; treat that as activity.
            update(id) {
                if !isWatching(id) { $0.hasActivity = true }
                $0.lastActivity = Date()
                $0.title = title
            }
            if runtime[id]?.provider == .claude, tab(id)?.autoName == true,
               let name = TabItem.name(fromTitle: title), tab(id)?.name != name {
                updateTab(id) { $0.name = name }
            }
        case .directory(let dir):
            update(id) { $0.cwd = dir }
            // The shell is at its prompt again: whatever ran in it is gone.
            refreshBusy(id)
        case .exited:
            if usesGemini(id) { closeAgent(id) }
            PromptDelivery.shared.agentLeft(id, in: self)
            ClaudeHooks.shared.reset(id)
            update(id) { $0.exited = true; $0.statusState = nil; $0.statusKind = nil; $0.statusChildren = []; $0.busy = false }
        case .openPath(let path, let line):
            preview(path, line: line)
        case .openLink(let url):
            openLink(url, in: id)
        case .status(let state, let kind, let message, let children):
            if usesGemini(id) { return }
            // Codex also emits terminal OSC status. Its protocol is authoritative, particularly
            // for approval IDs; mixing both can revive stale buttons. Its first idle does say
            // that the TUI has drawn its prompt and takes input.
            if runtime[id]?.provider == .codex {
                if state == .idle, runtime[id]?.tuiReady == false { update(id) { $0.tuiReady = true } }
                if state == .idle { codexRelaunched.remove(id) }
                return
            }
            applyStatus(state, kind: kind, message: message, children: children, for: id)
        case .notification(let title, let body):
            guard !isWatching(id) else { return }
            update(id) { $0.needsAttention = true }
            if UserDefaults.standard.object(forKey: Prefs.notifyPrograms) as? Bool ?? true {
                notify(id, subtitle: title, body: body)
            }
        }
    }

    /// Whether a status change is the agent starting a turn: from nothing, as it comes up, or
    /// into working from any other state, as after a prompt or an answered permission.
    nonisolated static func startsTurn(from previous: TabRuntime.StatusState?, to state: TabRuntime.StatusState?) -> Bool {
        guard let state else { return false }
        if previous == nil { return true }
        return state == .working && previous != .working
    }

    func applyStatus(_ state: TabRuntime.StatusState?, kind: String?, message: String?, children: [TabRuntime.StatusChild], for id: UUID) {
        let previous = runtime[id]?.statusState, shown = runtime[id]?.shownState
        // Claude Code calls it working while a command the turn left behind runs, and says so in the
        // message. That can be a server: the turn is over. Later turns end as done, whatever runs on.
        if state == .working && Self.onlyWaits(message) || state == .done && previous == .working && kind != TabRuntime.background,
           runtime[id]?.provider == .claude, let left = ClaudeHooks.shared.existing(id)?.background {
            return applyStatus(.done, kind: TabRuntime.background, message: left, children: children, for: id)
        }
        // Claude Code only says that there is one; its screen says which.
        let message = message == "dialog open" ? ClaudeScreen.dialog(screenLines(id, count: ClaudeScreen.dialogLines))?.title ?? Self.unread : message
        if state == .blocked { ClaudeHooks.shared.existing(id)?.asks(message) }
        // Not only from "blocked": in auto mode Claude Code can wait for an answer and call it working.
        if state != previous, state != .blocked { ClaudeHooks.shared.existing(id)?.goneOn() }
        if previous == .blocked, state != .blocked { TranscriptModels.shared.clearAnswer(id) }
        // The end of a turn too: a form that another hook answered never blocked the session.
        if state != previous, previous == .blocked || state == .done {
            ClaudeHooks.shared.settle(id) { [weak self] in self?.runtime[id]?.statusState == .blocked }
        }
        if state == .idle, previous == .working || previous == .blocked { ClaudeHooks.shared.existing(id)?.stopped() }
        if state != nil {
            let resumed = resuming.remove(id) != nil && previous == nil && state != .working
            if !resumed { touchProject(of: id, activated: Self.startsTurn(from: previous, to: state), agentWasUp: previous != nil) }
        }
        // Subagent rows follow the session's turns: a child listed or a turn ended is worth a look.
        if previous != state || (runtime[id]?.statusChildren ?? []) != children { AgentMonitor.shared.schedulePoll() }
        update(id) {
            if $0.statusState != state || $0.statusDetail != message { $0.lastActivity = Date() }
            $0.statusKind = $0.reportedKind(kind, for: state)
            $0.statusState = state; $0.statusDetail = message; $0.statusChildren = children
            $0.attend(from: shown, watched: isWatching(id, asks: $0.shownState == .blocked))
        }
        if message == Self.unread { nameQuestion(id) }
        if state != previous {
            if state == .working { SessionToolbox.shared.noteWorking(id) }
            else if previous == .working { SessionNames.refresh(self, only: id) }
        }
        notifyStatusChange(id, from: shown)
    }

    /// Claude Code asks omux itself, or nothing any more. That counts at once and whatever its
    /// terminal reports: a background agent waits without a word there.
    func applyAsk(_ asks: TabRuntime.Ask?, for id: UUID) {
        // Its hooks can outlast a closed session by a moment.
        guard let before = runtime[id], before.asks != asks else { return }
        update(id) {
            $0.asks = asks; $0.lastActivity = Date()
            $0.attend(from: before.shownState, watched: isWatching(id, asks: $0.shownState == .blocked))
        }
        notifyStatusChange(id, from: before.shownState)
    }

    /// What a session wants from omux itself, or nothing any more. It counts whatever its agent reports.
    func applyWants(_ wants: TabRuntime.Ask?, for id: UUID) {
        guard let before = runtime[id], before.wants != wants else { return }
        update(id) {
            $0.wants = wants; $0.lastActivity = Date()
            $0.attend(from: before.shownState, watched: isWatching(id, asks: $0.shownState == .blocked))
        }
        notifyStatusChange(id, from: before.shownState)
    }

    /// The state comes from the terminal and what runs in the background from a hook, in either order.
    func backgroundChanged(_ id: UUID) {
        guard let rt = runtime[id] else { return }
        if let left = ClaudeHooks.shared.existing(id)?.background {
            guard rt.statusState == .done || rt.statusState == .working && Self.onlyWaits(rt.statusDetail) else { return }
            applyStatus(.done, kind: TabRuntime.background, message: left, children: rt.statusChildren, for: id)
        } else if rt.statusKind == TabRuntime.background {
            applyStatus(.working, kind: nil, message: nil, children: rt.statusChildren, for: id)
        }
    }

    /// "1 shell still running": Claude Code has nothing left to do but wait. Its other messages are about
    /// its work, also with a server running, as on a message that had waited. The words for a command
    /// can end like this one, but don't begin with a number.
    nonisolated static func onlyWaits(_ message: String?) -> Bool {
        message?.range(of: #"^\d+ .*still running$"#, options: .regularExpression) != nil
    }

    private static let unread = "a question"

    /// Claude Code can say it asks before it has drawn what.
    private func nameQuestion(_ id: UUID) {
        Task { @MainActor [weak self] in
            for _ in 0..<25 {
                try? await Task.sleep(for: .milliseconds(40))
                guard let self, let now = self.runtime[id], now.statusState == .blocked, now.statusDetail == Self.unread else { return }
                guard let title = ClaudeScreen.dialog(self.screenLines(id, count: ClaudeScreen.dialogLines))?.title else { continue }
                self.update(id) { $0.statusDetail = title }
                return
            }
        }
    }

    /// Notifies when a session you aren't looking at starts waiting on you, fails or finishes.
    /// Only on a change of state, so a session that stays blocked notifies once.
    private func notifyStatusChange(_ id: UUID, from before: TabRuntime.StatusState?) {
        guard let rt = runtime[id], rt.shownState != before else { return }
        if before == .blocked { Notifier.shared.clear(tabID: id) }
        guard let state = rt.shownState, !isWatching(id, asks: state == .blocked), !HomeState.shared.watched || !HomeFeed.shared.lists(id, in: self) else { return }
        let enabled: Bool
        switch state {
        case .blocked, .error: enabled = UserDefaults.standard.object(forKey: Prefs.notifyNeedsYou) as? Bool ?? true
        case .done: enabled = UserDefaults.standard.bool(forKey: Prefs.notifyDone)
        case .idle, .working: enabled = false
        }
        guard enabled else { return }
        Task { @MainActor [weak self] in
            // What it asks, or what it did, is known a moment after the state.
            for _ in 0..<10 {
                guard let self, let now = self.runtime[id], now.shownState == state else { return }
                if state == .error || state == .blocked && self.asks(id) != nil { break }
                try? await Task.sleep(for: .milliseconds(100))
            }
            guard let self, let now = self.runtime[id], now.shownState == state, !self.isWatching(id, asks: state == .blocked) else { return }
            let question = self.asks(id)
            var line = SessionLine(now, glance: HomeFeed.shared.glances[id], question: self.question(of: id))
            // The whole command, where the session's state names only its start.
            if case .permission(let request) = question { line?.text = request.wish.words; line?.code = request.wish.code }
            guard let words = line?.words ?? now.statusLine(showFolder: false) else { return }
            self.notify(id, body: words, question: question)
        }
    }

    /// What a session asks now, as far as that is known.
    func asks(_ id: UUID) -> Notifier.Question? {
        if let request = permissionRequest(id) { return .permission(request) }
        guard let rt = runtime[id], rt.needsDecision, !rt.awaitsPermission else { return nil }
        if rt.provider == .codex { return CodexManager.shared.question(for: id).map { .choices($0) } }
        return ClaudeHooks.shared.existing(id)?.questions.map { .choices($0) }
    }

    /// The permission a session waits for.
    func permissionRequest(_ id: UUID) -> PermissionRequest? {
        guard let rt = runtime[id], !rt.exited, rt.awaitsPermission else { return nil }
        if let shell = ShellGate.shared.request(from: id) { return .shell(shell) }
        switch rt.provider {
        case .gemini: return gemini[id]?.approvals.first.map { .gemini($0) }
        case .codex: return CodexManager.shared.approval(for: id).map { .codex($0) } ?? screenPermission(id)
        case .claude: return ClaudeHooks.shared.existing(id)?.request.map { .claudeCode($0) } ?? screenPermission(id)
        default: return nil
        }
    }

    /// Answers a session's only question with one of its choices.
    func answer(_ input: AgentQuestions, with choice: Int, for prompt: AgentQuestions.Prompt, in id: UUID) -> Bool {
        if let codex = input as? CodexInput {
            guard CodexManager.shared.question(for: id) === codex else { return false }
            input.select(choice, for: prompt)
            Task { await CodexManager.shared.submit(codex, tabID: id) }
            return true
        }
        guard let claude = input as? ClaudeInput, let link = ClaudeHooks.shared.existing(id), link.questions === claude else { return false }
        input.select(choice, for: prompt)
        guard let answers = claude.result else { return false }
        return link.answer(claude.request, .allow(permissions: nil, answers: answers))
    }

    /// The session's name as the title, its project (or the program's own title) under it.
    private func notify(_ id: UUID, subtitle: String? = nil, body: String, question: Notifier.Question? = nil) {
        guard let tab = tab(id) else { return }
        Notifier.shared.post(tabID: id, title: tab.name, subtitle: subtitle ?? group(containing: id)?.name, body: body, question: question)
    }

    /// Brings omux forward on a session, e.g. from a click on its notification.
    func reveal(_ id: UUID) {
        MenuBar.shared.close()
        guard tab(id) != nil else { return }
        AppDelegate.openWindow?(id: "main")
        NSApp.activate()
        selectedTabID = id
    }

    /// Whether the user has the session before them, in the split too. Something it asks is only
    /// sure to be noticed in the session they work in.
    func isWatching(_ id: UUID, asks: Bool = false) -> Bool {
        (asks ? selectedTabID == id : shownIDs.contains(id)) && NSApp.isActive && NSApp.keyWindow != nil
    }

    /// Flags a session for something that happened outside its terminal, like its pull
    /// request's checks failing.
    func requestAttention(_ id: UUID) {
        // A late result for a closed tab would leave a badge nothing can clear.
        guard tab(id) != nil else { return }
        if !isWatching(id) { update(id) { $0.needsAttention = true } }
    }

    /// The user has the selected session before them, and the panes beside it. What one of those
    /// asks stays marked until it is answered.
    func sawPanes() {
        for id in shownIDs where id == selectedTabID || runtime[id]?.shownState != .blocked { clearAttention(id) }
    }

    func clearAttention(_ id: UUID) {
        update(id) { $0.hasActivity = false; $0.needsAttention = false }
        Notifier.shared.clear(tabID: id)
    }
}
