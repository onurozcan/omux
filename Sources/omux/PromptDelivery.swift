import OmuxCore
import SwiftUI

/// Messages for an agent that can't take them yet: it is still coming up, or it has something
/// open that a Return would answer. They wait here and not in the view of the conversation, so
/// they go out in the order they were written whatever is on screen, and one that can't go comes
/// back to the message box.
@MainActor
final class PromptDelivery: ObservableObject {
    static let shared = PromptDelivery()

    struct Message: Equatable {
        var text: String
        /// Already shown in the conversation as on its way.
        var echoed = true
        /// Go to the next session once it's sent.
        var advance = false
        /// Written on a phone, where nobody sees the terminal: it goes to the agent, or nowhere.
        var fromAfar = false
    }

    /// Waiting for the agent to come up.
    @Published private(set) var starting: [UUID: [Message]] = [:]
    /// Waiting for a dialog to be answered.
    @Published private(set) var held: [UUID: [Message]] = [:]
    /// What the message box says about a session.
    @Published private var notices: [UUID: String] = [:]
    /// Notices about something that goes on, or went wrong, while the session isn't on screen.
    private var lasting: Set<UUID> = []
    private var working: [UUID: Task<Void, Never>] = [:]
    /// What was last sent to a session, and when; and how it stands in Claude Code's prompt box.
    private var typed: [UUID: (text: String, at: Date, message: ClaudeMessage?)] = [:]
    private var typing: [UUID: Task<ClaudeTyping.Outcome, Never>] = [:]
    /// Sessions a phone has written to. What has to go there again goes as carefully.
    private var afar: Set<UUID> = []

    // MARK: Notices

    func notice(_ id: UUID) -> String? { notices[id] }

    /// `lasts` keeps it when the session leaves the screen and comes back.
    func say(_ text: String?, _ id: UUID, lasts: Bool = false) {
        if notices[id] != text { notices[id] = text }
        if text != nil, lasts { lasting.insert(id) } else { lasting.remove(id) }
    }

    /// A word that goes away by itself.
    func flash(_ text: String, _ id: UUID, for time: TimeInterval = 4) {
        say(text, id)
        Task {
            try? await Task.sleep(for: .seconds(time))
            if notices[id] == text { say(nil, id) }
        }
    }

    func binding(_ id: UUID) -> Binding<String?> {
        Binding(get: { self.notices[id] }, set: { self.say($0, id) })
    }

    /// The session left the screen: a word about what was just clicked there doesn't wait for it.
    func leftScreen(_ id: UUID) {
        if !lasting.contains(id), notices[id] != nil { notices[id] = nil }
    }

    // MARK: Waiting for the agent

    func isWaiting(_ id: UUID) -> Bool { !(starting[id] ?? []).isEmpty || !(held[id] ?? []).isEmpty }

    /// Starts the agent, a no-op while it is already starting, and sends the message once it is up.
    func start(_ message: Message, to id: UUID, agent: String, in store: Store) {
        starting[id, default: []].append(message)
        guard working[id] == nil else { return }
        let asked = Date()
        store.start(id)
        working[id] = Task { [weak self, weak store] in
            guard let self, let store else { return }
            switch await self.comeUp(id, agent: agent, since: asked, in: store) {
            case .ready:
                self.say(nil, id)
                await self.send(\.starting, id, in: store)
            case .gone: self.starting[id] = nil
            case .failed(let why):
                self.giveBack(id)
                self.say(why, id, lasts: true)
            }
            self.working[id] = nil
            if self.isWaiting(id) { self.release(id, in: store) }
        }
    }

    /// Keeps a message until what the agent asks is answered.
    func hold(_ message: Message, for id: UUID, in store: Store) {
        held[id, default: []].append(message)
        say(Self.holding, id, lasts: true)
        release(id, in: store)
    }

    /// Whether a message has to go behind others: they still wait, or the agent is only just
    /// taking the last one.
    func isTaking(_ id: UUID) -> Bool {
        isWaiting(id) || working[id] != nil || typing[id] != nil || ClaudeHooks.shared.existing(id)?.settling == true || rest(id) > 0
    }

