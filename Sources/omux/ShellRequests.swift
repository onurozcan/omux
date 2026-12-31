import Foundation
import OmuxCLIProtocol
import OmuxCore

/// What a session wants through the `omux` command that its agent's own permission rules never
/// see: a shell, a line typed into one, a command for another agent. The user is asked first.
struct ShellRequest: Identifiable, Equatable {
    enum Wish: Equatable {
        /// A new shell in this folder.
        case open(folder: String?)
        /// Typed where a shell or another program takes it; `runs` with Return after it.
        case type(String, runs: Bool)
        /// One of an agent's own commands, like /compact, or a line it runs in a shell, like !ls.
        case command(String)
        /// A message in the session's own box, where it reads as the user's.
        case itself(String)
    }

    let id = UUID()
    /// The session that asks, and its agent when it has one.
    let from: UUID
    let agent: String?
    let wish: Wish
    /// The session it is typed into.
    var target: UUID?
    var name = ""

    private var place: String {
        let shown = CheckLog.plain(name.replacingOccurrences(of: "\n", with: " ")).trimmingCharacters(in: .whitespaces)
        return shown.count > 28 ? shown.prefix(27) + "…" : shown.isEmpty ? "that session" : shown
    }

    /// What is asked, and why omux asks it.
    var heading: String {
        let outside = agent.map { "outside \($0)’s permission rules" } ?? "asked by a program in this session"
        switch wish {
        case .open: return "Open a shell, " + outside
        case let .type(_, runs): return (runs ? "Run in " : "Type into ") + place + ", " + outside
        case .command(let text) where text.drop(while: \.isWhitespace).hasPrefix("!"): return "Run in \(place), " + outside
        case .command: return target == from ? "Give itself a command" : "Give \(place) a command"
        case .itself: return "Write in its own message box, as if you wrote it"
        }
    }

    /// What will be typed, as it is, or the folder of the shell.
    var subject: String {
        switch wish {
        case .open(let folder): folder.map(\.tildeAbbreviated) ?? "~"
        case let .type(text, _), let .command(text), let .itself(text): Self.visible(text)
        }
    }

    /// What isn't seen at first sight.
    var notes: [String] {
        var notes: [String] = [], typed = ""
        switch wish {
        case .open: break
        case let .type(text, _), let .command(text), let .itself(text): typed = text
        }
        if Self.visible(typed) != typed { notes.append("Has characters that can’t be seen") }
        let lines = typed.split(omittingEmptySubsequences: false, whereSeparator: \.isNewline).count
        if lines > 6 { notes.append("\(lines) lines, scroll to read them all") }
        return notes
    }

    /// The choice after which it isn't asked again, for as long as omux runs. Never for its own box:
    /// a command there can be any line for a shell.
    var always: String? {
        switch wish {
        case .open: "Allow all commands in it"
        case .type, .command: target == from ? nil : "Always allow in \(place)"
        case .itself: nil
        }
    }

    /// In a session's row: what it wants, and what of that is written as it is.
    var words: (words: String, code: String?) {
        switch wish {
        case .open: ("Wants to open a shell", nil)
        case let .type(_, runs): (runs ? "Wants to run in \(place)" : "Wants to type into \(place)", subject)
        case .command: (target == from ? "Wants to give itself a command" : "Wants to give \(place) a command", subject)
        case .itself: ("Wants to write in its own message box", nil)
        }
    }

