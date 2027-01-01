import Foundation
import OmuxCore
import OmuxRemote

/// What one phone sees of omux and has done, for as long as it is here. The limits of a phone are
/// kept here and in `PhoneCards`, on the Mac: it can't reach a shell, and nothing it sends makes
/// an agent ask less.
@MainActor
final class PhoneBridge: PhoneVisit {
    private let link: RemoteLink
    private let store: Store
    private let phone: PairedPhone
    private let cards: PhoneCards
    private var sent: RemoteHome?
    private var chat: PhoneChat?
    private var ticker: Task<Void, Never>?
    /// Whether a folder is a Git repository, looked up once in a while.
    private var repositories: [String: (is: Bool, at: Date)] = [:]
    private lazy var agents = [SessionProvider.claude, .codex, .gemini].filter { ShellPath.find($0.command) != nil }

    /// Something on its way for longer isn't done: the phone gives up after 15 seconds.
    static let patience: TimeInterval = 12
    /// How far the phone's clock is behind this Mac's.
    private let behind: TimeInterval

    init(_ link: RemoteLink, store: Store, phone: PairedPhone, behind: TimeInterval = 0, cards: PhoneCards) {
        self.behind = behind
        self.link = link
        self.store = store
        self.phone = phone
        self.cards = cards
        HomeFeed.shared.catchUp(in: store)
        ticker = Task { [weak self] in
            var followed = Date()
            while !Task.isCancelled {
                guard let self else { return }
                if Date().timeIntervalSince(followed) > 2 { followed = Date(); HomeFeed.shared.follow(in: self.store) }
                self.tick()
                try? await Task.sleep(for: .milliseconds(280))
            }
        }
    }

    func leave() {
        ticker?.cancel()
        ticker = nil
        chat?.leave()
        chat = nil
    }

    /// Only what changed goes out, and only once the last of it did: on a slow way the steps
    /// between are left out, not queued.
    private func tick() {
        guard !link.isBusy else { return }
        let home = self.home()
        if home != sent { sent = home; link.send(.home(home)) }
        if let chat, !chat.tick(link) { link.send(.gone(chat.id)); chat.leave(); self.chat = nil }
    }

    // MARK: What it sees

    func home() -> RemoteHome {
        let archived = WorkspaceSettings.shared.layout.archived
        var home = RemoteHome(mac: PhoneServer.name, agents: agents.map { .init(id: $0.rawValue, name: $0.label) })
        for group in store.groups {
            var project = RemoteProject(id: group.id, name: Self.short(group.name), tile: ProjectIcons.tile(group.name), agent: (group.provider.isAgent ? group.provider : Self.playAgent).rawValue)
            project.host = group.isRemote ? group.host : nil
            project.canBranch = group.localFolder.map(isRepository) ?? false
            project.branches = project.canBranch && group.startsInWorktree
            project.unasked = group.skipPermissions || UserDefaults.standard.bool(forKey: Prefs.bypassPermissions)
            for tab in group.tabs where !archived.contains(tab.id) {
                guard let session = session(tab, in: group) else { continue }
                project.sessions.append(tab.id)
                home.sessions.append(session)
            }
            home.projects.append(project)
        }
        let listing = HomeFeed.shared.listing(in: store), known = Set(home.sessions.map(\.id))
        let ids = listing.ids.filter(known.contains)
        // What has waited longest comes first, and of the others what happened last.
        home.needs = ids.filter { listing.kinds[$0] == .needs }.reversed()
        home.working = ids.filter { listing.kinds[$0] == .working }.reversed()
        home.recent = ids.filter { ![.needs, .working].contains(listing.kinds[$0]) }.reversed()
        home.ways = PhoneServer.shared.ways
        return home
    }