    /// Sends a message as soon as the ones before it are taken.
    func queue(_ message: Message, for id: UUID, in store: Store) {
        held[id, default: []].append(message)
        release(id, in: store)
    }

    static let holding = "Goes out once you’ve answered."

    /// Sends what is held as soon as nothing is open, however long that takes.
    private func release(_ id: UUID, in store: Store) {
        guard working[id] == nil else { return }
        working[id] = Task { [weak self, weak store] in
            guard let self, let store else { return }
            // Waiting for a start that ended meanwhile comes first: it was written first.
            await self.send(\.starting, id, in: store)
            await self.send(\.held, id, in: store)
            if self.notices[id] == Self.holding { self.say(nil, id) }
            self.working[id] = nil
            if self.isWaiting(id) { self.release(id, in: store) }
        }
    }

    /// One at a time: pasted together they would be one message, and Claude Code drops a second
    /// one typed before it has settled into the turn the first one starts.
    private func send(_ list: ReferenceWritableKeyPath<PromptDelivery, [UUID: [Message]]>, _ id: UUID, in store: Store) async {
        var refused = 0
        while let next = self[keyPath: list][id]?.first {
            guard store.tab(id) != nil else { self[keyPath: list][id] = nil; return }
            await settled(id)
            // Taken back meanwhile.
            guard self[keyPath: list][id]?.first == next else { continue }
            // Answered, and the answer has been drawn over.
            if store.inputDialogOpen(id) || store.runtime[id]?.statusState == .blocked {
                if notices[id] == nil { say(Self.holding, id, lasts: true) }
                repeat { try? await Task.sleep(for: .milliseconds(200)) }
                while !store.agentIsGone(id) && (store.inputDialogOpen(id) || store.runtime[id]?.statusState == .blocked)
                if notices[id] == Self.holding { say(nil, id) }
                try? await Task.sleep(for: .milliseconds(300))
                if store.inputDialogOpen(id) || self[keyPath: list][id]?.first != next { continue }
            }
            switch await hand(next, to: id, in: store) {
            case .sent: refused = 0
            case .occupied:
                giveBack(id)
                say("Not sent: something is written in Claude Code’s own prompt. Send or clear it in the terminal first.", id, lasts: true)
                return
            case .stopped:
                giveBack(id)
                return
            case .interrupted:
                refused += 1
                if refused < 5, !store.agentIsGone(id) { try? await Task.sleep(for: .milliseconds(300)); continue }
                giveBack(id)
                say("Not sent: the agent isn’t running. Your message is back in the box; send it to start again.", id, lasts: true)
                return
            }
            if await lost(next.text, id, in: store) {
                if self[keyPath: list][id]?.first == next { self[keyPath: list][id]?[0].echoed = true }
                continue
            }
            if self[keyPath: list][id]?.first == next { self[keyPath: list][id]?.removeFirst() }
            if self[keyPath: list][id]?.isEmpty == true { self[keyPath: list][id] = nil }
            if next.advance { store.advanceAfterSending(from: id) }
            // It draws on the terminal, not in the conversation: show it.
            if store.selectedTabID == id, let agent = store.runtime[id]?.provider, TranscriptPanel.opensDialog(next.text, provider: agent) {
                TerminalPeek.shared.show(id, store: store, automatic: true)
            }
        }
    }

    /// Gives the agent a message that waited, which stands in the conversation as sent from then on.
    private func hand(_ message: Message, to id: UUID, in store: Store) async -> ClaudeTyping.Outcome {
        guard !store.agentIsGone(id) else { return .interrupted }
        func show() {
            let model = TranscriptModels.shared.existing(id), working = store.runtime[id]?.statusState == .working
            if message.echoed { if !working { model?.sendEcho(message.text) } }
            else if !TranscriptParser.isCommand(message.text) { model?.echo(message.text, queued: working) }
        }
        if store.runtime[id]?.provider == .claude { return await type(message.text, to: id, in: store, fromAfar: message.fromAfar, sending: show).value }
        guard store.sendText(message.text, to: id, submit: true, fromAfar: message.fromAfar) else { return .interrupted }
        typed[id] = (message.text, Date(), nil)
        show()
        return .sent
    }

