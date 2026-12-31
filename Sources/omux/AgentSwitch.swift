import OmuxCore
import SwiftUI

/// Changes what a session runs on: its model, its effort, or the agent itself. A choice made in
/// a menu is carried out from start to end here, also with the session off screen: what it has
/// to wait for, what the agent asks about it, and going back to what it was when it's refused.
@MainActor
final class AgentSwitch: ObservableObject {
    static let shared = AgentSwitch()

    /// Another agent, chosen while this one was at work.
    struct Target: Equatable { var agent: SessionProvider; var model: String? }
    @Published private(set) var waiting: [UUID: Target] = [:]
    /// Sessions whose question about the change is answered here: no card asks it a second time.
    @Published private(set) var confirming: Set<UUID> = []

    private var delivery: PromptDelivery { .shared }

    // MARK: Claude Code's model and effort

    struct Setting {
        /// "/model" or "/effort".
        let command: String
        let value: String
        /// As the notices say it: "Sonnet 5.6", "high effort".
        let name: String
        /// Puts the session's own choice back.
        let undo: (inout TabItem) -> Void

        var text: String { command + " " + value }
    }

    private var settings: [UUID: [Setting]] = [:]
    private var applying: Set<UUID> = []

    /// Changes a running Claude Code, also in the middle of a turn. Only the last of several
    /// quick choices is made.
    func set(_ setting: Setting, for id: UUID, in store: Store) {
        settings[id, default: []].removeAll { $0.command == setting.command }
        settings[id, default: []].append(setting)
        guard applying.insert(id).inserted else { return }
        Task {
            while let next = settings[id]?.first {
                settings[id]?.removeFirst()
                await apply(next, id, in: store)
            }
            settings[id] = nil
            applying.remove(id)
        }
    }

    private func apply(_ setting: Setting, _ id: UUID, in store: Store) async {
        // A Return would answer what is open; a message on its way goes first.
        func open() -> Bool { store.inputDialogOpen(id) || store.runtime[id]?.statusState == .blocked }
        if open() || delivery.isWaiting(id) {
            delivery.say("Changes to \(setting.name) once you’ve answered.", id, lasts: true)
            while !store.agentIsGone(id), open() || delivery.isWaiting(id) { try? await Task.sleep(for: .milliseconds(200)) }
            try? await Task.sleep(for: .milliseconds(300))
        }
        // On its way up: it takes commands once it has said so.
        let since = Date()
        while !store.agentIsGone(id), store.runtime[id]?.statusState == nil, Date().timeIntervalSince(since) < 60 { try? await Task.sleep(for: .milliseconds(150)) }
        // Not running any more: it starts with the new choice.
        guard !store.agentIsGone(id) else { delivery.say(nil, id); return }
        var before = Self.outcomes(store.screenLines(id, count: 40))
        confirming.insert(id)
        defer { confirming.remove(id) }
        let changing = "Changing to \(setting.name)…"
        delivery.say(changing, id)
        var isMade = await pick(setting, id, in: store)
        if !isMade {
            // Closing the picker leaves a line of its own.
            before = Self.outcomes(store.screenLines(id, count: 40))
            isMade = await delivery.type(setting.text, to: id, in: store).value == .sent
        }
        guard isMade else {
            store.updateTab(id, setting.undo)
            delivery.say("Not changed: Claude Code didn’t take the command.", id, lasts: true)
            return
        }
        var confirmed = false
        // Claude Code checks a model with a request first, so it can take a moment.
        for _ in 0..<120 {
            try? await Task.sleep(for: .milliseconds(100))
            guard !store.agentIsGone(id) else { break }
            let lines = store.screenLines(id, count: ClaudeScreen.dialogLines)
            if !confirmed, Self.asksToChange(lines) {
                // Chosen in the menu already; the question starts on "Yes".
                store.sendKeys("\r", to: id)
                confirmed = true
                continue
            }
            guard let outcome = Self.outcome(lines, since: before) else { continue }
            if outcome.changed {
                delivery.flash("Now on \(Self.modelName(outcome.text) ?? setting.name)" + (confirmed ? ". The next reply reads the conversation again." : ""), id)
            } else {
                store.updateTab(id, setting.undo)
                delivery.say("Not changed. " + outcome.text, id, lasts: true)
            }
            return
        }
        if delivery.notice(id) == changing { delivery.say(nil, id) }
    }