    /// Whether the user has read this in `command`: these words and nothing else, typed into the same
    /// session, or into one that `command` opened itself.
    func stands(in command: String, opened: Set<UUID> = []) -> Bool {
        func find(_ pattern: String) -> [NSTextCheckingResult] {
            (try? NSRegularExpression(pattern: pattern))?.matches(in: command, range: NSRange(command.startIndex..., in: command)) ?? []
        }
        let typed: String, runs: Bool
        switch wish {
        case .open: return !find(#"\bomux\b[^\n;|&]*\bnew\b[^\n;|&]*\bshell\b"#).isEmpty
        case let .type(text, submit): (typed, runs) = (text, submit)
        case let .command(text), let .itself(text): (typed, runs) = (text, false)
        }
        let text = typed.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty, Self.visible(text) == text, let target else { return false }
        let words = NSRegularExpression.escapedPattern(for: text)
        // SESSION 'the words', SESSION the words, or SESSION - with the words in a here-document.
        let forms = #"(["'])\#(words)\2|\#(words)(?=\s+--submit\b|\s*(?:$|[;&|)\n]))|-(?:\s+--submit)?\s*<<-?\s*["']?(\w+)["']?[^\n]*\n\#(words)\n\s*\3\b"#
        return find(#"\bomux(?:\s+--json)?\s+send\s+("[^"\n]*"|'[^'\n]*'|[^\s"']+)(?:\s+--submit)?\s+(?:\#(forms))(?:\s+--submit)?"#).contains { found in
            guard let whole = Range(found.range, in: command), let named = Range(found.range(at: 1), in: command) else { return false }
            let place = command[named].trimmingCharacters(in: CharacterSet(charactersIn: "'\""))
            return (!runs || command[whole].contains("--submit"))
                && (place == name || place.caseInsensitiveCompare(target.uuidString) == .orderedSame
                    || place.hasPrefix("$") && (opened.contains(target) || target == from && place.contains("OMUX_TAB_ID")))
        }
    }

    /// `text` with its control and format characters written out: a line that ends in one of them, or
    /// runs backwards, isn't what it looks like. The two that shape an emoji stay after one.
    static func visible(_ text: String) -> String {
        var shown = String.UnicodeScalarView(), last: Unicode.Scalar = " "
        for scalar in text.unicodeScalars {
            let shapes = (scalar == "\u{FE0F}" || scalar == "\u{200D}") && last.value > 0x2000
            if scalar == "\n" || shapes || !CheckLog.plain(String(scalar)).isEmpty { shown.append(scalar) }
            else { shown.append(contentsOf: "⟨U+\(String(format: "%04X", scalar.value))⟩".unicodeScalars) }
            last = scalar
        }
        return String(shown)
    }
}

/// What becomes of a request of the `omux` command: its answer, or a question to the user with the
/// request as it will be carried out.
enum CLIOutcome {
    case answer(CLIResponse)
    case ask(ShellRequest, CLIRequest)
}

/// Holds what sessions want run outside their agents' rules until the user has answered. What was
/// allowed for good is forgotten with the next start of omux.
@MainActor
final class ShellGate: ObservableObject {
    static let shared = ShellGate()
    static let most = 6
    nonisolated static let refused = "the user didn't allow this. Don't try it another way: ask them what to do instead"

    private struct Entry {
        let asked: ShellRequest
        let call: CLIRequest
        let reply: HeldReply
    }

    /// By the session that asks; the first is the one on show.
    @Published private var waiting: [UUID: [Entry]] = [:]
    /// Where a session may type without a question.
    private var open: [UUID: Set<UUID>] = [:]

    /// A command the user has read on its agent's own card and allowed.
    private struct Consent {
        let command: String
        let until = Date().addingTimeInterval(600)
        /// The process group it runs in: another run of the same command is asked for again.
        var run: pid_t?
        var opened: Set<UUID> = []
    }
    private var consents: [UUID: [Consent]] = [:]

    func request(from id: UUID) -> ShellRequest? { waiting[id]?.first?.asked }

    /// The user allowed `command` on the card of the agent that runs it. What it says isn't asked a second time.
    func allowed(_ command: String, from caller: UUID) {
        guard command.contains("omux") else { return }
        consents[caller] = ((consents[caller] ?? []).filter { $0.until > Date() } + [Consent(command: command)]).suffix(8)
    }

    /// Whether the command that runs in `run` was allowed with these words in it.
    private func consent(to asked: ShellRequest, run: pid_t?) -> Int? {
        guard let run, run > 1, let given = consents[asked.from] else { return nil }
        let found = given.indices.filter { given[$0].until > Date() && asked.stands(in: given[$0].command, opened: given[$0].opened) }
        guard let index = found.first(where: { given[$0].run == run }) ?? found.first(where: { given[$0].run == nil }) else { return nil }
        consents[asked.from]?[index].run = run
        return index
    }

    /// Does what needs no question. `parent` is the process that started omux's own tool, as far
    /// as that is certain.
    func outcome(of request: CLIRequest, parent: pid_t?, in store: Store) -> CLIOutcome {
        var question: ShellRequest?, given: (from: UUID, index: Int)?
        let response = store.handleCLI(request) { asked in
            if let target = asked.target, self.open[asked.from]?.contains(target) == true, asked.always != nil { return true }
            if store.typedAtPrompt(parent, in: asked.from) { return true }
            if let index = self.consent(to: asked, run: parent.map { getpgid($0) }) { given = (asked.from, index); return true }
            question = asked
            return false
        }
        if let given, request.command == "new", let made = response?.session.flatMap({ UUID(uuidString: $0.id) }) {
            consents[given.from]?[given.index].opened.insert(made)
        }
        guard response == nil, let question else { return .answer(response ?? .failure("omux couldn't do that")) }
        // A name can stand for another session by the time the user answers.
        var call = request
        if let target = question.target { call.target = target.uuidString }
        if case .open(let folder) = question.wish { call.provider = SessionProvider.shell.rawValue; call.directory = folder }
        return .ask(question, call)
    }

