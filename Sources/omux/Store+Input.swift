import AppKit
import OmuxCLIProtocol
import OmuxCore

/// What omux types into a session, and what it reads off its screen before it does.
extension Store {
    /// Stop the active reply. Escape in a menu or an approval is a different
    /// action and must not mark the conversation as interrupted.
    func interruptTurn(_ id: UUID) {
        // Also while it waits for an answer: then the request goes with the turn.
        guard let rt = runtime[id], !rt.exited, rt.statusState == .working || rt.statusState == .blocked else { return }
        if let session = gemini[id] { session.cancel(); return }
        guard let view = terminals[id] else { return }
        view.interruptGeneration &+= 1
        if rt.provider == .codex, CodexManager.shared.turn(of: id) != nil || CodexManager.shared.goals[id]?.state == .active {
            Task {
                do { try await CodexManager.shared.interrupt(id) } catch {
                    // At rest, Codex's box takes Esc for the wish to go back to an earlier message.
                    if CodexManager.shared.turn(of: id) != nil { view.send(txt: "\u{1b}") }
                    else { PromptDelivery.shared.say(error.localizedDescription, id, lasts: true) }
                }
            }
            return
        }
        guard rt.provider == .claude else { view.send(txt: "\u{1b}"); return }
        if rt.statusState == .working { update(id) { $0.statusKind = "interrupting" } }
        let isInserting = view.promptBox?.isInserting == true
        view.send(txt: "\u{1b}")
        if isInserting {
            // In vim mode the first one only leaves the insert mode.
            view.usesVim = true
            Task {
                guard await ClaudeTyping.wait(0.5, until: { view.promptBox?.isInserting == false }) else { return }
                view.send(txt: "\u{1b}")
            }
        }
        PromptDelivery.shared.stopped(id, in: self)
    }

