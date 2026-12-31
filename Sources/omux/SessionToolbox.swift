import AppKit
import OmuxCLIProtocol
import OmuxCore

/// The rules behind omux's own tools for agents, kept free of the Store so they can be tested.
enum SessionToolRules {
    /// A session starts at most this many others.
    static let mostSessions = 4
    static let mostPageText = 12_000

    /// A page an agent may open: one of this Mac's own servers, or an HTML file inside `roots`.
    /// The browser holds the user's sign-ins, so nothing on the web is opened or read for an agent.
    static func page(_ text: String, folder: String?, within roots: [String]) throws -> URL {
        let raw = text.trimmingCharacters(in: .whitespacesAndNewlines)
        if let url = local(raw.contains("://") ? raw : "http://" + raw), looksLikeAddress(raw) { return url }
        guard !raw.contains("://") || raw.lowercased().hasPrefix("file://") else {
            throw CLIUsageError("Only pages of this Mac (localhost) and HTML files of the project can be opened. For anything on the web, give the user the link.")
        }
        let path = raw.lowercased().hasPrefix("file://") ? URL(string: raw)?.path ?? "" : raw
        let url = try file(path, folder: folder, within: roots)
        guard Store.opensInBrowser(url) else { throw CLIUsageError("That file isn't a web page. Use show_file to show it to the user.") }
        return url
    }

