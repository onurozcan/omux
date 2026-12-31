import AppKit

/// The panel on the right: files, changes, agents and the browser.
extension Store {
    /// Looks through the selected session's scrollback and answers for the local servers it named.
    /// An agent that draws on a screen of its own leaves nothing in the scrollback.
    func scanMentionedServers() {
        guard let id = selectedTabID, let view = terminals[id] else { mentions = nil; serverScan = nil; return }
        // Copying the whole scrollback is the dear part, so skip it while the screen has had no
        // new output since the last look at this session.
        let output = view.outputGeneration, chat = TranscriptModels.shared.existing(id)
        if let last = serverScan, last == (id, output, chat?.version ?? 0) { return }
        serverScan = (id, output, chat?.version ?? 0)
        let text = view.scrollbackText(), answers = (chat?.blocks ?? []).filter { $0.kind == .assistant }.map(\.text)
        Task { [weak self] in
            let urls = await Task.detached { TermView.mentionedLocalURLs(in: ([text] + answers).joined(separator: "\n")) }.value
            // The session may have been left while its output was read.
            guard let self, self.selectedTabID == id else { return }
            if self.mentions?.tab != id || self.mentionedURLs != urls { self.mentions = (id, urls) }
        }
    }

    /// Shows the right panel on the given tab.
    func showPanel(_ tab: PanelTab) {
        let inspector = SessionInspector.shared
        if tab == .changes { inspector.turn = nil }
        inspector.show(tab)
        showPanel()
    }

    /// Shows the right panel. In a window with no room for it the session list closes, which
    /// makes the room: asked for by name, the panel is not left out of sight.
    func showPanel() {
        // It belongs to a session.
        HomeState.shared.close(in: self)
        SessionInspector.shared.show()
        if !panelFits { UserDefaults.standard.set(false, forKey: Prefs.showSidebar) }
    }

    /// The header's button and ⌥⌘F: closes the panel when it is on screen, shows it otherwise.
    /// Switched on but left out of a narrow window counts as not shown.
    func togglePanel() {
        if HomeState.shared.shown { HomeState.shared.toggleSide(); return }
        let inspector = SessionInspector.shared
        let open = inspector.layout.shown(transcript: promptTarget != nil, terminalDefault: UserDefaults.standard.bool(forKey: Prefs.showFiles))
        if open, panelFits { inspector.hide() } else { showPanel() }
    }

    private func selectAgentSession(_ tabID: UUID) -> Bool {
        guard let group = group(containing: tabID) else { return false }
        openGeminiAgent = nil
        if selectedTabID != tabID { selectedTabID = tabID }
        RailState.shared.noteSelection(in: self)
        SessionInspector.shared.select(group.id)
        return true
    }

    /// Shows a session with what it changed.
    func review(_ tabID: UUID) {
        guard selectAgentSession(tabID) else { return }
        showPanel(.changes)
    }

    func openAgentTranscript(_ agent: SubAgent, in tabID: UUID) {
        guard selectAgentSession(tabID) else { return }
        openCodexAgent = nil
        openAgent = AgentRef(tabID: tabID, agent: agent)
        showPanel(.agents)
    }

    /// All agents of a session, for a workflow of them.
    func openAgentList(in tabID: UUID) {
        guard selectAgentSession(tabID) else { return }
        openAgent = nil
        showPanel(.agents)
    }

    func openAgentTranscript(_ agent: BackgroundAgent, in tabID: UUID) {
        switch agent {
        case .claude(let child): openAgentTranscript(child, in: tabID)
        case .codex(let child): openAgentTranscript(child, in: tabID)
        case .gemini(let child):
            guard selectAgentSession(tabID) else { return }
            openAgent = nil
            openCodexAgent = nil
            openGeminiAgent = (tabID, child.id)
            showPanel(.agents)
        }
    }

    func openAgentTranscript(_ agent: CodexAgent, in tabID: UUID) {
        guard selectAgentSession(tabID) else { return }
        openAgent = nil
        openCodexAgent = CodexAgentRef(tabID: tabID, agent: agent)
        showPanel(.agents)
    }

    /// Shows a file in the right panel: a web page in the Browser tab, anything else in Files, at
    /// `line` if one was named.
    func preview(_ path: String, line: Int = 0) {
        let url = URL(fileURLWithPath: path)
        FileDocument.name(line, in: url.path)
        if Self.opensInBrowser(url) { showInBrowser(url) } else { previewRequest = path }
    }

    /// Pages belong in the browser, rendered, not in the editor as markup.
    nonisolated static func opensInBrowser(_ url: URL) -> Bool {
        ["html", "htm", "xhtml"].contains(url.pathExtension.lowercased())
    }

    /// Opens a local page in the selected session's browser. The project folder is readable to
    /// it, so the page's own stylesheets, scripts and images load; a page outside the project
    /// gets its own folder.
    func showInBrowser(_ url: URL) {
        guard let id = selectedTabID else { return }
        var folder = url.deletingLastPathComponent()
        if let dir = group(containing: id)?.directory.map({ URL(fileURLWithPath: $0) }),
           url.standardizedFileURL.path.hasPrefix(dir.standardizedFileURL.path + "/") {
            folder = dir
        }
        browser(for: id).load(file: url, within: folder)
        showPanel(.browser)
    }

    /// Opens a link from a session, clicked in its terminal or its transcript. A web address
    /// shows in that session's own browser, beside the conversation it came from; the Browser
    /// tab has a button to take the page to the default browser. Anything else, such as a
    /// mail address, is the system's to open, and so is every link when Settings says so.
    func openLink(_ url: URL, in id: UUID?) {
        guard UserDefaults.standard.string(forKey: Prefs.openLinksIn) != "system",
              let id = id ?? selectedTabID, TermView.webURL(from: url.absoluteString) != nil else {
            NSWorkspace.shared.open(url)
            return
        }
        browser(for: id).load(url.absoluteString)
        // The panel shows the selected session's browser: bring the link's session forward.
        if selectedTabID != id { selectedTabID = id }
        showPanel(.browser)
    }

    func browser(for id: UUID) -> BrowserSession {
        if let browser = browsers[id] { return browser }
        let browser = BrowserSession(tabID: id)
        browsers[id] = browser
        return browser
    }
}