    /// Interrupts whatever runs in the shell, like Ctrl-C. Sent twice because Claude Code
    /// asks for a second Ctrl-C to exit. The shell itself stays at its prompt.
    func stop(_ id: UUID) {
        if let session = gemini[id] { session.cancel(); return }
        terminals[id]?.interruptGeneration &+= 1
        if runtime[id]?.provider == .codex {
            if codexStarts[id] != nil { kill(id); return }
            Task {
                do { try await CodexManager.shared.interrupt(id) }
                catch { Self.showError("Couldn't interrupt Codex", error.localizedDescription) }
            }
            return
        }
        guard let view = terminals[id], !(runtime[id]?.exited ?? true) else { return }
        view.send(txt: "\u{03}")
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.35) { view.send(txt: "\u{03}") }
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) { [weak self] in self?.refreshBusy(id) }
    }

    /// Force-kills the session's whole process tree; the tab shows as exited.
    func kill(_ id: UUID) {
        closeAgent(id)
        guard let view = terminals[id] else { return }
        killTree(view)
        update(id) { $0.exited = true; $0.statusState = nil; $0.busy = false; $0.agentConnected = false }
    }

    /// Types text into a session's prompt as a paste; `submit` presses Return after it.
    /// false when the session isn't running, so nothing was typed. Words `fromAfar` go to the
    /// session's agent, and never to a shell that is in the terminal now.
    @discardableResult
    func sendText(_ text: String, to id: UUID, submit: Bool, fromAfar: Bool = false) -> Bool {
        if usesGemini(id), fromAfar || !TerminalPeek.shared.tabs.contains(id) {
            return submit && gemini[id]?.submit(text) == true
        }
        guard let view = terminals[id], !(runtime[id]?.exited ?? true), !inputDialogOpen(id) else { return false }
        if submit, runtime[id]?.statusKind == "interrupted" {
            // Let a new prompt open immediately, before turn/started arrives.
            update(id) { $0.statusKind = nil }
        }
        if submit, sendToCodex(text, id) { return true }
        if submit, runtime[id]?.provider == .claude {
            PromptDelivery.shared.type(text, to: id, in: self, fromAfar: fromAfar)
            return true
        }
        if fromAfar { return false }
        if submit, meetsCodexMenu(text, id) { keep(text, id, saying: Self.codexAsks); return true }
        view.paste(text)
        if submit {
            let generation = view.interruptGeneration
            let stillReady = { [weak self, weak view] in
                guard let self, let view, self.terminal(ifRunning: id) === view,
                      view.interruptGeneration == generation, !self.inputDialogOpen(id) else { return false }
                return true
            }
            // A beat later, so the program has taken the paste before Return arrives.
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.15) { [weak view] in
                guard let view, stillReady() else { return }
                view.send(txt: "\r")
                Timing.mark("return", id)
            }
            // Codex's TUI, when it was busy and read the paste and the Return together, takes the
            // Return as a line break inside the paste, and the prompt sits in its input box; the
            // next prompt would then be typed onto it. If it's still there a moment later, press
            // Return again.
            if runtime[id]?.provider == .codex {
                let head = Self.inputHead(of: text)
                DispatchQueue.main.asyncAfter(deadline: .now() + 1.0) { [weak view] in
                    guard let view, stillReady(), Self.inputHolds(head, in: view.lastLines(12)) else { return }
                    view.send(txt: "\r")
                    guard text.hasPrefix("/") else { return }
                    // Codex leaves a command it doesn't know, or can't run now, in its box, where
                    // the next one would be typed onto it.
                    DispatchQueue.main.asyncAfter(deadline: .now() + 0.6) { [weak view] in
                        guard let view, stillReady(), Self.inputHolds(head, in: view.lastLines(12)) else { return }
                        // Its cursor can be at either end: ⌃U clears a line up to it and then joins
                        // the one above, ⌃K the same the other way.
                        let lines = text.split(omittingEmptySubsequences: false, whereSeparator: \.isNewline).count
                        view.send(txt: ["\u{15}", "\u{0b}"].map { String(repeating: $0, count: 2 * lines) }.joined())
                        self.keep(text, id, saying: "Codex didn't take \(text.prefix { !$0.isWhitespace }). It's back in the box.")
                    }
                }
            }
        }
        return true
    }

    /// Sends a message, and says whether it got there: something Claude Code asks, or that is
    /// written in its prompt already, can keep it out.
    func submit(_ text: String, to id: UUID, fromAfar: Bool = false) async -> Bool {
        guard runtime[id]?.provider == .claude, terminal(ifRunning: id) != nil, !inputDialogOpen(id) else { return sendText(text, to: id, submit: true, fromAfar: fromAfar) }
        return await PromptDelivery.shared.type(text, to: id, in: self, fromAfar: fromAfar).value == .sent
    }

    /// Puts text where the session's next message is written, for the user to read and send.
    /// False when there is no such place now.
    @discardableResult
    func draft(_ text: String, to id: UUID) -> Bool {
        guard SessionViewMode.showsTranscript(id, store: self), !TerminalPeek.shared.tabs.contains(id) else {
            // Without bracketed paste a shell would run the lines as commands.
            return acceptsBracketedPaste(id) && sendText(text, to: id, submit: false)
        }
        PastedText.remember(text)
        PromptShelf.shared.reuse(text, in: id)
        return true
    }

    /// Hands a message to Codex's app-server, which says whether it took it. false for what has
    /// to be typed: Codex's own commands, and a session without that connection.
    private func sendToCodex(_ text: String, _ id: UUID) -> Bool {
        let codex = CodexManager.shared
        guard runtime[id]?.provider == .codex, codex.canSend(id), !CodexPrompt.needsTerminal(text) else { return false }
        let message = CodexManager.Message(id: SessionTranscript.newMessageID(), text: text)
        if Self.asksAboutPlan(screenLines(id, count: 24)) { sendKeys("\u{1b}", to: id) }
        Task {
            // The conversation shows it by now.
            TranscriptModels.shared.existing(id)?.nameEcho(text, message.id)
            do { try await codex.send(message, tabID: id) } catch {
                // Never sent a second time: it may have arrived when the answer to it was lost.
                if case CodexError.timeout = error { returnFromCodex([message], id, certain: false) }
                else { returnFromCodex([message], id, saying: "Not sent. " + error.localizedDescription) }
            }
        }
        return true
    }

    static let codexAsks = "Something is open in Codex's terminal. Answer or close it, then send again."

    /// Whether `text` would be typed at something Codex has open in its terminal, like "Implement
    /// this plan?": it is lost there, and the Return after it takes the row the list stands on.
    func meetsCodexMenu(_ text: String, _ id: UUID) -> Bool {
        guard runtime[id]?.provider == .codex, CodexPrompt.needsTerminal(text) || !CodexManager.shared.canSend(id) else { return false }
        return Self.coversCodexBox(screenLines(id, count: ClaudeScreen.dialogLines))
    }

    /// Whether the list on Codex's screen asks what to do with its plan. Any message answers that;
    /// left open, it would stand in the way of the next command.
    nonisolated static func asksAboutPlan(_ lines: [String]) -> Bool {
        coversCodexBox(lines) && lines.contains { $0.contains("Implement this plan?") }
    }

    /// What Codex's terminal can't take now goes back to the message box.
    private func keep(_ text: String, _ id: UUID, saying why: String) {
        let message = CodexManager.Message(id: SessionTranscript.newMessageID(), text: text)
        TranscriptModels.shared.existing(id)?.nameEcho(text, message.id)
        returnFromCodex([message], id, saying: why)
    }

    /// Messages Codex didn't take, or took and never read, go back to the session's message box,
    /// on screen or not. One it may have read stays in the conversation for now.
    func returnFromCodex(_ messages: [CodexManager.Message], _ id: UUID, certain: Bool = true, saying reason: String? = nil) {
        guard let tab = tab(id) else { return }
        var why = "Codex didn't confirm your message. Check the conversation before sending it again."
        if certain {
            TranscriptModels.shared.existing(id)?.dismissEchoes(messages.map(\.id))
            let text = messages.map { Handoffs.returned($0.text, id) }.filter { !$0.isEmpty }.joined(separator: "\n\n")
            if !text.isEmpty { ComposeDrafts.giveBack(text, to: id) }
            why = reason ?? (messages.count == 1 ? "Codex stopped before it read your message. It's back in the box."
                                                 : "Codex stopped before it read your messages. They're back in the box.")
        }
        PromptDelivery.shared.say(why, id, lasts: true)
        if selectedTabID != id { Notices.shared.post("Codex didn't take a message", detail: tab.name + ": " + why, isError: true) }
    }

    func inputDialogOpen(_ id: UUID) -> Bool {
        guard let rt = runtime[id] else { return false }
        if rt.hasInputDialog { return true }
        if rt.provider == .codex {
            return CodexManager.shared.question(for: id)?.blocking == true || CodexManager.shared.approval(for: id) != nil
        }
        return rt.provider == .claude && dialogOnScreen(id)
    }

    /// The start of a prompt's first line, enough to recognise it on the screen.
    nonisolated static func inputHead(of text: String) -> String {
        String((text.split(whereSeparator: \.isNewline).first ?? "").prefix(24)).trimmingCharacters(in: .whitespaces)
    }

    /// Whether Codex's input box, the last screen line starting with › (» at its highest effort),
    /// still holds the prompt.
    nonisolated static func inputHolds(_ head: String, in lines: [String]) -> Bool {
        guard head.count >= 3, let box = lines.last(where: { $0.hasPrefix("›") || $0.hasPrefix("»") }) else { return false }
        return box.contains(head)
    }

    /// The last lines on the session's screen, for views that need to see what the program asks.
    func screenLines(_ id: UUID, count: Int = 12) -> [String] {
        terminals[id]?.lastLines(count) ?? []
    }

    /// How much output the session has had; it changes whenever something new reached the
    /// screen. Pollers compare it with the value they last read at. nil without a terminal.
    func outputGeneration(_ id: UUID) -> UInt64? {
        terminals[id]?.outputGeneration
    }

    /// Raw keys to the program in the session, such as an arrow key or Return.
    func sendKeys(_ keys: String, to id: UUID) {
        if usesGemini(id), keys == "\u{1b}", !TerminalPeek.shared.tabs.contains(id) { gemini[id]?.cancel(); return }
        guard let view = terminals[id], !(runtime[id]?.exited ?? true) else { return }
        view.send(txt: keys)
    }

    /// Whether the program in the session takes a paste as one block, without acting on its newlines.
    func acceptsBracketedPaste(_ id: UUID) -> Bool {
        terminals[id]?.terminalInputStateSnapshot()?.bracketedPasteMode == true
    }

    /// Only inspect a live, blocked tool dialog. The agent may finish drawing it
    /// after reporting the blocked state. Typed Codex requests always win.
    func screenPermission(_ id: UUID) -> PermissionRequest? {
        guard let rt = runtime[id], !rt.exited, rt.awaitsPermission, let view = terminals[id] else { return nil }
        var snapshot = PermissionSnapshot(terminal: ObjectIdentifier(view), generation: view.outputGeneration, stamp: rt.lastActivity)
        let lines = view.permissionLines()
        guard view.outputGeneration == snapshot.generation else { return nil }
        switch rt.provider {
        case .claude:
            snapshot.prompt = ClaudePermissionMenu.prompt(lines)
            snapshot.asks = ClaudePermissionMenu.request(lines)
            snapshot.command = ClaudePermissionMenu.command(lines)
            snapshot.reason = ClaudePermissionMenu.reason(lines)
            snapshot.timeLeft = ClaudePermissionMenu.timeLeft(lines)
            return .claude(detail: rt.statusDetail, snapshot: snapshot, once: ClaudePermissionMenu.once(lines),
                           extended: ClaudePermissionMenu.additional(lines))
        case .codex:
            let manager = CodexManager.shared
            guard rt.statusKind == "approval", rt.agentConnected, manager.isConnected(id),
                  manager.approval(for: id) == nil, manager.question(for: id) == nil,
                  let menu = CodexPermissionMenu(lines: lines) else { return nil }
            return .codexMenu(menu, snapshot)
        default: return nil
        }
    }

    /// An arrow key stops the time after which Claude Code refuses a request by itself. It only
    /// moves the highlight in its menu.
    func keepWaiting(_ id: UUID) {
        guard let view = terminals[id], ClaudePermissionMenu.timeLeft(view.permissionLines()) != nil else { return }
        sendKeys("\u{1b}[A", to: id)
    }

    /// Use the exact request which supplied the visible buttons. An agent may
    /// advance, disconnect or switch providers while the user is reviewing the choices.
    /// With a denial Claude Code can be told what to do instead; it then goes on with that.
    /// Allowed `fromAfar`, a command may run, and what it wants of omux is still asked: a phone may
    /// not allow all of that.
    func answerPermission(_ id: UUID, request: PermissionRequest, choice: PermissionChoice, saying words: String? = nil, fromAfar: Bool = false) -> Bool {
        guard passOn(choice, to: request, of: id, saying: words) else { return false }
        if case .shell = request { return true }
        if choice == .allow, !fromAfar { ShellGate.shared.allowed(request.detail, from: id) }
        return true
    }

    private func passOn(_ choice: PermissionChoice, to request: PermissionRequest, of id: UUID, saying words: String?) -> Bool {
        guard let rt = runtime[id], !rt.exited, rt.awaitsPermission else { return false }
        switch request {
        case let .shell(asked):
            return ShellGate.shared.answer(asked.id, choice, from: id, in: self)
        case let .claudeCode(asked):
            guard rt.provider == .claude, let link = ClaudeHooks.shared.existing(id), link.request?.id == asked.id else { return false }
            let onScreen = rt.statusState == .blocked && asked.isOnScreen(rt.statusDetail, command: screenPermission(id)?.snapshot?.command)
            switch choice {
            case .allow: return link.answer(asked.id, .allow(permissions: nil, answers: nil), onScreen: onScreen)
            case .deny:
                let refusal: Refusal = words.map { .saying($0) } ?? (asked.agent == nil ? .tool : .agentTool)
                return link.answer(asked.id, refusal.decision, onScreen: onScreen)
            case .other(let option):
                guard let rule = asked.rules.first(where: { String($0.id) == option }) else { return false }
                return link.answer(asked.id, .allow(permissions: Data("[".utf8) + rule.update + Data("]".utf8), answers: nil), onScreen: onScreen)
            }
        case let .gemini(approval):
            guard rt.provider == .gemini, let session = gemini[id], session.approvals.first?.id == approval.id else { return false }
            switch choice {
            case .allow, .deny:
                let option = approval.single(choice == .allow ? "allow_once" : "reject_once")
                if choice == .deny || option != nil { session.answer(approval.id, option: option?.id) }
            case .other(let option): session.answer(approval.id, option: option)
            }
        case let .codex(approval):
            guard rt.provider == .codex, CodexManager.shared.approval(for: id) == approval else { return false }
            Task {
                do { try await CodexManager.shared.answer(approval, tabID: id, choice: choice) }
                catch { Self.showError("Couldn't answer Codex", error.localizedDescription) }
            }
        case let .codexMenu(menu, snapshot):
            guard case let .codexMenu(current, live) = screenPermission(id), snapshot == live, menu == current,
                  case let .other(option) = choice, let key = current.options.first(where: { $0.id == option })?.keys,
                  let view = terminals[id], view.outputGeneration == live.generation else { return false }
            view.send(txt: key)
        case let .claude(detail, snapshot, once, extended):
            guard rt.provider == .claude, rt.statusDetail == detail, rt.lastActivity == snapshot.stamp,
                  let view = terminals[id], ObjectIdentifier(view) == snapshot.terminal else { return false }
            let generation = view.outputGeneration
            let lines = view.permissionLines()
            guard snapshot.isCurrent(generation: generation, lines: lines) else { return false }
            let keys: String
            switch choice {
            case .allow:
                guard let once, ClaudePermissionMenu.once(lines) == once else { return false }
                keys = once
            case .deny: keys = "\u{1b}"
            case .other(let id):
                guard extended.contains(where: { $0.id == id }),
                      let digit = ClaudePermissionMenu.keys(for: id, in: lines) else { return false }
                keys = digit
            }
            guard view.outputGeneration == generation else { return false }
            view.send(txt: keys)
        }
        return true
    }

    /// What the agent asks on its screen, in the place of its prompt box.
    func screenDialog(_ id: UUID) -> ClaudeScreen.Dialog? {
        let lines = screenLines(id, count: ClaudeScreen.dialogLines)
        return runtime[id]?.provider == .codex ? ClaudeScreen.codexDialog(lines) : ClaudeScreen.dialog(lines)
    }

    /// Types one of the agent's own commands and shows its terminal, where the page it opens stands.
    func openInTerminal(_ command: String, _ id: UUID) {
        guard let rt = runtime[id], let agent = rt.provider, agent != .gemini, command.hasPrefix("/"), !command.contains(" ") else { return }
        // To the shell it would be a program.
        guard TranscriptPanel.takesInput(rt), !agentIsGone(id) else {
            PromptDelivery.shared.flash("\(agent.label) isn’t running here yet. It starts with your next message.", id, for: 6)
            return
        }
        let isCovered = meetsCodexMenu(command, id)
        if isCovered { PromptDelivery.shared.flash(Self.codexAsks, id, for: 6) }
        guard isCovered || sendText(command, to: id, submit: true) else { return }
        DispatchQueue.main.asyncAfter(deadline: .now() + (isCovered ? 0 : 0.4)) { TerminalPeek.shared.show(id, store: self, automatic: true) }
    }

    /// Whether Claude Code has a dialog on the screen that takes Return as its answer: the
    /// model or effort switch, or the trust question. Its status doesn't say so.
    func dialogOnScreen(_ id: UUID) -> Bool {
        Self.showsDialog(screenLines(id, count: ClaudeScreen.dialogLines))
    }

    nonisolated static func showsDialog(_ lines: [String]) -> Bool {
        if ClaudeScreen.dialog(lines) != nil { return true }
        // Drawn in a way that can't be read: known by its words, unless the prompt box is there and
        // the words are only part of the conversation.
        let text = lines.joined(separator: "\n")
        return (text.contains(ClaudeScreen.switchModel) || text.contains(ClaudeScreen.changeEffort) || text.localizedCaseInsensitiveContains(ClaudeScreen.trustFolder))
            && !ClaudeScreen.showsPrompt(lines)
    }

    /// Moves to an answer of what the agent asks and takes it, looking at the screen after each
    /// step: Return only goes to the answer that was meant. False when the question is gone.
    func answerDialog(_ dialog: ClaudeScreen.Dialog, option: Int, in id: UUID) async -> Bool {
        func now() -> ClaudeScreen.Dialog? {
            guard let now = screenDialog(id), now.title == dialog.title, now.options == dialog.options else { return nil }
            return now
        }
        for _ in 0..<(dialog.options.count * 2 + 2) {
            guard let current = now() else { return false }
            if current.selected == option { sendKeys("\r", to: id); return true }
            sendKeys(current.selected < option ? "\u{1b}[B" : "\u{1b}[A", to: id)
            for _ in 0..<10 {
                try? await Task.sleep(for: .milliseconds(40))
                if now()?.selected != current.selected { break }
            }
        }
        return false
    }

    /// Answers what an MCP server asks through Claude Code. Its dialog in the terminal is closed
    /// with Esc; Claude Code then asks omux whether that answer stands, and gets this one instead.
    func answerForm(_ form: ClaudeForm, accept: Bool, in id: UUID) {
        let link = ClaudeHooks.shared.link(id)
        guard link.form === form, !form.sending, let request = form.form else { return }
        var content: [String: Any]?
        if accept {
            guard let values = form.formContent() else { return }
            content = values
        }
        form.error = nil
        form.sending = true
        Task { @MainActor in
            let answered = await link.answer(form, with: ClaudeHook.form(accept: content)) {
                ClaudeScreen.dialog(asking: request.message, screenLines(id, count: ClaudeScreen.dialogLines))
            } escape: { sendKeys("\u{1b}", to: id) }
            switch answered {
            case .taken: if accept, let page = request.url { NSWorkspace.shared.open(page) }
            case .stillOpen:
                form.sending = false
                form.error = "Claude Code didn’t take the answer. Answer it in the terminal."
            case .lost: PromptDelivery.shared.say("Your answer didn’t reach \(form.server). Ask Claude to try again.", id, lasts: true)
            }
        }
    }

    /// Whether an agent that is starting asks something before it takes a message.
    nonisolated static func asksFirst(_ lines: [String], provider: SessionProvider) -> Bool {
        provider == .codex ? showsChoice(lines) : showsDialog(lines)
    }

    /// Codex's own `›`. Not `❯`: many shell prompts start with that, and one is on the screen
    /// while Codex is still coming up.
    nonisolated static func showsCodexComposer(_ lines: [String]) -> Bool {
        showsComposer(lines.filter { $0.drop { $0 == " " || $0 == "\u{a0}" }.hasPrefix("›") })
    }

    /// Codex's "Update ran successfully! Please restart Codex." on its way out.
    nonisolated static func asksForRestart(_ lines: [String]) -> Bool {
        lines.contains { $0.localizedCaseInsensitiveContains("restart Codex") }
    }

    /// Claude Code's `❯` or Codex's `›` input box, at the start of a line.
    nonisolated static func showsComposer(_ lines: [String]) -> Bool {
        lines.contains { line in
            let text = line.drop { $0 == " " || $0 == "\u{a0}" }
            return (text.hasPrefix("❯") || text.hasPrefix("›")) && !isChoice(text)
        }
    }

    /// A numbered choice with the cursor on it, "› 1. Try new model": a question Codex asks
    /// before its input box is there. Text typed at it is lost, and its Return answers.
    nonisolated static func showsChoice(_ lines: [String]) -> Bool {
        lines.contains { isChoice($0.drop { $0 == " " || $0 == "\u{a0}" }) }
    }

    /// Whether a list or a page stands where Codex's input box was. Its last line with a mark is a
    /// choice then, not one further up, which can be a message, or its last lines say how to leave.
    nonisolated static func coversCodexBox(_ lines: [String]) -> Bool {
        if let marked = lines.last(where: { $0.drop { $0 == " " || $0 == "\u{a0}" }.first.map("❯›»".contains) ?? false }), showsChoice([marked]) { return true }
        return lines.filter { !$0.allSatisfy(\.isWhitespace) }.suffix(3).contains { $0.range(of: #"\besc (close|back|to go back|cancel|exit|clear|dismiss)\b"#, options: .regularExpression) != nil }
    }

    private nonisolated static func isChoice(_ text: Substring) -> Bool {
        text.range(of: #"^[›❯][ \u{a0}]*\d+\. "#, options: .regularExpression) != nil
    }
}