    /// A question came up under the message just typed: the question had it, and Claude Code
    /// doesn't. It goes again once that is answered.
    private func lost(_ text: String, _ id: UUID, in store: Store) async -> Bool {
        guard let link = ClaudeHooks.shared.existing(id), link.connected, ClaudeLink.confirms(text) else { return false }
        for _ in 0..<8 {
            try? await Task.sleep(for: .milliseconds(50))
            guard link.settling else { return false }
            if store.dialogOnScreen(id), link.dropExpected(text) {
                TranscriptModels.shared.existing(id)?.holdEcho(text)
                say(Self.holding, id, lasts: true)
                return true
            }
        }
        return false
    }

    /// Claude Code hasn't confirmed a message for seconds. Where it ended up is on the screen.
    func notTaken(_ text: String, _ id: UUID, in store: Store) {
        let link = ClaudeHooks.shared.existing(id)
        if arrived(text, id) {
            link?.wentSilent()
        } else if store.dialogOnScreen(id) {
            // The question had it. Again, ahead of what was written since.
            link?.clearUnconfirmed()
            held[id, default: []].insert(.init(text: text, fromAfar: afar.contains(id)), at: 0)
            TranscriptModels.shared.existing(id)?.holdEcho(text)
            say(Self.holding, id, lasts: true)
            release(id, in: store)
        } else if let box = store.terminals[id]?.promptBox, typed[id]?.message?.isIn(box, named: true) == true {
            link?.clearUnconfirmed()
            store.sendKeys("\r", to: id)
            link?.expect(text)
        } else if let state = store.runtime[id]?.statusState, state != .working, state != .blocked, !store.agentIsGone(id),
                  store.terminals[id]?.promptBox?.isEmpty == true {
            // At rest with an empty prompt box: it never got there.
            link?.clearUnconfirmed()
            if let texts = TranscriptModels.shared.existing(id)?.takeUnsent([text]), !texts.isEmpty {
                put([text], inBoxOf: id)
                say("Claude Code didn’t take your message. It’s back in the box.", id, lasts: true)
            }
        }
    }

    /// The conversation was read again: a message Claude Code hadn't confirmed may be in it now.
    func lookAgain(_ id: UUID) {
        guard let link = ClaudeHooks.shared.existing(id), let text = link.unconfirmed, arrived(text, id) else { return }
        link.wentSilent()
    }

    private func arrived(_ text: String, _ id: UUID) -> Bool {
        guard let typed = typed[id], let model = TranscriptModels.shared.existing(id) else { return false }
        return model.hasTaken(text, typed: typed.at)
    }

    /// The message before has been taken, by Claude Code's own word when it gives one.
    private func settled(_ id: UUID) async {
        _ = await typing[id]?.value
        while ClaudeHooks.shared.existing(id)?.settling == true { try? await Task.sleep(for: .milliseconds(50)) }
        while case let rest = rest(id), rest > 0 { try? await Task.sleep(for: .seconds(rest)) }
    }

    /// How long nothing should be typed behind the last message, where Claude Code doesn't say that
    /// it has taken it: a command clears the prompt, or asks something, a moment after its Return.
    private func rest(_ id: UUID) -> TimeInterval {
        guard let typed = typed[id] else { return 0 }
        let speaks = ClaudeHooks.shared.existing(id)?.connected == true
        return max(0, (!speaks ? 2.5 : ClaudeLink.confirms(typed.text) ? 0 : 1.2) - Date().timeIntervalSince(typed.at))
    }

    // MARK: Claude Code's prompt box