    private func session(_ tab: TabItem, in group: TabGroup) -> RemoteSession? {
        let rt = store.runtime[tab.id] ?? TabRuntime(), provider = store.transcriptProvider(of: tab)
        let card = cards.card(tab, rt)
        // A shell has nothing to read here. What a program in it asks can be answered.
        guard provider.isAgent || card != nil else { return nil }
        let feed = HomeFeed.shared, glance = feed.glances[tab.id], mine = feed.sent[tab.id]
        let needs = rt.needsDecision || rt.awaitsPermission
        var session = RemoteSession(id: tab.id, project: group.id, name: Self.short(tab.name), agent: provider.rawValue,
                                    state: needs ? .needs : rt.shownState == .working ? .working : rt.shownState == .error ? .failed : rt.hasNews ? .fresh : .idle)
        let working = BackgroundAgents.shared.list(tab.id, provider).count { !$0.finished }
        if let line = SessionLine(rt, glance: glance, question: rt.needsDecision ? store.question(of: tab.id) : nil, agents: working,
                                  starting: mine?.underway == true && rt.shownState != .working) {
            (session.line, session.code) = (Self.short(line.text, 300), line.code.map { Self.short($0, 300) })
            (session.added, session.removed, session.step, session.steps) = (line.added, line.removed, line.step, line.steps)
        }
        session.said = glance?.said.map { Self.short($0, 300) }
        session.at = feed.date(of: tab.id)
        session.branch = tab.worktree?.branch
        session.talks = provider.isAgent
        session.card = card
        if let mine, mine.underway { session.sent = Self.short(mine.text, 2000) }
        if mine?.failed == true { session.problem = "It didn’t take your last message. That waits in the session’s message box on your Mac." }
        return session
    }

    private static func short(_ text: String, _ most: Int = 120) -> String { text.count > most ? text.prefix(most - 1) + "…" : text }

    private static var playAgent: SessionProvider { UserDefaults.standard.string(forKey: Prefs.playAgent) == "codex" ? .codex : .claude }

    private func isRepository(_ folder: String) -> Bool {
        if let known = repositories[folder], Date().timeIntervalSince(known.at) < 30 { return known.is }
        // It can be a folder of one.
        var at = URL(fileURLWithPath: folder).standardizedFileURL, found = false
        while !found, at.path != "/", at.path != NSHomeDirectory() {
            found = FileManager.default.fileExists(atPath: at.appendingPathComponent(".git").path)
            at.deleteLastPathComponent()
        }
        repositories[folder] = (found, Date())
        return found
    }

    // MARK: What it has done

    func heard(_ kind: RemoteLink.Kind, _ data: Data) {
        guard kind == .words, let message = RemoteCoding.read(FromPhone.self, data) else { return }
        switch message {
        case .look(let id):
            guard id != chat?.id else { return }
            chat?.leave()
            chat = id.flatMap { PhoneChat($0, in: store) }
            if let id, chat == nil { link.send(.gone(id)) }
            tick()
        case let .ask(number, request, at):
            guard Date().timeIntervalSince(at) - behind < Self.patience else {
                return link.send(.done(number, problem: "That came too late, so it wasn’t done.", session: nil))
            }
            Task { [weak self] in
                guard let self else { return }
                let (problem, session) = await self.carryOut(request)
                self.link.send(.done(number, problem: problem, session: session))
                self.tick()
            }
        }
    }

    func carryOut(_ request: RemoteRequest) async -> (problem: String?, session: UUID?) {
        switch request {
        case let .send(session, text): return (await send(text, to: session), nil)
        case let .start(project, text, agent, branch): return await start(project, text, agent: agent, branch: branch)
        case .stop(let session):
            guard store.runtime[session]?.exited == false else { return ("It isn’t running any more.", nil) }
            store.interruptTurn(session)
        case let .choose(session, card, choice, words): return (await cards.choose(choice, words: words, on: card, in: session), nil)
        case let .answer(session, card, replies): return (await cards.answer(replies, on: card, in: session), nil)
        case .seen(let session):
            // What it asks stays marked until it is answered.
            if store.runtime[session]?.shownState != .blocked { store.clearAttention(session) }
        case .leave:
            // Once it has its answer.
            Task { [phone] in try? await Task.sleep(for: .milliseconds(300)); PhoneServer.shared.remove(phone) }
        }
        return (nil, nil)
    }

