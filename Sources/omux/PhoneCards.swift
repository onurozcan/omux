import Foundation
import OmuxCLIProtocol
import OmuxCore
import OmuxRemote

/// What sessions ask, as cards for a phone, and its answers to them. A card gets an id of its own
/// for the very request it was made of: an answer that names another one, or comes when the
/// request has gone, does nothing.
///
/// A phone never gets a choice after which an agent asks less: no "allow all edits", no other
/// mode, no trust in a folder, a hook or a server. Only a rule for one command or one place may be
/// kept. And it allows nothing that it can't show in full.
@MainActor
final class PhoneCards {
    /// One for all phones, so a card is the same one when a phone comes back.
    static let shared = PhoneCards(store: .shared)

    private enum Subject {
        case permission(PermissionRequest), questions(AgentQuestions), plan(ClaudeRequest), codexPlan, dialog(ClaudeScreen.Dialog), elsewhere
    }
    private enum Key: Hashable {
        case request(PermissionRequest.ReviewID)
        /// Read off a screen that redraws by itself: told by what it says.
        case screen([String])
        case questions(ObjectIdentifier), plan(UUID), codexPlan(Int), elsewhere(String)
    }
    private struct Entry { let key: Key; let id: String; let subject: Subject; let card: RemoteCard }
    /// The card each session has now. It holds on to what it is about, so that no other request
    /// can come to have its identity.
    private var entries: [UUID: Entry] = [:]
    private unowned let store: Store

    init(store: Store) { self.store = store }

    static let most = (lines: 2000, line: 20_000, subject: 20_000)

    // MARK: The cards

    func card(_ tab: TabItem, _ rt: TabRuntime) -> RemoteCard? {
        guard let (key, subject, made) = make(tab, rt) else { entries[tab.id] = nil; return nil }
        var card = made
        if let entry = entries[tab.id], entry.key == key { card.id = entry.id } else { card.id = UUID().uuidString }
        entries[tab.id] = Entry(key: key, id: card.id, subject: subject, card: card)
        return card
    }

    /// In the order a session shows them itself; see `SessionCards`.
    private func make(_ tab: TabItem, _ rt: TabRuntime) -> (Key, Subject, RemoteCard)? {
        let id = tab.id, provider = store.transcriptProvider(of: tab)
        if AgentDesk.shared.signIns[id] != nil { return elsewhere("Needs you to sign in") }
        if rt.wants != nil { return permission(tab, rt) }
        let link = provider == .claude ? ClaudeHooks.shared.existing(id) : nil
        if let asked = link?.shown, let plan = asked.plan {
            var card = RemoteCard(id: "", kind: .plan)
            card.title = "Has a plan to review"
            let (text, long) = cut(plan)
            card.text = text
            if long { card.notes = [Self.tooLong] }
            // Any other way to go on would leave out questions.
            card.choices = [.init(id: "keep", title: PlanMenu.Choice.keepPlanning.title), .init(id: "start", title: PlanMenu.Choice.askForEdits.title, main: true)]
            card.wordsFor = "keep"
            card.wordsHint = "What should change?"
            card.sending = link?.answered != nil
            return (.plan(asked.id), .plan(asked), card)
        }
        if let input = link?.questions { return questions(input, asker: nil, skip: "Chat about this", sending: link?.answered != nil) }
        if let form = link?.form { return questions(form, asker: form.server, skip: "Decline") }
        if rt.awaitsPermission || CodexManager.shared.approval(for: id) != nil { return permission(tab, rt) ?? elsewhere("Wants your permission") }
        if provider == .codex, let input = CodexManager.shared.question(for: id) {
            let source = CodexManager.shared.source(of: input, in: id)
            return questions(input, asker: input.form?.server ?? (source == "Codex" ? nil : source), skip: input.form != nil ? "Decline" : input.blocking ? nil : "Skip")
        }
        if rt.asks?.isStart == true || rt.needsDecision {
            return dialog(id, rt) ?? elsewhere(SessionLine(rt, question: store.question(of: id))?.words ?? "Waits for your answer")
        }
        return codexPlan(tab, rt)
    }