    /// Types a message into Claude Code and sends it, once what was typed before it is out.
    /// `sending` comes right before its Return.
    @discardableResult
    func type(_ text: String, to id: UUID, in store: Store, fromAfar: Bool = false, sending: @escaping () -> Void = {}) -> Task<ClaudeTyping.Outcome, Never> {
        if fromAfar { afar.insert(id) }
        return inTurn(id) { [weak self, weak store] in
            guard let self, let store, let view = store.terminal(ifRunning: id), !fromAfar || store.agentIsInFront(id) else { return .interrupted }
            let generation = view.interruptGeneration, link = ClaudeHooks.shared.existing(id)
            let outcome = await ClaudeTyping.send(
                text, local: store.group(containing: id)?.isRemote != true, to: view, left: self.typed[id]?.message, blindly: !fromAfar,
                goesOn: {
                    store.terminal(ifRunning: id) === view && view.interruptGeneration == generation && !store.inputDialogOpen(id)
                        && (!fromAfar || store.agentIsInFront(id))
                },
                submitting: { message in
                    self.typed[id] = (text, Date(), message)
                    sending()
                    link?.expect(text)
                    Timing.mark("return", id)
                },
                taken: { link?.connected == true && ClaudeLink.confirms(text) && link?.isExpecting(text) == false })
            guard outcome == .interrupted, view.interruptGeneration != generation else { return outcome }
            // Stopped while it was being typed.
            if view.promptBox?.isEmpty == false { _ = await ClaudeTyping.clear(view) }
            return .stopped
        }
    }

    /// One after the other: at the same time they would write into one line.
    private func inTurn(_ id: UUID, _ work: @escaping @MainActor () async -> ClaudeTyping.Outcome) -> Task<ClaudeTyping.Outcome, Never> {
        let before = typing[id]
        let task = Task { @MainActor in
            _ = await before?.value
            return await work()
        }
        typing[id] = task
        Task { _ = await task.value; if typing[id] == task { typing[id] = nil } }
        return task
    }

    /// Stopped before its first word, Claude Code puts the message back into its own prompt: it
    /// goes back to the box it was written in, and out of the conversation.
    func stopped(_ id: UUID, in store: Store) {
        guard let last = typed[id], let message = last.message, let view = store.terminal(ifRunning: id) else { return }
        _ = inTurn(id) {
            var rest = 0
            // It comes back as the turn ends, or not at all.
            let back = await ClaudeTyping.wait(2) {
                if store.runtime[id]?.statusState != .working { rest += 1 }
                return view.promptBox.map { !$0.isEmpty } == true || rest > 15
            }
            guard back, let box = view.promptBox, message.isIn(box, named: true), await ClaudeTyping.clear(view) else { return .stopped }
            self.typed[id] = nil
            TranscriptModels.shared.existing(id)?.takeBack(last.text)
            ComposeDrafts.giveBack(Handoffs.returned(last.text, id), to: id)
            return .stopped
        }
    }

    // MARK: Claude Code's own queue

    private var changes: [UUID: Task<Void, Never>] = [:]

    /// "up", "down" or "remove" for a message that waits in Claude Code's queue. It shows at
    /// once, and Claude Code hears of it when the clicks pause: ↑ gives back all that waits,
    /// and what is still wanted is sent again in its new order. False when it stays as it is.
    func change(_ action: String, _ block: Int, of id: UUID, in store: Store) -> Bool {
        guard let model = TranscriptModels.shared.existing(id) else { return false }
        var order = model.blocks.filter { $0.kind == .user && $0.pending == .queued }.map(\.id)
        guard let index = order.firstIndex(of: block) else { return false }
        guard order.allSatisfy({ $0 == block && action == "remove" || model.sentText($0) != nil }) else {
            say("A waiting message has an image only the terminal knows. Change the queue there with ↑.", id); return false
        }
        guard store.terminals[id]?.promptBox?.isEmpty == true else {
            say("There is text in Claude Code’s own prompt. Change the queue in the terminal.", id); return false
        }
        switch action {
        case "remove": order.remove(at: index)
        case "up" where index > 0: order.swapAt(index, index - 1)
        case "down" where index < order.count - 1: order.swapAt(index, index + 1)
        default: return false
        }
        model.arrangeQueue(order)
        changes[id]?.cancel()
        changes[id] = Task { [weak self, weak store] in
            try? await Task.sleep(for: .milliseconds(500))
            // One still on its way there comes back with the others only once it has arrived.
            while !Task.isCancelled, self?.working[id] != nil { try? await Task.sleep(for: .milliseconds(50)) }
            guard !Task.isCancelled, let self, let store else { return }
            self.changes[id] = nil
            self.working[id] = Task { [weak self, weak store] in
                guard let self, let store else { return }
                // What comes back is read from its file, also when the session has left the screen.
                TranscriptModels.shared.show(model)
                await self.recall(id, model, in: store)
                TranscriptModels.shared.hide(model)
                await self.send(\.held, id, in: store)
                self.working[id] = nil
                if self.isWaiting(id) { self.release(id, in: store) }
            }
        }
        return true
    }