    private func send(_ text: String, to id: UUID) async -> String? {
        guard let tab = store.tab(id) else { return "That session was closed on your Mac." }
        guard store.transcriptProvider(of: tab).isAgent else { return "That is a shell. It takes nothing from your phone." }
        let message: String
        switch PhoneWords.message(text) {
        case .success(let words): message = words
        case .failure(let problem): return problem.words
        }
        let live = store.runtime[id]?.exited == false && !store.agentIsGone(id)
        if live, store.inputDialogOpen(id) {
            guard store.runtime[id]?.provider == .claude else { return "\(tab.name) asks something first. Answer that, then send this." }
            HomeFeed.shared.sending(.init(text: message), to: id)
            PromptDelivery.shared.hold(.init(text: message, echoed: false), for: id, in: store)
            HomeFeed.shared.delivered(id, true)
            return nil
        }
        // An agent that has to start first takes a while. The phone sees how that goes by itself.
        return await withCheckedContinuation { done in
            var answered = false
            func answer(_ problem: String?) {
                guard !answered else { return }
                answered = true
                done.resume(returning: problem)
            }
            deliver(message, to: id) { answer($0 ? nil : "\(tab.name) didn’t take it. It waits in the session’s message box on your Mac.") }
            Task { try? await Task.sleep(for: .seconds(6)); answer(nil) }
        }
    }

    private func deliver(_ text: String, to id: UUID, done: @escaping @MainActor (Bool) -> Void) {
        HomeFeed.shared.sending(.init(text: text), to: id)
        store.deliver(text, to: id, select: false, patience: 900) { [store] sent in
            // It is never lost: what the agent didn't take waits in that session's own box.
            if !sent, store.tab(id) != nil, ComposeDrafts.text[id]?.contains(text) != true { ComposeDrafts.giveBack(text, to: id) }
            HomeFeed.shared.delivered(id, sent)
            done(sent)
        }
    }

    private func start(_ project: UUID, _ text: String, agent: String, branch: Bool) async -> (String?, UUID?) {
        guard let group = store.groups.first(where: { $0.id == project }) else { return ("That project was closed on your Mac.", nil) }
        guard let provider = SessionProvider(rawValue: agent), agents.contains(provider) else { return ("That agent isn’t installed on your Mac.", nil) }
        let message: String
        switch PhoneWords.message(text) {
        case .success(let words): message = words
        case .failure(let problem): return (problem.words, nil)
        }
        // The Mac would ask for the folder in a window nobody is there to see.
        guard store.askFolderIfMissing(project, choose: { _ in nil }) else { return ("\(group.name) has no folder yet. Choose one on your Mac.", nil) }
        var tab = TabItem(name: ConversationTitle.short(message) ?? group.nextName())
        tab.autoName = true
        if tab.resolvedProvider(in: group) != provider { (tab.provider, tab.command) = (provider, provider.command) }
        if branch, !group.isRemote, group.localFolder.map(isRepository) == true {
            if let problem = await store.addOnBranch(tab, to: group) { return ("It got no branch: " + problem, nil) }
        } else { store.addSession(tab, to: group.id, select: false) }
        deliver(message, to: tab.id) { _ in }
        return (nil, tab.id)
    }
}

/// The session a phone has open: its conversation as the page draws it, kept up to date. What the
/// Mac's own page follows with its view (see `TranscriptPanel`) is followed here with a clock.
@MainActor
final class PhoneChat {
    let id: UUID
    private let store: Store
    private let model: SessionTranscript
    private var version = -1
    private var envelope: String?
    private var turn = ChatEnvelope.Turn()
    private var state: TabRuntime.StatusState?
    /// Until when the turn's reply may still come, and until when the one read ahead stays.
    private var pending = Date.distantPast, lingers = Date.distantPast
    private var looked = Date.distantPast