    /// Chooses it in Claude Code's own picker, for this session only: typed with a name, `/model`
    /// and `/effort` also change what every new session starts with. False when the picker doesn't
    /// have it, or can't be read.
    private func pick(_ setting: Setting, _ id: UUID, in store: Store) async -> Bool {
        guard setting.value != "auto", let view = store.terminals[id], await delivery.type(setting.command, to: id, in: store).value == .sent else { return false }
        let isModel = setting.command == "/model", wanted = isModel ? TranscriptPanel.shortModel(setting.value) : setting.value
        func picker() -> ClaudeScreen.Picker? {
            let lines = store.screenLines(id, count: ClaudeScreen.dialogLines)
            return isModel ? ClaudeScreen.modelPicker(lines) : ClaudeScreen.effortPicker(lines)
        }
        _ = await ClaudeTyping.wait(2) { picker() != nil }
        if let open = picker(), let target = open.choices.firstIndex(of: wanted) {
            var at = open.selected
            while at != target {
                let next = at < target ? at + 1 : at - 1
                view.press("\u{1b}[" + (isModel ? next > at ? "B" : "A" : next > at ? "C" : "D"))
                guard await ClaudeTyping.wait(0.6, until: { picker()?.selected == next }) else { break }
                at = next
            }
            if at == target {
                view.press("s")
                if await ClaudeTyping.wait(1.5, until: { picker() == nil }) { return true }
            }
        }
        if view.promptBox == nil {
            view.press("\u{1b}")
            _ = await ClaudeTyping.wait(1) { view.promptBox != nil }
        }
        return false
    }

    /// A model or an effort set in Claude Code itself, by a command or in its own menu: the next
    /// start keeps it, and the chip shows it.
    func heard(_ command: String, _ args: String, _ output: String, for id: UUID, in store: Store) {
        ClaudeHooks.shared.link(id).chose("/" + command)
        // One made here is remembered already, and a newer one may be waiting behind it.
        guard !applying.contains(id) else { return }
        let output = output.replacingOccurrences(of: "`", with: "")
        if command == "model" {
            // "Opus 5.6 (default)": the default was picked, not that model.
            let name = output.contains("(default)") ? nil : Self.modelName(output)
            let model = args.isEmpty ? ClaudeModels.shared.list.first { TranscriptPanel.shortModel($0) == name } ?? "default" : args
            // The menu has the effort as well: "… for this session only with low effort".
            let level = ComposeBox.efforts.first { output.contains(" with \($0) effort") }
            store.updateTab(id) { $0.model = model; if let level { $0.effort = level } }
        } else if let level = ComposeBox.efforts.first(where: { output.hasPrefix("Set effort level to \($0)") || output.hasPrefix("Effort level set to \($0)") }) {
            store.updateTab(id) { $0.effort = level }
        }
    }

    /// Whether Claude Code asks to confirm a change of model or effort, with "Yes" selected.
    nonisolated static func asksToChange(_ lines: [String]) -> Bool {
        guard let dialog = ClaudeScreen.dialog(lines), dialog.title.contains(ClaudeScreen.switchModel) || dialog.title.contains(ClaudeScreen.changeEffort) else { return false }
        return dialog.options.indices.contains(dialog.selected) && dialog.options[dialog.selected].hasPrefix("Yes")
    }