    private func recall(_ id: UUID, _ model: SessionTranscript, in store: Store, waits: Bool = true) async {
        await settled(id)
        // Behind a question it waits for the answer; behind something written there it gives up.
        var tries = 0
        while store.terminals[id]?.promptBox?.isEmpty != true {
            if !waits || store.terminals[id]?.promptBox != nil { tries += 1 }
            guard tries < 15, !store.agentIsGone(id) else {
                if waits { say("Couldn’t change the queue: Claude Code still has it as it was.", id, lasts: true) }
                return
            }
            try? await Task.sleep(for: .milliseconds(200))
        }
        // Taken meanwhile: ↑ would bring back an old message.
        guard store.runtime[id]?.statusState == .working, model.hasQueuedEchoes || model.hasDropped else { return }
        model.startRecall()
        store.sendKeys("\u{1b}[A", to: id)
        for _ in 0..<50 where !model.hasRecalledAll { try? await Task.sleep(for: .milliseconds(30)) }
        // With nothing in the queue any more, ↑ brought back an old message instead: it goes too.
        if let view = store.terminals[id] {
            _ = await ClaudeTyping.wait(0.3) { view.promptBox?.isEmpty == false }
            _ = await ClaudeTyping.clear(view)
        }
        let back = model.endRecall().map { Message(text: $0, fromAfar: afar.contains(id)) }
        if !back.isEmpty { held[id, default: []].insert(contentsOf: back, at: 0) }
    }

    /// All that still waits for the agent goes back to the box: once it is stopped, it would go
    /// straight on with the next message it has.
    func takeWaiting(_ id: UUID, in store: Store) async {
        changes[id]?.cancel()
        changes[id] = nil
        let model = TranscriptModels.shared.existing(id), own = ((starting[id] ?? []) + (held[id] ?? [])).map(\.text)
        starting[id] = nil; held[id] = nil
        if notices[id] == Self.holding { say(nil, id) }
        model?.takeUnsent(own)
        var texts: [String] = []
        if let model, model.provider == .claude, model.hasQueuedEchoes, store.runtime[id]?.statusState == .working {
            TranscriptModels.shared.show(model)
            await recall(id, model, in: store, waits: false)
            TranscriptModels.shared.hide(model)
            texts = (held[id] ?? []).map(\.text)
            held[id] = nil
            model.takeUnsent(texts)
        }
        put(texts + own, inBoxOf: id)
    }

    /// Once nothing is being typed for the session any more, or taken back out of its prompt.
    func rest(of id: UUID) async { _ = await typing[id]?.value }

    /// The agent never took them: they go back to the box, in front of what was written since.
    private func giveBack(_ id: UUID) {
        let texts = ((starting[id] ?? []) + (held[id] ?? [])).map(\.text)
        starting[id] = nil; held[id] = nil
        guard !texts.isEmpty else { return }
        _ = TranscriptModels.shared.existing(id)?.takeUnsent(texts)
        put(texts, inBoxOf: id)
    }