    private func elsewhere(_ title: String) -> (Key, Subject, RemoteCard) {
        var card = RemoteCard(id: "", kind: .elsewhere)
        card.title = ShellRequest.visible(title)
        card.text = "This one is answered on your Mac."
        return (.elsewhere(title), .elsewhere, card)
    }

    private func cut(_ text: String) -> (text: String, cut: Bool) {
        let shown = ShellRequest.visible(text)
        return shown.count > Self.most.subject ? (shown.prefix(Self.most.subject) + "…", true) : (shown, false)
    }

    private static let tooLong = "Too long to show in full here"

    private func permission(_ tab: TabItem, _ rt: TabRuntime) -> (Key, Subject, RemoteCard)? {
        guard let request = store.permissionRequest(tab.id) else { return nil }
        let key = Self.key(request)
        // What it is about stays the same for as long as it is asked, and can be long to compare.
        var card = entries[tab.id].flatMap { $0.key == key ? $0.card : nil } ?? written(request)
        switch request {
        case .claudeCode(let asked):
            card.asker = asked.asker(among: AgentMonitor.shared.agents[tab.id] ?? [])
            card.sending = ClaudeHooks.shared.existing(tab.id)?.answered != nil
            card.wordsFor = "deny"
            card.wordsHint = "What should it do instead?"
        case .codex(let approval):
            card.asker = CodexManager.shared.agents[tab.id]?.first { $0.id == approval.threadID }?.name
            card.sending = CodexManager.shared.answering.contains(approval)
        case .shell(let asked): card.asker = asked.agent
        default: break
        }
        return (key, .permission(request), card)
    }

    private func written(_ request: PermissionRequest) -> RemoteCard {
        var card = RemoteCard(id: "", kind: .permission)
        card.title = (request.heading ?? request.reason).map(ShellRequest.visible)
        card.notes = request.notes.map(ShellRequest.visible)
        let (subject, long) = cut(request.subject)
        card.subject = subject
        card.changes = changes(request)
        for change in card.changes where change.lines.isEmpty { card.notes.append(change.file.map { "No text to show for " + $0 } ?? "The new text is empty, or only a line break changes") }
        let isCut = long || card.changes.contains(where: \.cut)
        if isCut, !card.notes.contains(ClaudeRequest.tooLong) { card.notes.append(Self.tooLong) }
        if let denial = request.denial { card.choices.append(.init(id: "deny", title: denial)) }
        // What isn't there to read can't be allowed here: it could be the part that matters.
        if !isCut, Self.isWhole(request) {
            if let approval = request.approval { card.choices.append(.init(id: "allow", title: approval, main: true)) }
            let isForm = if case .codex(let approval) = request { approval.elicitation != nil } else { false }
            let further = Self.further(request).map { RemoteCard.Choice(id: "other " + $0.id, title: ShellRequest.visible($0.title), main: isForm && $0.id == "accept", more: !isForm) }
            card.choices += further.filter { !$0.main } + further.filter(\.main)
        }
        if request.incomplete || !card.choices.contains(where: { $0.main || $0.more }) { card.text = "It can only be allowed on your Mac." }
        return card
    }

    /// Whether the card has all of what would be done.
    private static func isWhole(_ request: PermissionRequest) -> Bool {
        switch request {
        case .claudeCode(let asked): !asked.notes.contains(ClaudeRequest.tooLong)
        // Read off the screen: all of what stands there, and it has to stand there from its start.
        case .claude(let detail, let snapshot, _, _):
            detail?.hasSuffix("…") != true && snapshot.command.map { $0.first != "…" && $0.allSatisfy(request.subject.contains) } == true
        case .codex(let approval): approval.saysAll
        // The changes themselves stand further up on its screen.
        case .codexMenu(let menu, _): menu.detail.hasPrefix("Would you like to run the following command?")
        case .gemini(let approval): !approval.detail.isEmpty
        case .shell(let asked):
            switch asked.wish {
            // Like any command an agent asks to run.
            case .open, .type: true
            // One for an agent is for the Mac, whoever thought of it.
            case .command: false
            case .itself(let text): (try? PhoneWords.message(text).get()) != nil
            }
        }
    }