    /// What Claude Code says came of a change, wherever on the screen it says so.
    nonisolated static func outcomes(_ lines: [String]) -> [String] {
        lines.compactMap { line in
            guard let start = line.range(of: #"(Set model to|Set effort level to|Effort level set to|Kept (model|effort)|Unable to validate model|Model ['‘“"].+ (not found|is not))"#, options: .regularExpression)
            else { return nil }
            return line[start.lowerBound...].trimmingCharacters(in: .whitespaces)
        }
    }

    /// "Set model to Sonnet 5.6 and saved as your default for new sessions" → "Sonnet 5.6".
    /// It can also be "for this session only".
    nonisolated static func modelName(_ outcome: String) -> String? {
        guard let name = outcome.range(of: #"(?<=^Set model to ).+?(?= and saved| for\b| \(|\.?$)"#, options: .regularExpression) else { return nil }
        return String(outcome[name])
    }

    nonisolated static func outcome(_ lines: [String], since before: [String]) -> (changed: Bool, text: String)? {
        var old = before
        for line in outcomes(lines).reversed() {
            if let index = old.lastIndex(of: line) { old.remove(at: index); continue }
            return (line.hasPrefix("Set ") || line.hasPrefix("Effort level set"), line)
        }
        return nil
    }

    // MARK: Codex's model

    /// Codex takes another model for its next turn without a restart. False when it isn't
    /// connected, or its model list isn't known yet.
    func setCodexModel(_ model: String?, for id: UUID, in store: Store) -> Bool {
        let codex = CodexManager.shared, list = CodexModels.list()
        guard let settings = codex.settings[id], codex.isConnected(id), let tab = store.tab(id),
              let target = model ?? list.first(where: \.isDefault)?.id else { return false }
        let known = list.first { $0.id == target }
        // Not every model has every level.
        let lacking = settings.effort.map { effort in known.map { !$0.efforts.isEmpty && !$0.efforts.contains(effort) } ?? false } ?? false
        let change = Self.codexChange(model: target, effort: lacking ? known?.defaultEffort : nil, settings: settings)
        store.updateTab(id) { $0.model = model; if lacking { $0.effort = nil } }
        let name = known?.name ?? target, working = store.runtime[id]?.statusState == .working
        Task {
            do {
                try await codex.update(id, change)
                delivery.flash(working ? "On \(name) from the next turn" : "Now on \(name)", id)
            } catch {
                store.updateTab(id) { $0.model = tab.model; $0.effort = tab.effort }
                delivery.say("Not changed: \(error.localizedDescription)", id, lasts: true)
            }
        }
        return true
    }

    nonisolated static func codexChange(model: String, effort: String?, settings: CodexSettings) -> [String: Any] {
        var change: [String: Any] = ["model": model]
        if let effort { change["effort"] = effort }
        // Plan mode carries a model of its own.
        if settings.plan {
            var plan = settings
            plan.model = model
            if let effort { plan.effort = effort }
            change.merge(plan.planUpdate(true)) { $1 }
        }
        return change
    }

    // MARK: The other agent

    /// Hands the session to another agent, once the one at work has finished its turn.
    func change(_ id: UUID, to target: Target, in store: Store) {
        guard isAtWork(id, store) else {
            waiting[id] = nil
            Task { await hand(id, to: target, in: store) }
            return
        }
        let already = waiting[id] != nil
        waiting[id] = target
        guard !already else { return }
        Task {
            // Read on while it waits, also when the session leaves the screen: the next agent is
            // told of all of it.
            let conversation = TranscriptModels.shared.existing(id)
            if let conversation { TranscriptModels.shared.show(conversation) }
            defer { if let conversation { TranscriptModels.shared.hide(conversation) } }
            // At rest for a moment: between a turn and the next message in its queue there is an
            // instant of nothing. One still shown as queued gets longer to start.
            var rest: Date?
            while waiting[id] != nil, store.tab(id) != nil {
                try? await Task.sleep(for: .milliseconds(200))
                guard !isAtWork(id, store) else { rest = nil; continue }
                let since = rest ?? Date()
                rest = since
                let queued = delivery.isTaking(id) || conversation?.hasQueuedEchoes == true
                guard Date().timeIntervalSince(since) > (queued && !store.agentIsGone(id) ? 6 : 0.7) else { continue }
                if conversation?.isCurrent != false || Date().timeIntervalSince(since) > 10 { break }
            }
            guard let target = waiting.removeValue(forKey: id), store.tab(id) != nil else { return }
            await hand(id, to: target, in: store)
        }
    }

    /// The session stays with the agent it has.
    func stay(_ id: UUID) { waiting[id] = nil }

    private func isAtWork(_ id: UUID, _ store: Store) -> Bool {
        guard let rt = store.runtime[id], !rt.exited, !store.agentIsGone(id) else { return false }
        return rt.statusState == .working || rt.statusState == .blocked
    }

    private func hand(_ id: UUID, to target: Target, in store: Store) async {
        guard let tab = store.tab(id), let group = store.group(containing: id) else { return }
        let agent = target.agent, from = tab.resolvedProvider(in: group), conversation = TranscriptModels.shared.existing(id)
        guard agent != from else {
            // The same one with another model, where that takes a restart.
            store.switchProvider(id, to: agent, model: target.model)
            follow(agent, id, saying: "Restarting with \(target.model ?? "the default model")…", in: store)
            return
        }
        // One that ran in this session before goes on in its own conversation and needs only the
        // turns since; one that didn't, or never got to hear of the earlier ones, needs them all.
        let returns = store.hasConversation(id, with: agent) && Handoffs.owed(id, to: agent) == nil
        var prompt: Handoffs.Prompt?
        if let conversation, returns ? conversation.hasTurnsSinceSwitch : !conversation.blocks.isEmpty,
           let file = Handoffs.write(conversation.handoff(from: from.label, recent: returns), for: id) {
            prompt = .init(from: from.label, file: file, returns: returns)
            if group.isRemote, let host = group.host {
                delivery.say("Copying the conversation to \(host)…", id, lasts: true)
                guard let copy = await RemoteMachines.upload(URL(fileURLWithPath: file), to: host) else {
                    delivery.say("Not switched: the conversation couldn’t be copied to \(host).", id, lasts: true)
                    return
                }
                prompt = .init(from: from.label, file: copy, returns: returns, elsewhere: true)
            }
        }
        // Stopped before its answer: the next agent carries on at once. After a finished turn it
        // is told with the next message, instead of doing something again that is done.
        let open = conversation.flatMap { Handoffs.isOpen($0, state: store.runtime[id]?.statusState) ? $0.lastRequest : nil }
        store.switchProvider(id, to: agent, model: target.model)
        follow(agent, id, saying: returns ? "Resuming \(agent.label)…" : "Switching to \(agent.label)…",
               then: prompt != nil && open == nil && agent != .gemini ? "\(agent.label) is up. It reads the conversation so far with your next message." : nil, in: store)
        guard let prompt else { return }
        if agent == .gemini {
            // Stays in the draft until sign-in and model selection are complete.
            ComposeDrafts.giveBack(prompt.carryingOn(from: conversation?.lastRequest), to: id)
        } else if let open {
            let text = prompt.carryingOn(from: open)
            Handoffs.told[id] = .init(agent: agent, prompt: prompt)
            TranscriptModels.shared.existing(id)?.echo(text, queued: false)
            delivery.start(.init(text: text), to: id, agent: agent.label, in: store)
        } else {
            Handoffs.owe(prompt, id, to: agent)
        }
    }

    // MARK: Coming up

    /// Says `text` until the agent just started takes input, then nothing. When it asks something
    /// first, fails or never comes up, the box says that instead. Whatever else the box has to
    /// say meanwhile, a message being sent for one, ends it.
    func follow(_ agent: SessionProvider, _ id: UUID, saying text: String, then: String? = nil, in store: Store) {
        let remote = store.group(containing: id)?.isRemote == true
        delivery.say(text, id, lasts: true)
        Task {
            var said: String? = text
            @MainActor func say(_ now: String?) { delivery.say(now, id, lasts: true); said = now }
            var idle: Date?, looked = Date.distantPast, running = remote
            let deadline = Date().addingTimeInterval(120)
            while Date() < deadline {
                try? await Task.sleep(for: .milliseconds(150))
                guard delivery.notice(id) == said, let rt = store.runtime[id], rt.provider == agent else { return }
                if agent == .gemini {
                    // Its own card has the sign-in and what went wrong.
                    if let session = store.gemini[id], !session.connecting { say(nil); return }
                    if rt.statusState == .error { say(rt.statusDetail ?? "It couldn’t start: see the terminal."); return }
                    continue
                }
                switch ComposeBox.start(of: rt, screen: store.screenLines(id, count: ClaudeScreen.dialogLines), starting: store.isStarting(id)) {
                case .ready:
                    if let then { delivery.flash(then, id, for: 8) } else { say(nil) }
                    return
                case .failed(let reason): say(reason); return
                case .asks: say("\(agent.label) asks something first."); continue
                case .waiting: if said != text { say(text) }
                }
                let now = Date()
                if !remote, now.timeIntervalSince(looked) > 0.5 { running = await store.findShellAgent(id); looked = now }
                idle = running || store.isStarting(id) ? nil : idle ?? now
                if let idle, now.timeIntervalSince(idle) > 10 { break }
            }
            guard delivery.notice(id) == said else { return }
            say("\(agent.label) didn’t start. The terminal shows why.")
        }
    }
}

/// What the next agent of a session is told about the conversation so far: a file it reads, and
/// the prompt that points to it.
@MainActor
enum Handoffs {
    struct Prompt: Codable, Equatable {
        let from: String
        let file: String
        /// The agent was here before and has only missed the latest turns.
        let returns: Bool
        /// The file is on the machine the session runs on.
        var elsewhere: Bool?

        private var start: String {
            returns ? "I continued this work with \(from) in this folder since your last turn. Read \(file) first: it has what happened meanwhile and the files touched."
                : "Continue my work from a conversation with \(from) in this folder. Read \(file) first: it has the conversation so far and the files touched."
        }
        func carryingOn(from request: String?) -> String {
            guard let request, !request.isEmpty else { return start }
            return start + SessionTranscript.handoffCarriesOn + String(request.prefix(400))
        }
        func with(_ message: String) -> String { start + SessionTranscript.handoffGoesOn + message }
    }

    private static let key = "handoffsOwed"
    private static var all: [String: Prompt] {
        get { UserDefaults.standard.data(forKey: key).flatMap { try? JSONDecoder().decode([String: Prompt].self, from: $0) } ?? [:] }
        set { UserDefaults.standard.set(newValue.isEmpty ? nil : try? JSONEncoder().encode(newValue), forKey: key) }
    }
    private static func name(_ id: UUID, _ agent: SessionProvider) -> String { id.uuidString + " " + agent.rawValue }

    /// The agent still has to hear of the conversation, with the next message it gets.
    static func owe(_ prompt: Prompt, _ id: UUID, to agent: SessionProvider) { all[name(id, agent)] = prompt }
    static func owed(_ id: UUID, to agent: SessionProvider) -> Prompt? { all[name(id, agent)] }

    /// `message` with what the agent still has to hear; a command goes as it is.
    static func joined(_ message: String, _ id: UUID, to agent: SessionProvider) -> String {
        guard !TranscriptParser.isCommand(message), !message.hasPrefix("!"), let prompt = owed(id, to: agent) else { return message }
        all[name(id, agent)] = nil
        guard prompt.elsewhere == true || FileManager.default.fileExists(atPath: prompt.file) else { return message }
        told[id] = .init(agent: agent, prompt: prompt)
        return prompt.with(message)
    }

    /// What went out last, for a message that comes back.
    struct Told { let agent: SessionProvider; let prompt: Prompt }
    static var told: [UUID: Told] = [:]

    /// A message the agent never took, as it goes back in the box: the user's words. What the
    /// agent had to hear before them goes with the next message again.
    static func returned(_ text: String, _ id: UUID) -> String {
        guard SessionTranscript.isHandoffPrompt(text) else { return text }
        if let told = told.removeValue(forKey: id) { owe(told.prompt, id, to: told.agent) }
        let words = SessionTranscript.ownWords(text)
        if !words.isEmpty { return words }
        return text.range(of: SessionTranscript.handoffCarriesOn).map { String(text[$0.upperBound...]) } ?? ""
    }

    private static func file(for id: UUID) -> URL {
        URL(fileURLWithPath: NSTemporaryDirectory()).appendingPathComponent("omux-handoff", isDirectory: true).appendingPathComponent("\(id.uuidString).md")
    }

    static func write(_ text: String, for id: UUID) -> String? {
        let file = file(for: id)
        try? FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        return (try? text.write(to: file, atomically: true, encoding: .utf8)) == nil ? nil : file.path
    }

    /// Whether Claude Code asks to read just that file, which omux wrote for this very session.
    static func isRead(_ request: [String: Any], in id: UUID) -> Bool {
        guard request["tool_name"] as? String == "Read", let path = (request["tool_input"] as? [String: Any])?["file_path"] as? String else { return false }
        return URL(fileURLWithPath: path).resolvingSymlinksInPath() == file(for: id).resolvingSymlinksInPath()
    }

    /// Whether the last request is still without its answer: stopped, failed, or cut off by a limit.
    static func isOpen(_ conversation: SessionTranscript, state: TabRuntime.StatusState?) -> Bool {
        if state == .error || conversation.endsWithInterruption { return true }
        guard let last = conversation.blocks.last(where: { [.user, .assistant, .tools].contains($0.kind) && $0.pending == nil }) else { return false }
        return last.kind != .assistant || last.text.range(of: #"(?i)^(you['’]ve (hit|reached) your|API Error|.{0,40}usage limit)"#, options: .regularExpression) != nil
    }
}