    private func put(_ texts: [String], inBoxOf id: UUID) {
        let written = texts.map { Handoffs.returned($0, id) }.filter { !$0.isEmpty }
        if !written.isEmpty { ComposeDrafts.giveBack(written.joined(separator: "\n\n"), to: id) }
    }

    /// Claude Code is gone, and with it what waited in its queue: that goes back to the box. What
    /// omux itself still holds waits for the next one.
    func agentLeft(_ id: UUID, in store: Store) {
        typed[id] = nil
        guard let model = TranscriptModels.shared.existing(id), model.provider == .claude, model.hasUnsent else { return }
        // Its file says what it took last.
        model.catchUp()
        let own = ((starting[id] ?? []) + (held[id] ?? [])).map(\.text)
        let lost = model.takeUnsent(besides: own)
        guard !lost.isEmpty else { return }
        put(lost, inBoxOf: id)
        say("Claude Code ended before it read your last message. It’s back in the box.", id, lasts: true)
    }

    /// omux quits: what is still waiting is in the box when it comes back.
    func returnAll(in store: Store) {
        for (tab, _) in store.allTabs { agentLeft(tab.id, in: store) }
        for id in Set(starting.keys).union(held.keys) { giveBack(id) }
    }

    // MARK: Coming up

    enum Arrival: Equatable { case ready, gone, failed(String) }

    /// What is known of an agent on its way up at one look.
    struct Look {
        var provider: SessionProvider
        /// How long ago Claude Code said that it has started.
        var announced: TimeInterval?
        /// Its state is known: it reports, or Codex's terminal is drawn.
        var reports = false
        /// How long its prompt has been on the screen.
        var promptFor: TimeInterval = 0

        /// Claude Code takes a message once it says it has started and its prompt stands: a question
        /// it has comes up within a moment of that, over the prompt. Without that word its report
        /// counts, after a second to settle, and a prompt that just stands there.
        var wait: TimeInterval? {
            if let announced { return promptFor >= 0.25 || announced > 3 ? 0 : nil }
            if reports { return provider == .codex ? 0.3 : 1 }
            if provider == .codex { return promptFor > 0 ? 0.3 : nil }
            return promptFor >= 5 ? 0 : nil
        }
    }

    /// Waits until the agent takes messages. An agent that comes and goes is started again when
    /// Codex asked for that after updating itself; a start the shell turned away is asked for
    /// once more, quietly: the user may have gone to another session.
    func comeUp(_ id: UUID, agent: String, since asked: Date = Date(), patience: TimeInterval = 120, in store: Store) async -> Arrival {
        let deadline = asked.addingTimeInterval(patience)
        var sawAgent = false, retried = false, running = false
        var looked = Date.distantPast, prompt: Date?, idle: Date?
        while Date() < deadline {
            try? await Task.sleep(for: .milliseconds(60))
            guard store.tab(id) != nil else { return .gone }
            guard let rt = store.runtime[id], !rt.exited else { continue }
            let remote = store.group(containing: id)?.isRemote == true
            if rt.statusState == .error { return .failed("\(agent) didn’t start; the conversation says why. Your message is back in the box.") }
            let now = Date()
            if now.timeIntervalSince(looked) > 0.5 { running = await store.findShellAgent(id); looked = now }
            let screen = store.screenLines(id, count: ClaudeScreen.dialogLines)
            if Store.asksFirst(screen, provider: rt.provider ?? .claude) {
                sawAgent = true; prompt = nil
                say("\(agent) asks something first. Your message follows.", id, lasts: true)
                continue
            }
            // A worktree's setup runs in the shell first.
            let atShell = !store.usesGemini(id) && store.terminalAtShell(id), launching = store.isStarting(id) || rt.statusKind == "setup"
            let drawn = rt.provider == .codex ? !launching && Store.showsCodexComposer(screen) : (running || remote) && ClaudeScreen.showsPrompt(screen)
            prompt = drawn && !atShell ? prompt ?? now : nil
            let look = Look(provider: rt.provider ?? .claude,
                            announced: rt.provider == .claude && !atShell ? ClaudeHooks.shared.existing(id)?.startedAt.map { now.timeIntervalSince($0) } : nil,
                            reports: !launching && TranscriptPanel.takesInput(rt) && (rt.provider != .codex || rt.tuiReady) && !atShell,
                            promptFor: prompt.map { now.timeIntervalSince($0) } ?? 0)
            if let wait = look.wait {
                if wait > 0 { try? await Task.sleep(for: .seconds(wait)) }
                // Gone again in that moment, as Codex is after updating itself.
                if store.usesGemini(id) || !store.terminalAtShell(id) { return .ready }
                continue
            }
            if running { sawAgent = true }
            guard atShell, !launching else { idle = nil; continue }
            // Nothing came up in the shell: the start was turned away, by a shell still busy with
            // its own start-up. Asked once more, now that it has settled.
            idle = idle ?? now
            let quiet = now.timeIntervalSince(idle ?? now)
            if !sawAgent {
                if quiet > 3, !retried { retried = true; idle = nil; store.launch(id) }
                else if retried, quiet > 15 { return .failed("\(agent) didn’t start. The terminal shows why; your message is back in the box.") }
                continue
            }
            guard quiet > 1 else { continue }
            // The agent came and went. omux starts Codex again after its self-update; anything
            // else is for the user to see in the terminal.
            store.refreshBusyNow(id)
            if store.isStarting(id) || store.shellRunsAgent(id) {
                sawAgent = false; idle = nil
                say("\(agent) updated itself; starting it again…", id, lasts: true)
                continue
            }
            return .failed("\(agent) quit before taking your message. It’s back in the box, and the terminal shows its last words.")
        }
        return .failed("\(agent) didn’t report ready. Your message is back in the box; send it once the agent is at its prompt.")
    }
}