    /// "localhost:3000" and "http://127.0.0.1/a", but not a file that is called localhost.html.
    private static func looksLikeAddress(_ raw: String) -> Bool {
        raw.contains("://") || raw.range(of: #"^(localhost|127\.0\.0\.1|\[::1\])([:/?#]|$)"#, options: [.regularExpression, .caseInsensitive]) != nil
    }

    private static func local(_ text: String) -> URL? {
        guard let url = URL(string: text), isLocal(url), !url.isFileURL else { return nil }
        return url
    }

    /// Whether an agent may see what the browser shows at `url`.
    static func isLocal(_ url: URL?) -> Bool {
        guard let url, let scheme = url.scheme?.lowercased() else { return false }
        guard ["http", "https"].contains(scheme), url.user == nil, url.password == nil, let host = url.host?.lowercased() else { return false }
        return ["localhost", "127.0.0.1", "::1", "[::1]"].contains(host) || host.hasSuffix(".localhost")
    }

    /// A page the agent may read: a local server's, or a file inside `roots`.
    static func readable(_ url: URL?, within roots: [String]) -> Bool {
        guard let url else { return false }
        return url.isFileURL ? CLIScope.allowed(directory: url.path, within: roots) : isLocal(url)
    }

    /// A regular file inside `roots`, links followed.
    static func file(_ path: String, folder: String?, within roots: [String]) throws -> URL {
        var full = (path as NSString).expandingTildeInPath
        if !full.hasPrefix("/") {
            guard let folder else { throw CLIUsageError("Give the file's full path.") }
            full = (folder as NSString).appendingPathComponent(full)
        }
        let url = URL(fileURLWithPath: full).standardizedFileURL.resolvingSymlinksInPath()
        guard !roots.isEmpty, CLIScope.allowed(directory: url.path, within: roots) else {
            throw CLIUsageError("Only files inside this project can be shown.")
        }
        guard (try? url.resourceValues(forKeys: [.isRegularFileKey]))?.isRegularFile == true else {
            throw CLIUsageError("There is no file at \(url.path).")
        }
        return url
    }

    /// Text for a notification or the notes: no control characters, lines kept.
    static func plain(_ text: String) -> String {
        text.replacingOccurrences(of: "\r\n", with: "\n").split(separator: "\n", omittingEmptySubsequences: false)
            .map { CheckLog.plain(String($0)) }.joined(separator: "\n").trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// A message from one agent to another says so: it isn't the user speaking.
    static func signed(_ prompt: String, from name: String) -> String {
        "From the session “\(CheckLog.plain(name).prefix(80))” in this project:\n\n\(prompt)"
    }

    /// The one of `items` an agent means, by ID or by name.
    static func resolve<T: Identifiable>(_ argument: Any?, in items: [T], name: (T) -> String) throws -> T where T.ID == UUID {
        guard let key = argument as? String else { throw CLIUsageError("Target required.") }
        let id = UUID(uuidString: key)
        let matches = items.filter { id != nil ? $0.id == id : name($0).caseInsensitiveCompare(key) == .orderedSame }
        if matches.count > 1 { throw CLIUsageError("Ambiguous name. Use the ID.") }
        guard let match = matches.first else { throw CLIUsageError("There is no such session. Use list_sessions.") }
        return match
    }

    /// A task in plain words: nothing an agent's message box takes as a command.
    static func validPrompt(_ text: String) -> Bool {
        // A terminal sees the leading scalar before any combining marks.
        let scalars = text.unicodeScalars
        guard let first = scalars.first(where: { !$0.properties.isWhitespace }),
              !"/!#>".unicodeScalars.contains(first) else { return false }
        return !scalars.contains {
            $0 != "\n" && (CharacterSet.controlCharacters.contains($0) || CharacterSet.newlines.contains($0))
        }
    }

    /// Whether a session that was given something to do is through with it. For a few seconds
    /// after a message the agent's last state is still the one from before.
    static func settled(_ state: String, sent: Date?, worked: Bool, now: Date = Date()) -> Bool {
        if ["blocked", "error", "stopped"].contains(state) { return true }
        guard state != "working" else { return false }
        guard let sent else { return true }
        return worked || now.timeIntervalSince(sent) > 8
    }
}

/// Does what an agent asks of omux through its `omux-tools` server. The server has already
/// checked that the request comes from the session's own agent; whether the project allows it
/// is looked up each time, so switching it off works at once.
@MainActor
final class SessionToolbox {
    typealias JSON = [String: Any]
    static let shared = SessionToolbox()

    /// What was last sent to a session through here, until the agent is seen working on it.
    private struct Delivery { var pending = true, failed = false, sent: Date?, worked = false }
    private var deliveries: [UUID: Delivery] = [:]
    private var notified: [UUID: Date] = [:]

    func receive(_ request: CLIRequest, from caller: UUID, reply: HeldReply) {
        let store = Store.shared
        let work = Task { @MainActor in
            do {
                let value = try await run(request, caller: caller, store: store)
                let data = try JSONSerialization.data(withJSONObject: value)
                guard data.count < 3 << 20 else { throw CLIUsageError("Too much to return.") }
                var response = CLIResponse(ok: true)
                response.result = String(decoding: data, as: UTF8.self)
                reply.send(response)
            } catch is CancellationError { reply.close() }
            catch let error as CLIUsageError { reply.send(.failure(error.message)) }
            catch { reply.send(.failure("omux couldn't do that.")) }
        }
        reply.onGone { work.cancel() }
    }

    func forget(_ id: UUID) { deliveries[id] = nil; notified[id] = nil }

    /// Called with each new state of a session, so a quick answer between two looks isn't missed.
    func noteWorking(_ id: UUID) {
        // An agent that is still starting up counts as working too; that isn't the message yet.
        if deliveries[id]?.pending == false { deliveries[id]?.worked = true }
    }

    private func run(_ request: CLIRequest, caller: UUID, store: Store) async throws -> JSON {
        guard let tool = SessionTool(rawValue: request.target ?? ""), let text = request.text, text.utf8.count < 256 * 1024,
              let args = try? JSONSerialization.jsonObject(with: Data(text.utf8)) as? JSON else { throw CLIUsageError("Invalid request.") }
        try tool.validate(args)
        guard let group = store.group(containing: caller), let tab = store.tab(caller),
              store.offersTools(in: group) else {
            throw CLIUsageError("omux's tools are switched off for this project. The user can turn them on in the project's settings, under Sessions.")
        }
        let folder = store.runtime[caller]?.cwd ?? store.directory(of: tab)
        let roots = [store.directory(of: tab), group.directory.map { ($0 as NSString).expandingTildeInPath }].compactMap { $0 }
        let string = { (key: String) in args[key] as? String ?? "" }

        switch tool {
        case .openPage:
            let url = try SessionToolRules.page(string("url"), folder: folder, within: roots)
            let browser = store.browser(for: caller)
            browser.collectErrors()
            if url.isFileURL {
                let root = roots.first { CLIScope.allowed(directory: url.path, within: [$0]) } ?? url.deletingLastPathComponent().path
                browser.load(file: url, within: URL(fileURLWithPath: root).resolvingSymlinksInPath())
            } else { browser.load(url.absoluteString) }
            let shown = show(.browser, for: caller, store: store)
            try await browser.settle()
            return try await page(browser, roots: roots).merging(shown) { $1 }
        case .checkPage:
            return try await page(store.browser(for: caller), roots: roots)
        case .screenshot:
            let browser = store.browser(for: caller)
            try allow(browser, roots: roots)
            guard let image = await browser.picture() else { throw CLIUsageError("Couldn't take the picture.") }
            // Taken after a wait: the page can have moved on meanwhile.
            try allow(browser, roots: roots)
            return ["image": image.base64EncodedString(), "url": browser.webView.url?.absoluteString ?? ""]
        case .showFile:
            let url = try SessionToolRules.file(string("path"), folder: folder, within: roots)
            guard watching(caller, store: store) else { return show(nil, for: caller, store: store) }
            store.preview(url.path)
            return ["shown": true]
        case .showChanges:
            return show(.changes, for: caller, store: store)
        case .notify:
            let body = String(SessionToolRules.plain(string("text")).prefix(240))
            guard !body.isEmpty else { throw CLIUsageError("Nothing to say.") }
            guard !(store.selectedTabID == caller && NSApp.isActive) else {
                return ["shown": false, "why": "The user is looking at this conversation. Say it in your reply."]
            }
            if let last = notified[caller], Date().timeIntervalSince(last) < 60 {
                throw CLIUsageError("A notification was sent less than a minute ago.")
            }
            notified[caller] = Date()
            store.requestAttention(caller)
            Notifier.shared.post(tabID: caller, title: tab.name, subtitle: group.name, body: body)
            return ["shown": true]
        case .readNotes:
            return try Self.notes(group)
        case .addNote:
            let note = SessionToolRules.plain(string("text"))
            guard !note.isEmpty else { throw CLIUsageError("Nothing to write.") }
            guard let page = await NotesDocument.readyPage(for: group), !page.changedOnDisk,
                  page.text.utf8.count + note.utf8.count < NotesDocument.most else {
                throw CLIUsageError("The notes can't be written right now.")
            }
            page.appendReply(note)
            guard page.savedOnDisk else { throw CLIUsageError(page.problem ?? "The notes couldn't be saved.") }
            return ["saved": true]
        case .sessions:
            return ["sessions": group.tabs.map { describe($0, caller: caller, store: store) }]
        case .start:
            try mayDelegate(caller, store: store)
            let children = (store.cliChildren[caller] ?? []).filter { store.tab($0) != nil }
            guard children.count < SessionToolRules.mostSessions else {
                throw CLIUsageError("This session has started \(children.count) others already. Use one of them, or ask the user to close one.")
            }
            let prompt = string("prompt")
            guard SessionToolRules.validPrompt(prompt) else { throw CLIUsageError("Give the session a task in plain words, not a command.") }
            // Never a shell: that is asked for with the `omux` command.
            let made = store.handleCLI(CLIRequest(from: caller.uuidString, command: "new", name: string("name"), provider: string("provider"))) { _ in false }
                ?? .failure("Only Claude Code and Codex sessions can be started.")
            guard made.ok, let id = made.session.flatMap({ UUID(uuidString: $0.id) }), let child = store.tab(id) else {
                throw CLIUsageError(made.error ?? "The session couldn't be started.")
            }
            deliver(prompt, to: id, from: tab, store: store)
            return describe(child, caller: caller, store: store)
        case .message:
            try mayDelegate(caller, store: store)
            let target = try other(args["session"], caller: caller, group: group)
            guard store.cliChildren[caller]?.contains(target.id) == true else {
                throw CLIUsageError("You can only write to sessions you started. Tell the user what \(target.name) should know.")
            }
            guard deliveries[target.id]?.pending != true else { throw CLIUsageError("The last message is still on its way.") }
            guard !store.inputDialogOpen(target.id) else { throw CLIUsageError("\(target.name) is waiting for the user's answer.") }
            guard SessionToolRules.validPrompt(string("prompt")) else { throw CLIUsageError("Write in plain words, not a command.") }
            deliver(string("prompt"), to: target.id, from: tab, store: store)
            return ["sent": true, "session": target.id.uuidString]
        case .read:
            let target = try other(args["session"], caller: caller, group: group)
            return try await conversation(target, store: store, limit: args["limit"] as? Int ?? 10)
        case .wait:
            let target = try other(args["session"], caller: caller, group: group)
            return try await wait(target, seconds: args["timeout"] as? Int ?? 30, store: store)
        }
    }

    // MARK: Showing

    /// Whether the session is the one on the user's screen. Nothing is brought in front of them
    /// from a session they aren't looking at.
    private func watching(_ id: UUID, store: Store) -> Bool {
        store.selectedTabID == id
    }

    private func show(_ tab: PanelTab?, for id: UUID, store: Store) -> JSON {
        guard watching(id, store: store) else {
            store.requestAttention(id)
            return ["shown": false, "why": "The user is looking at something else in omux. Mention it in your reply."]
        }
        if let tab { store.showPanel(tab) }
        return ["shown": true]
    }

    private func allow(_ browser: BrowserSession, roots: [String]) throws {
        guard browser.webView.url != nil else { throw CLIUsageError("No page is open. Use open_page first.") }
        guard SessionToolRules.readable(browser.webView.url, within: roots) else {
            throw CLIUsageError("The browser is on a page of the web, which isn't shared with agents. Use open_page for a local one.")
        }
    }

    private func page(_ browser: BrowserSession, roots: [String]) async throws -> JSON {
        if let error = browser.error { return ["loaded": false, "error": error, "url": browser.address] }
        try allow(browser, roots: roots)
        var result = await browser.contents(limit: SessionToolRules.mostPageText)
        // The text was read a moment later than the address was checked.
        try allow(browser, roots: roots)
        result["loaded"] = !browser.webView.isLoading
        result["url"] = browser.webView.url?.absoluteString ?? ""
        return result
    }

    // MARK: Other sessions

    private func mayDelegate(_ caller: UUID, store: Store) throws {
        guard !store.cliChildren.values.contains(where: { $0.contains(caller) }) else {
            throw CLIUsageError("This session was started by another one, so it does its own work.")
        }
    }

    private func other(_ target: Any?, caller: UUID, group: TabGroup) throws -> TabItem {
        let found = try SessionToolRules.resolve(target, in: group.tabs, name: \.name)
        guard found.id != caller else { throw CLIUsageError("That is this session.") }
        return found
    }

    private func describe(_ tab: TabItem, caller: UUID, store: Store) -> JSON {
        var value: JSON = ["id": tab.id.uuidString, "name": tab.name, "agent": store.provider(of: tab).rawValue, "state": state(tab.id, store: store)]
        if tab.id == caller { value["you"] = true }
        if store.cliChildren[caller]?.contains(tab.id) == true { value["startedByYou"] = true }
        return value
    }

    private func state(_ id: UUID, store: Store) -> String {
        if deliveries[id]?.pending == true { return "starting" }
        guard let runtime = store.runtime[id], !runtime.exited, store.terminal(ifRunning: id) != nil else { return "stopped" }
        return runtime.shownState?.rawValue ?? "idle"
    }

    private func deliver(_ prompt: String, to id: UUID, from tab: TabItem, store: Store) {
        deliveries[id] = Delivery()
        store.deliver(SessionToolRules.signed(prompt, from: tab.name), to: id, select: false) { [weak self] sent in
            guard self?.deliveries[id] != nil else { return }
            self?.deliveries[id]?.pending = false
            self?.deliveries[id]?.failed = !sent
            self?.deliveries[id]?.sent = Date()
        }
    }

    private func wait(_ tab: TabItem, seconds: Int, store: Store) async throws -> JSON {
        let deadline = Date().addingTimeInterval(TimeInterval(seconds))
        while true {
            guard store.tab(tab.id) != nil else { throw CLIUsageError("\(tab.name) was closed.") }
            let delivery = deliveries[tab.id], now = state(tab.id, store: store)
            if delivery?.failed == true {
                throw CLIUsageError("The message didn't reach \(tab.name). It is in its message box for the user to send.")
            }
            if now == "working" { noteWorking(tab.id) }
            if now != "starting", SessionToolRules.settled(now, sent: delivery?.sent, worked: delivery?.worked ?? false) {
                var result = try await conversation(tab, store: store, limit: 1)
                result["state"] = now
                if now == "blocked" { result["note"] = "It is waiting for the user, who has to answer it in omux." }
                return result
            }
            guard Date() < deadline else { return ["state": now, "note": "Still at it. Call wait_for_session again."] }
            try await Task.sleep(for: .milliseconds(400))
        }
    }

    private func conversation(_ tab: TabItem, store: Store, limit: Int) async throws -> JSON {
        let id = tab.id, provider = store.provider(of: tab)
        guard provider.isAgent else { throw CLIUsageError("Only agent conversations are readable.") }
        let models = TranscriptModels.shared
        let model = models.model(for: tab, provider: provider,
            claudeFile: { [weak store] in store?.claudeTranscriptURL(for: id) },
            claudeFolder: { [weak store] in store?.claudeProjectFolderURL(for: id) },
            codexThread: { [weak store] in store?.tab(id)?.codexThreadID })
        // One that isn't on screen stopped following its file. It is read again for this, and
        // what came since is there a moment later.
        let behind = provider != .gemini && model.pausedAt != nil
        models.show(model)
        defer { models.hide(model) }
        if behind { try await Task.sleep(for: .milliseconds(200)) }
        for _ in 0..<20 where !model.loaded { try await Task.sleep(for: .milliseconds(200)) }
        return ["session": id.uuidString, "loading": !model.loaded, "messages": Self.messages(model.blocks, limit: limit, text: model.fullText)]
    }

    static func messages(_ blocks: [ChatBlock], limit: Int, text: (ChatBlock) -> String = \.text) -> [JSON] {
        let recent = blocks.reversed().lazy.filter { ($0.kind == .user || $0.kind == .assistant) && $0.pending == nil }.prefix(limit)
        return recent.reversed().map {
            let said = text($0).utf8
            return ["role": $0.kind.rawValue, "text": String(decoding: said.prefix(8192), as: UTF8.self), "truncated": said.count > 8192]
        }
    }

    static func notes(_ group: TabGroup) throws -> JSON {
        let path = ProjectNotes.place(for: group).url
        let fd = Darwin.open(path.path, O_RDONLY | O_NOFOLLOW | O_NONBLOCK | O_CLOEXEC)
        guard fd >= 0 else {
            if errno == ENOENT { return ["exists": false] }
            throw CLIUsageError("Notes unavailable.")
        }
        let file = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
        defer { try? file.close() }
        var metadata = stat()
        guard fstat(fd, &metadata) == 0, (metadata.st_mode & S_IFMT) == S_IFREG, metadata.st_nlink == 1 else {
            throw CLIUsageError("Only regular project notes are readable.")
        }
        let data = try file.read(upToCount: 65537) ?? Data()
        return ["exists": true, "text": String(decoding: data.prefix(65536), as: UTF8.self), "truncated": data.count > 65536]
    }
}

extension Store {
    /// Whether the project's agents get omux's own tools. Off until the user switches it on.
    func offersTools(in group: TabGroup) -> Bool {
        group.agentTools && !group.isRemote && Self.cliEnabled
    }
}