    func ask(_ asked: ShellRequest, for call: CLIRequest, reply: HeldReply, in store: Store) {
        let caller = asked.from
        guard store.tab(caller) != nil else { return reply.close() }
        guard (waiting[caller]?.count ?? 0) < Self.most else { return reply.send(.failure("the user has \(Self.most) requests of this session to answer first")) }
        waiting[caller, default: []].append(Entry(asked: asked, call: call, reply: reply))
        // The agent gave up on it, or was stopped: nothing is left to answer.
        reply.onGone { [weak self, weak store] in
            guard let self, let store else { return }
            self.remove(asked.id, from: caller)
            self.show(caller, in: store)
        }
        show(caller, in: store)
    }

    /// Answers the request on show; false when that is another one by now.
    func answer(_ id: UUID, _ choice: PermissionChoice, from caller: UUID, in store: Store) -> Bool {
        guard let entry = waiting[caller]?.first, entry.asked.id == id else { return false }
        remove(id, from: caller)
        defer { show(caller, in: store) }
        guard choice != .deny else { entry.reply.send(.failure(Self.refused)); return true }
        // Looked at again: only what was read is done, in the session it was read for.
        var changed = false
        let response = store.handleCLI(entry.call) { now in
            changed = now.wish != entry.asked.wish || now.target != entry.asked.target
            return !changed
        }
        if case .other = choice, let response, response.ok, let place = entry.asked.target ?? response.session.flatMap({ UUID(uuidString: $0.id) }) {
            open[caller, default: []].insert(place)
        }
        entry.reply.send(response ?? .failure("that session changed before the user answered; try again"))
        return true
    }

    /// The session was closed.
    func forget(_ id: UUID) {
        for entry in waiting.removeValue(forKey: id) ?? [] { entry.reply.close() }
        open[id] = nil
        consents[id] = nil
        for key in open.keys { open[key]?.remove(id) }
    }

    private func remove(_ id: UUID, from caller: UUID) {
        waiting[caller]?.removeAll { $0.asked.id == id }
        if waiting[caller]?.isEmpty == true { waiting[caller] = nil }
    }

    private func show(_ caller: UUID, in store: Store) {
        store.applyWants(request(from: caller).map { .init(kind: "permission", message: $0.words.words) }, for: caller)
    }
}

extension Store {
    /// Whether the user gave the command: at the prompt of a session without an agent, whose own
    /// shell then started the tool. An agent's commands run in shells of their own.
    func typedAtPrompt(_ parent: pid_t?, in id: UUID) -> Bool {
        guard let parent, let tab = tab(id), !provider(of: tab).isAgent, let view = terminal(ifRunning: id) else { return false }
        return parent == view.process.shellPid
    }

    /// What the user is asked before `text` is typed into a session; nil for a message to its agent,
    /// which follows its own rules with it.
    func shellRequest(_ text: String, submit: Bool, into target: TabItem, from caller: TabItem) -> ShellRequest? {
        // Gemini runs beside the terminal: with that on show, text goes to the shell in it.
        let beside = usesGemini(target.id) && TerminalPeek.shared.tabs.contains(target.id)
        let isAgent = !beside && transcriptProvider(of: target).isAgent, isUp = isAgent && agentTakesInput(target.id)
        let wish: ShellRequest.Wish
        if isAgent, CLIScope.isMessage(text), submit || isUp {
            guard target.id == caller.id else { return nil }
            wish = .itself(text)
        } else if isUp { wish = .command(text) }
        else { wish = .type(text, runs: submit) }
        return ShellRequest(from: caller.id, agent: agentName(caller), wish: wish, target: target.id, name: target.name)
    }

    func agentName(_ tab: TabItem) -> String? {
        let provider = provider(of: tab)
        return provider.isAgent ? provider.label : nil
    }

    /// What is typed into the session now is read by its agent, not by a shell or another program.
    private func agentTakesInput(_ id: UUID) -> Bool {
        if usesGemini(id) { return true }
        guard let rt = runtime[id], TranscriptPanel.takesInput(rt), !agentIsGone(id) else { return false }
        return shellRunsAgent(id)
    }
}