extension Store {
    /// Types a prompt into a session from outside it. An agent at its prompt takes it now; a
    /// stopped session is started the way ▶ does and gets it once its agent is up. `done` says
    /// whether it was typed; when it wasn't, the text is left in the session's message box.
    /// With `select` off the session stays in the background, for one an agent writes to.
    /// `patience` is how many seconds the agent has to come up. `fromAfar`: see `PromptDelivery.Message`.
    func deliver(_ text: String, to id: UUID, select: Bool = true, patience: Int = 120, fromAfar: Bool = false, done: @escaping @MainActor (Bool) -> Void) {
        let agent = tab(id).map(transcriptProvider(of:)) ?? .claude
        PastedText.remember(text)
        let text = Handoffs.joined(text, id, to: agent)
        if let rt = runtime[id], !rt.exited, rt.statusKind != "setup", TranscriptPanel.takesInput(rt), rt.provider != .codex || rt.tuiReady, !agentIsGone(id) {
            // Right behind another one: Claude Code would lose it.
            if agent == .claude, !inputDialogOpen(id), PromptDelivery.shared.isTaking(id) {
                PromptDelivery.shared.queue(.init(text: text, fromAfar: fromAfar), for: id, in: self)
                done(true)
            } else { Task { done(await submit(text, to: id, fromAfar: fromAfar)) } }
            return
        }
        let asked = Date()
        guard terminal(for: id) != nil else { done(false); return }
        if select { start(id) } else { launch(id) }
        Task { @MainActor in
            let delivery = PromptDelivery.shared
            let arrival = await delivery.comeUp(id, agent: agent.isAgent ? agent.label : "The agent", since: asked, patience: TimeInterval(patience), in: self)
            // Its terminal can stand there a moment before the connection that takes the message.
            if fromAfar, arrival == .ready, agent == .codex { _ = await ClaudeTyping.wait(10) { CodexManager.shared.canSend(id) } }
            if arrival == .ready, await submit(text, to: id, fromAfar: fromAfar) {
                delivery.say(nil, id)
                done(true)
                return
            }
            if tab(id) != nil { ComposeDrafts.giveBack(Handoffs.returned(text, id), to: id) }
            if case .failed(let why) = arrival { delivery.say(why, id, lasts: true) }
            done(false)
        }
    }
}