    private static func key(_ request: PermissionRequest) -> Key {
        switch request {
        case let .claude(detail, snapshot, _, _): snapshot.prompt.map { .screen([detail ?? "", $0]) } ?? .request(request.reviewID)
        case let .codexMenu(menu, _): .screen([menu.detail] + menu.options.map(\.title))
        default: .request(request.reviewID)
        }
    }

    /// The choices beyond this one time that a phone may take.
    static func further(_ request: PermissionRequest) -> [(id: String, title: String)] {
        switch request {
        case .claudeCode(let asked): asked.rules.filter { keepsAsking($0.update) }.map { (String($0.id), $0.title) }
        // Its rules hold in every project, and "for this session" has no end that could be read off a card.
        case .codex(let approval): approval.additional.filter { ["accept", "decline", "cancel"].contains($0.id) }
        // What a screen says of a choice can't be told apart for certain: the plain ones only.
        case .claude, .shell: []
        case .codexMenu(let menu, _): menu.options.filter { $0.title.wholeMatch(of: #/(?i)(yes, proceed|yes, just this once|no\b.*|cancel.*)/#) != nil }.map { ($0.id, $0.title) }
        case .gemini: []
        }
    }

    /// Whether one of Claude Code's suggestions is about one command, folder or address, and in this
    /// project only. A tool without any of those would be allowed altogether, and a mode asks less
    /// of everything.
    static func keepsAsking(_ update: Data) -> Bool {
        guard let update = try? JSONSerialization.jsonObject(with: update) as? [String: Any], update["type"] as? String == "addRules",
              ["session", "localSettings"].contains(update["destination"] as? String),
              let rules = update["rules"] as? [[String: Any]], !rules.isEmpty else { return false }
        return rules.allSatisfy { rule in
            guard let tool = rule["toolName"] as? String, let content = rule["ruleContent"] as? String else { return false }
            switch tool {
            case "Bash", "PowerShell":
                guard content.contains("*") else { return content.contains { !$0.isWhitespace } }
                // "npm run test:*", and the newer "npm run test *".
                guard let start = content.wholeMatch(of: #/([^*]+?)(?::| )\*/#)?.1 else { return false }
                return isNarrow(start.split(separator: " ").map(String.init))
            case "WebFetch": return content.wholeMatch(of: #/domain:[A-Za-z0-9-]+(?:\.[A-Za-z0-9-]+)+/#) != nil
            case "Read", "Edit":
                // A folder, and none of those that hold all others.
                let place = content.hasSuffix("/**") ? String(content.dropLast(3)) : content
                return !place.contains("*") && (!content.hasSuffix("/**") || place.split(separator: "/").count >= 3)
            default: return false
            }
        }
    }

    /// Whether commands that start with these words have something in common. Of some programs the
    /// first words say nothing: they run whatever follows.
    static func isNarrow(_ words: [String]) -> Bool {
        guard words.count >= 2, let first = words.first else { return false }
        let program = (first as NSString).lastPathComponent.lowercased()
        return !words.contains { $0.hasPrefix("-") } && program.wholeMatch(of: #/(?:ba|z|da|k|tc|c|fi|pw)?sh|python[0-9.]*|node|deno|bun|ruby|perl|php|lua|osascript|swift|env|sudo|doas|su|xargs|eval|exec|command|time|nohup|nice|npx|bunx|pnpx|uvx|pipx|ssh|docker|podman|kubectl|find|awk|sed|rm|dd|curl|wget/#) == nil
    }

    private func changes(_ request: PermissionRequest) -> [RemoteCard.Change] {
        let parts: [(file: String?, old: String?, new: String?)]
        switch request {
        case .claudeCode(let asked): parts = [(nil, asked.tool.old, asked.tool.new)]
        case .gemini(let approval): parts = [(nil, approval.oldText, approval.newText)]
        case .codex(let approval): parts = approval.edits.filter { !$0.patch.isEmpty }.map { edit in
            (approval.edits.count > 1 ? ShellRequest.visible((edit.path as NSString).lastPathComponent) : nil, edit.passages.old, edit.passages.new)
        }
        case .claude, .codexMenu, .shell: return []
        }
        var room = Self.most.lines
        return parts.compactMap { part in
            guard part.old != nil || part.new != nil else { return nil }
            var cut = false
            let all = DiffPreview.lines(old: part.old, new: part.new)
            let lines = all.prefix(room).map { line -> String in
                if line.text.count > Self.most.line { cut = true }
                let text = ShellRequest.visible(String(line.text.prefix(Self.most.line)))
                return switch line.kind {
                case .added: "+" + text
                case .removed: "-" + text
                case .same: " " + text
                case .gap: ""
                }
            }
            room -= lines.count
            return .init(file: part.file, lines: lines, cut: cut || lines.count < all.count)
        }
    }

    private func questions(_ input: AgentQuestions, asker: String?, skip: String?, sending: Bool = false) -> (Key, Subject, RemoteCard) {
        // A page opens on the Mac, and one omux can't show is for the terminal.
        if let form = input.form, form.url != nil { return elsewhere("\(form.server) asks to open a page") }
        if input is ClaudeForm, input.form == nil { return elsewhere("\(asker ?? "A server") asks for your input") }
        func visible(_ text: String) -> String { ShellRequest.visible(text) }
        var card = RemoteCard(id: "", kind: .questions)
        card.asker = asker.map(visible)
        card.title = (input.form?.message).map(visible)
        card.prompts = input.prompts.map { prompt in
            var suggested: RemoteReply?
            switch input.form?.suggested[prompt.id] {
            case .choices(let picked): suggested = .init(picked: picked.sorted())
            case .text(let text): suggested = .init(text: text)
            case nil: break
            }
            let options = prompt.choices.map { RemoteCard.Prompt.Option(title: visible($0.label), detail: $0.description.map { visible($0) }) }
            return .init(id: prompt.id, question: visible(prompt.question), detail: prompt.detail.map { visible($0) }, options: options, several: prompt.multiple, open: prompt.closed != true,
                         hint: prompt.hint.map { visible($0) }, secret: prompt.secret, optional: prompt.optional == true, suggested: suggested)
        }
        card.skip = skip
        card.sending = sending || input.sending
        card.problem = input.error
        return (.questions(ObjectIdentifier(input)), .questions(input), card)
    }

    private func dialog(_ id: UUID, _ rt: TabRuntime) -> (Key, Subject, RemoteCard)? {
        guard !rt.exited, rt.provider == .claude || rt.provider == .codex, let dialog = store.screenDialog(id), !dialog.needsTerminal else { return nil }
        let answers = Self.answers(dialog)
        guard !answers.isEmpty else { return nil }
        var card = RemoteCard(id: "", kind: .dialog)
        card.title = dialog.title.isEmpty ? "\(rt.provider?.label ?? "The agent") asks" : ShellRequest.visible(dialog.title)
        card.choices = answers.map { .init(id: String($0.index), title: ShellRequest.visible(dialog.options[$0.index]), main: $0.kind == .primary) }
        let rest = dialog.options.count - answers.count
        card.text = ([cut(dialog.text.joined(separator: "\n\n")).text] + (rest == 0 ? [] : [rest == 1 ? "The other answer is for your Mac." : "The other answers are for your Mac."]))
            .filter { !$0.isEmpty }.joined(separator: "\n\n")
        return (.screen([dialog.title] + dialog.text + dialog.options), .dialog(dialog), card)
    }

    /// The answers a phone may give to what an agent asks on its screen: those known to trust
    /// nothing, to cost nothing and to leave every question in place. Any other, and any that omux
    /// has never heard of, is for the Mac.
    static func answers(_ dialog: ClaudeScreen.Dialog) -> [(index: Int, kind: PromptButtonStyle.Kind)] {
        // Of how much it asks, even "no" can be the wrong answer.
        guard !([dialog.title] + dialog.text + dialog.options).contains(where: { $0.firstMatch(of: #/(?i)bypass|skip.*permission|without asking|auto mode|permission mode|full access/#) != nil }) else { return [] }
        let model = dialog.title.firstMatch(of: #/(?i)^switch model\b/#) != nil
        return dialog.answers.filter { answer in
            let option = dialog.options[answer.index]
            return option.wholeMatch(of: #/(?i)(?:no(?: \(recommended\)|, (?:exit|quit|go back|disable external imports))?|cancel|exit|quit|go back|not now|skip(?: until next version)?|stop and wait\b.*|continue without (?:trusting|using)\b.*|resume from summary\b.*|resume full session\b.*|keep current model)/#) != nil
                || model && option.wholeMatch(of: #/(?i)yes, switch to [\w .\-]+/#) != nil
        }
    }

    /// The latest answer is a plan Codex made in Plan mode, and nothing was said to it.
    private func codexPlan(_ tab: TabItem, _ rt: TabRuntime) -> (Key, Subject, RemoteCard)? {
        guard rt.provider == .codex, CodexManager.shared.settings[tab.id]?.plan == true, [.done, .idle].contains(rt.statusState), rt.statusKind != "interrupted",
              let blocks = TranscriptModels.shared.existing(tab.id)?.blocks, let last = blocks.lastIndex(where: { $0.kind == .user || $0.plan }), blocks[last].plan else { return nil }
        var card = RemoteCard(id: "", kind: .plan)
        card.title = "Has a plan to review"
        card.text = "Approve it, or write what to change."
        card.choices = [.init(id: "start", title: "Approve and start", main: true)]
        return (.codexPlan(last), .codexPlan, card)
    }

    // MARK: The answers

    static let gone = "That was answered already, or something else is asked by now."

    /// The card and its subject, if that is still what the session asks.
    private func current(_ id: UUID, _ card: String) -> (subject: Subject, card: RemoteCard)? {
        guard let entry = entries[id], entry.id == card, let tab = store.tab(id), let (key, subject, made) = make(tab, store.runtime[id] ?? TabRuntime()), key == entry.key else { return nil }
        return (subject, made)
    }

    /// Takes one of a card's choices. Gives what went wrong.
    func choose(_ choice: String, words: String?, on card: String, in id: UUID) async -> String? {
        // Only what the card offers, whatever a phone says.
        guard let (subject, shown) = current(id, card), shown.choices.contains(where: { $0.id == choice }) else { return Self.gone }
        let words = words.map(PhoneWords.plain).flatMap { $0.isEmpty ? nil : $0 }
        switch subject {
        case .permission(let request):
            let picked: PermissionChoice
            switch choice {
            case "allow": picked = .allow
            case "deny": picked = .deny
            default:
                guard let other = Self.further(request).first(where: { "other " + $0.id == choice }) else { return Self.gone }
                picked = .other(other.id)
            }
            return store.answerPermission(id, request: request, choice: picked, saying: picked == .deny ? words : nil) ? nil : Self.gone
        case .plan(let request):
            let decision: ClaudeHook.Decision
            switch choice {
            case "keep": decision = (words.map { .saying($0) } ?? Refusal.plan).decision
            case "start": decision = .allow(permissions: PlanMenu.Choice.askForEdits.permissions, answers: nil)
            default: return Self.gone
            }
            return ClaudeHooks.shared.existing(id)?.answer(request.id, decision) == true ? nil : Self.gone
        case .codexPlan:
            guard choice == "start", let settings = CodexManager.shared.settings[id] else { return Self.gone }
            do {
                try await CodexManager.shared.update(id, settings.planUpdate(false))
                let text = "Implement the plan."
                guard store.sendText(text, to: id, submit: true) else { throw CodexError.disconnected }
                TranscriptModels.shared.existing(id)?.echo(text, queued: false)
                return nil
            } catch { return "Codex didn’t take it: \(error.localizedDescription)" }
        case .dialog(let dialog):
            guard let option = Int(choice), dialog.options.indices.contains(option) else { return Self.gone }
            return await store.answerDialog(dialog, option: option, in: id) ? nil : Self.gone
        case .questions, .elsewhere: return Self.gone
        }
    }

    /// Answers a card's questions, or goes on without where nil comes instead of answers.
    func answer(_ replies: [String: RemoteReply]?, on card: String, in id: UUID) async -> String? {
        guard case .questions(let input) = current(id, card)?.subject, !input.sending else { return Self.gone }
        for prompt in replies == nil ? [] : input.prompts {
            let reply = replies?[prompt.id] ?? .init()
            guard reply.picked.allSatisfy(prompt.choices.indices.contains), prompt.multiple || reply.picked.count <= 1 else { return Self.gone }
            input.take(Set(reply.picked), prompt.closed == true ? "" : PhoneWords.plain(reply.text ?? ""), for: prompt)
        }
        if replies != nil, !input.complete { return "There is a question left to answer." }
        if let form = input as? ClaudeForm {
            store.answerForm(form, accept: replies != nil, in: id)
            return form.error
        }
        if let codex = input as? CodexInput {
            await CodexManager.shared.submit(codex, tabID: id, skipping: replies == nil)
            return codex.error
        }
        guard let claude = input as? ClaudeInput, let link = ClaudeHooks.shared.existing(id) else { return Self.gone }
        guard replies != nil else { return link.answer(claude.request, Refusal.question.decision) ? nil : Self.gone }
        guard let answers = claude.result else { return "There is a question left to answer." }
        return link.answer(claude.request, .allow(permissions: nil, answers: answers)) ? nil : Self.gone
    }
}

/// What was written on a phone, as it may go to an agent.
enum PhoneWords {
    static let most = 20_000

    /// No keys: only what can be read.
    static func plain(_ text: String) -> String {
        let kept = text.unicodeScalars.filter { $0 == "\n" || $0 == "\t" || $0.properties.generalCategory != .control }
        return String(String.UnicodeScalarView(kept)).trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// A message for an agent, or why it can't be one. An agent's own commands can change how it
    /// works, and a line that begins with "!" is run by a shell: neither comes from a phone.
    static func message(_ text: String) -> Result<String, Problem> {
        // An agent goes by the very first character, whatever is joined to it, and one that can't be
        // seen may be nothing to it. So what it gets begins with one that can be seen.
        let text = String(String.UnicodeScalarView(plain(text).unicodeScalars.drop(while: isUnseen)))
        guard let first = text.unicodeScalars.first else { return .failure("There is nothing to send.") }
        guard text.unicodeScalars.count <= most else { return .failure("That is too long to send from here.") }
        if "!！&".unicodeScalars.contains(first) { return .failure("A message that begins with “\(first)” is run as a command. Those are for your Mac.") }
        if "/／".unicodeScalars.contains(first), !isPlace(text) { return .failure("Commands that begin with “/” are for your Mac.") }
        return .success(text)
    }

    private static func isUnseen(_ scalar: Unicode.Scalar) -> Bool {
        let about = scalar.properties
        return about.isWhitespace || about.isDefaultIgnorableCodePoint
            || [.control, .format, .nonspacingMark, .enclosingMark, .spacingMark, .lineSeparator, .paragraphSeparator, .unassigned, .privateUse].contains(about.generalCategory)
    }

    /// "/Users/me/notes.md:12 is out of date" begins with a place. "/compact" is a command, and so
    /// is "/apps/web:deploy", a skill of that folder.
    private static func isPlace(_ text: String) -> Bool {
        let word = String(String.UnicodeScalarView(text.unicodeScalars.prefix { !isUnseen($0) }))
        return word.wholeMatch(of: #/\/[^\/:]+\/[^:]*(?::\d+){0,2}:?/#) != nil
    }

    struct Problem: Error, ExpressibleByStringLiteral, ExpressibleByStringInterpolation, Equatable {
        let words: String
        init(stringLiteral value: String) { words = value }
    }
}