    init?(_ id: UUID, in store: Store) {
        guard let tab = store.tab(id), store.transcriptProvider(of: tab).isAgent else { return nil }
        self.id = id
        self.store = store
        model = TranscriptModels.shared.model(for: tab, provider: store.transcriptProvider(of: tab), claudeFile: { [weak store] in store?.claudeTranscriptURL(for: id) },
                                              claudeFolder: { [weak store] in store?.claudeProjectFolderURL(for: id) }, codexThread: { [weak store] in store?.tab(id)?.codexThreadID })
        TranscriptModels.shared.show(model)
        if store.usesGemini(id), store.gemini[id] == nil { store.prepareGemini(id) }
        state = store.runtime[id]?.statusState
        if state == .working { turn.workingSince = store.runtime[id]?.workingSince ?? Date() }
    }

    func leave() { TranscriptModels.shared.hide(model) }

    /// Sends what changed. False when the session is gone.
    func tick(_ link: RemoteLink) -> Bool {
        guard let tab = store.tab(id) else { return false }
        let provider = store.transcriptProvider(of: tab), rt = store.runtime[id] ?? TabRuntime()
        guard provider.isAgent else { return false }
        model.switchTo(provider)
        // It is being read: nothing new any more.
        if rt.needsAttention, rt.shownState != .blocked { store.clearAttention(id) }
        follow(rt, provider)
        guard model.loaded else { return true }
        var shown = turn
        shown.live = turn.live.flatMap { ChatEnvelope.recorded(ClaudeHooks.shared.existing(id)?.live?.text ?? $0, in: model) ? nil : $0 }
        let now = ChatEnvelope(model, provider: provider, runtime: rt, turn: shown, branch: tab.worktree?.branch, agents: BackgroundAgents.shared.list(id, provider)).json
        let blocks = model.delta(since: version)
        guard blocks != nil || now != envelope else { return true }
        (version, envelope) = (model.version, now)
        link.send(.chat, RemoteCoding.chat(id, ChatEnvelope.page(blocks: blocks, session: id, now)))
        return true
    }

    private func follow(_ rt: TabRuntime, _ provider: SessionProvider) {
        let now = Date()
        if rt.statusState != state {
            if provider == .claude, state == .working, rt.statusState == .done, !ChatEnvelope.replyLanded(model) {
                // The turn is over a moment before the reply's record is there.
                read(final: true)
                turn.heldSince = turn.workingSince
                turn.replyPending = true
                pending = now.addingTimeInterval(2.5)
            } else if rt.statusState != .done { turn.replyPending = false }
            turn.workingSince = rt.statusState == .working ? turn.workingSince ?? rt.workingSince ?? now : nil
            if rt.statusState != .working { turn.retrying = nil; lingers = now.addingTimeInterval(6) }
            state = rt.statusState
        }
        if turn.replyPending, now > pending || ChatEnvelope.replyLanded(model) { turn.replyPending = false }
        guard state == .working else {
            if turn.live != nil, !turn.replyPending, now > lingers || ChatEnvelope.replyLanded(model) { turn.live = nil }
            return
        }
        read(final: false)
        guard now.timeIntervalSince(looked) > 0.7 else { return }
        looked = now
        turn.retrying = provider == .claude ? ClaudeScreen.retry(store.screenLines(id, count: 24)) : nil
        Task { [model] in await model.findFirstRecord() }
    }

    /// The reply as Claude Code writes it, ahead of its record.
    private func read(final: Bool) {
        guard model.provider == .claude, let hooks = ClaudeHooks.shared.existing(id) else { return }
        if let live = hooks.live {
            let recorded = ChatEnvelope.recorded(live.text, in: model)
            if live.ended, !final, !recorded { return }
            turn.live = recorded ? nil : TranscriptPanel.tail(live.text)
        } else if hooks.connected { turn.live = nil } else {
            turn.live = ClaudeScreen.reply(store.screenLines(id, count: 60)).flatMap { ChatEnvelope.recorded($0, in: model) ? nil : $0.count > 1500 ? "…" + $0.suffix(1500) : $0 }
        }
    }
}
