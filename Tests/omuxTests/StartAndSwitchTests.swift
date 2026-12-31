import XCTest
@testable import omux
@testable import OmuxCore

@MainActor
final class StartAndSwitchTests: XCTestCase {
    private let switchDialog = ["❯ /model sonnet", "", "▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔", "  Switch model?", "", "  Your next response will be slower and use more tokens", "",
                                "  ❯ 1. Yes, switch to Sonnet 5.6", "    2. No, go back", "", "  enter to confirm · esc to cancel"]
    private let prompt = ["● Done", "", "────────────────────", "❯\u{a0}", "────────────────────", "  ? for shortcuts"]

    /// Screens of Claude Code 2.1.358, as they were.
    private func screens() throws -> [String: [String]] {
        let file = URL(fileURLWithPath: #filePath).deletingLastPathComponent().appendingPathComponent("Fixtures/claude-dialogs.json")
        return try JSONDecoder().decode([String: [String]].self, from: Data(contentsOf: file))
    }

    func testWhatClaudeCodeAsksIsReadOffItsScreen() throws {
        let screens = try screens()
        let read = screens.compactMapValues { ClaudeScreen.dialog($0) }
        XCTAssertEqual(Set(read.keys), Set(screens.keys))
        XCTAssertEqual(read["trust"], .init(title: "Trust this folder?", text: ["/Users/me/code/app", "Files here can run code without asking. Learn more: https://code.claude.com/docs/en/permissions"],
                                            options: ["No, exit", "Yes, I trust this folder"], selected: 0))
        XCTAssertEqual(read["apiKey"]?.title, "Detected a custom API key in your environment")
        XCTAssertEqual(read["apiKey"]?.options, ["Yes", "No (recommended)"])
        XCTAssertEqual(read["apiKey"]?.selected, 1)
        XCTAssertEqual(read["bypass"]?.options, ["No, exit", "Yes, I accept"])
        XCTAssertEqual(read["bypass"]?.text.count, 3)
        XCTAssertEqual(read["theme"]?.title, "Choose the text style that looks best with your terminal")
        XCTAssertEqual(read["theme"]?.text, ["To change this later, run /theme"])
        XCTAssertEqual(read["theme"]?.options.count, 7)
        XCTAssertEqual(read["theme"]?.options.first, "Auto (match terminal)")
        XCTAssertEqual(read["autoDefault"]?.title, "Make auto mode your default permission mode?")
        XCTAssertEqual(read["autoDefault"]?.options, ["Yes, set auto mode as my default permission mode", "No, keep accept edits"])
        XCTAssertEqual(read["switchModel"]?.title, "Switch model?")
        XCTAssertEqual(read["switchModel"]?.options, ["Yes, switch to Sonnet 5.6", "No, go back"])
        // Keys instead of answers, in Claude Code's words.
        XCTAssertEqual(read["autoCheck"]?.keys, [.init(send: "\r", label: "Stay in auto mode"), .init(send: "\u{1b}[Z", label: "Leave for accept edits mode and stop"), .init(send: "\u{1b}", label: "Cancel")])
        XCTAssertEqual(read["autoCheck"]?.text.first, "Auto mode's safety check runs on the server. Your requests go through 127.0.0.1:8850, and the check isn't getting through.")
        XCTAssertEqual(read.filter(\.value.needsTerminal).map(\.key), ["config"])
        // Nothing is typed at any of them, and none passes for the prompt box.
        for (name, screen) in screens {
            XCTAssertTrue(Store.showsDialog(screen), name)
            XCTAssertTrue(Store.asksFirst(screen, provider: .claude), name)
            XCTAssertFalse(ClaudeScreen.showsPrompt(screen), name)
        }
    }

    /// The way out comes first. The answer Claude Code has its cursor on goes ahead, unless that is the way out.
    func testTheAnswersOnACard() throws {
        let read = try screens().compactMapValues { ClaudeScreen.dialog($0) }
        func card(_ name: String) throws -> [String] {
            let dialog = try XCTUnwrap(read[name])
            XCTAssertEqual(dialog.answers.map(\.index).sorted(), Array(dialog.options.indices), name)
            return dialog.answers.map { "\($0.kind) \(dialog.options[$0.index])" }
        }
        XCTAssertEqual(try card("switchModel"), ["ghost No, go back", "primary Yes, switch to Sonnet 5.6"])
        XCTAssertEqual(try card("trust"), ["secondary No, exit", "secondary Yes, I trust this folder"])
        XCTAssertEqual(try card("apiKey"), ["secondary No (recommended)", "secondary Yes"])
        XCTAssertEqual(try card("bypass"), ["secondary No, exit", "secondary Yes, I accept"])
        let hooks = ClaudeScreen.Dialog(title: "Hooks need review", options: ["Review hooks", "Trust all and continue", "Continue without trusting"], selected: 0)
        XCTAssertEqual(hooks.answers.map(\.index), [1, 2, 0])
        XCTAssertEqual(hooks.answers.map(\.kind), [.secondary, .secondary, .primary])
    }

    func testClaudeCodesOwnPagesAreALinkOfTwoWords() {
        let page = "https://code.claude.com/docs/en/permissions"
        let text = ClaudeScreen.written("Files here can run code without asking. Learn more: \(page)")
        XCTAssertEqual(String(text.characters), "Files here can run code without asking. Learn more")
        XCTAssertEqual(text.runs.compactMap(\.link), [URL(string: page)])
        // Where any other address leads is there to be read, and so is one that broke in two.
        for text in ["Learn more: https://code.claude.com.example.org/docs", "Learn more: https://example.org/claude.com/x", "Learn more: https://code.claude.com/docs/en/ permissions",
                     "Learn more: http://code.claude.com/docs", "No link here"] {
            XCTAssertEqual(String(ClaudeScreen.written(text).characters), text)
            XCTAssertTrue(ClaudeScreen.written(text).runs.allSatisfy { $0.link == nil }, text)
        }
    }

    /// Codex 0.180 asks before its input box is there, below the command that started it.
    func testWhatCodexAsksAtItsStartIsReadToo() throws {
        let hooks = ["studio % codex resume --remote 'ws://127.0.0.1:62280' --no-alt-screen", "", "  Hooks need review", "  1 hook is new or changed.",
                     "  Hooks can run outside the sandbox after you trust them.", "", "", "› 1. Review hooks", "  2. Trust all and continue",
                     "  3. Continue without trusting (hooks won't run)", "", "  enter confirm · esc skip", "", ""]
        XCTAssertEqual(ClaudeScreen.codexDialog(hooks), .init(title: "Hooks need review", text: ["1 hook is new or changed. Hooks can run outside the sandbox after you trust them."],
                                                              options: ["Review hooks", "Trust all and continue", "Continue without trusting (hooks won't run)"], selected: 0))
        let folder = ["> You are in /p", "", "  Do you trust the contents of this directory? Working with untrusted contents", "  comes with higher risk.", "",
                      "  1. Yes, continue", "› 2. No, quit", "", "  Press enter to continue"]
        XCTAssertEqual(ClaudeScreen.codexDialog(folder), .init(title: "Do you trust the contents of this directory?", text: ["Working with untrusted contents comes with higher risk."],
                                                               options: ["Yes, continue", "No, quit"], selected: 1))
        // Neither what was sent, nor its input box, nor a page of its own.
        XCTAssertNil(ClaudeScreen.codexDialog(["› 1. fix the build", "", "• Done", "", "› Ask Codex to do anything"]))
        XCTAssertNil(ClaudeScreen.codexDialog(["  Hooks", "", "› Stop      1    0   1", "", "  t trust all · enter review · esc close"]))
        XCTAssertNil(ClaudeScreen.codexDialog(["❯ codex", ""]))
    }

    /// It was only to be seen in the terminal, with the session looking idle.
    func testAQuestionAtTheStartMarksTheSession() {
        for provider in [SessionProvider.claude, .codex] {
            var session = TabRuntime(provider: provider, statusState: provider == .codex ? .idle : nil)
            session.asks = .start("Hooks need review")
            XCTAssertEqual(session.shownState, .blocked)
            XCTAssertTrue(session.needsDecision)
            XCTAssertFalse(session.awaitsPermission)
            XCTAssertEqual(session.statusLine(showFolder: false), "Needs you · Hooks need review")
            session.started(provider, in: nil)
            XCTAssertNil(session.shownState)
        }
    }

    func testThePromptBoxIsNoQuestion() {
        let asked = ["❯ 1. fix the build", "  2. run the tests", ""] + prompt
        XCTAssertNil(ClaudeScreen.dialog(asked))
        XCTAssertTrue(ClaudeScreen.showsPrompt(asked))
        XCTAssertNil(ClaudeScreen.dialog(["────────────────────", "❯ 1. fix the build", "  2. run the tests", "────────────────────", "  esc to interrupt"]))
        XCTAssertNil(ClaudeScreen.dialog(["────────────────────", "❯ write a", "  second line", "────────────────────", "  ⏵⏵ accept edits on (shift+tab to cycle) · esc to interrupt"]))
        XCTAssertNil(ClaudeScreen.dialog(prompt))
        XCTAssertNil(ClaudeScreen.dialog([]))
        XCTAssertNil(ClaudeScreen.dialog(["────────────────────", "❯\u{a0}", "────────────────────", "me@mac proj %"]))
        XCTAssertNil(ClaudeScreen.dialog(["❯ ls", "a.txt", "me@mac proj %"]))
        // An answer that says "Press esc to close it" is still an answer.
        XCTAssertNil(ClaudeScreen.dialog(["⏺ Press esc to close it."] + prompt))
    }

    func testAMessageGoesAsSoonAsTheAgentTakesIt() {
        // A question can cover the prompt a moment after Claude Code says it is up.
        XCTAssertNil(PromptDelivery.Look(provider: .claude, announced: 0.1, promptFor: 0.1).wait)
        XCTAssertEqual(PromptDelivery.Look(provider: .claude, announced: 0.3, promptFor: 0.25).wait, 0)
        XCTAssertNil(PromptDelivery.Look(provider: .claude, announced: 1).wait)
        XCTAssertEqual(PromptDelivery.Look(provider: .claude, announced: 3.1).wait, 0)
        XCTAssertEqual(PromptDelivery.Look(provider: .claude, reports: true).wait, 1)
        XCTAssertNil(PromptDelivery.Look(provider: .claude).wait)
        XCTAssertNil(PromptDelivery.Look(provider: .claude, promptFor: 4).wait)
        XCTAssertEqual(PromptDelivery.Look(provider: .claude, promptFor: 5).wait, 0)
        XCTAssertEqual(PromptDelivery.Look(provider: .codex, promptFor: 0.1).wait, 0.3)
        XCTAssertNil(PromptDelivery.Look(provider: .codex).wait)
    }

    func testClaudeCodeSaysWhenItIsUp() async throws {
        let link = ClaudeLink()
        XCTAssertNil(link.startedAt)
        link.receive("SessionStart", ["source": "resume"])
        XCTAssertNotNil(link.startedAt)
        link.expect("hello")
        XCTAssertTrue(link.settling)
        link.receive("UserPromptSubmit", ["prompt": "hello"])
        // Typed right after, the next one would be lost.
        XCTAssertTrue(link.settling)
        try await Task.sleep(for: .milliseconds(600))
        XCTAssertFalse(link.settling)
        link.reset()
        XCTAssertNil(link.startedAt)
    }

    func testAChangeOfModelIsConfirmedAndItsOutcomeRead() {
        XCTAssertTrue(AgentSwitch.asksToChange(switchDialog))
        XCTAssertFalse(AgentSwitch.asksToChange(switchDialog.map { $0.replacingOccurrences(of: "❯ 1.", with: "  1.").replacingOccurrences(of: "  2. No", with: "❯ 2. No") }))
        XCTAssertFalse(AgentSwitch.asksToChange(prompt))
        let before = AgentSwitch.outcomes(["  ⎿  Set model to Opus 5.6"])
        XCTAssertNil(AgentSwitch.outcome(["  ⎿  Set model to Opus 5.6"], since: before))
        let set = AgentSwitch.outcome(["  ⎿  Set model to Opus 5.6", "  ⎿  Set model to Sonnet 5.6 and saved as your default for new sessions"], since: before)
        XCTAssertEqual(set?.changed, true)
        XCTAssertEqual(AgentSwitch.modelName(set?.text ?? ""), "Sonnet 5.6")
        XCTAssertEqual(AgentSwitch.modelName("Set model to Opus 5.6"), "Opus 5.6")
        XCTAssertNil(AgentSwitch.modelName("Set effort level to high (saved as your default for new sessions)"))
        XCTAssertEqual(AgentSwitch.modelName("Set model to Fable 5.2 for this session only"), "Fable 5.2")
        XCTAssertEqual(AgentSwitch.modelName("Set model to Fable 5.2 for"), "Fable 5.2")
        // The same words once more are a new outcome.
        XCTAssertEqual(AgentSwitch.outcome(["  ⎿  Set model to Opus 5.6", "  ⎿  Set model to Opus 5.6"], since: before)?.changed, true)
        XCTAssertEqual(AgentSwitch.outcome(["  ⎿  Kept model as Opus 5.6 (default)"], since: [])?.changed, false)
        let failed = AgentSwitch.outcome(["                Unable to validate model: Connection error."], since: [])
        XCTAssertEqual(failed?.text, "Unable to validate model: Connection error.")
        XCTAssertEqual(AgentSwitch.outcome(["Set effort level to high (saved as your default for new sessions)"], since: [])?.changed, true)
        XCTAssertEqual(AgentSwitch.outcome(["  ⎿  Effort level set to auto"], since: [])?.changed, true)
    }

    /// The button said the last choice made in it, and the next start went back to that one.
    func testWhatIsSetInClaudeCodeItselfIsKept() {
        let tab = TabItem(name: "t")
        let store = Store(testing: [TabGroup(name: "p", tabs: [tab])])
        let link = ClaudeHooks.shared.link(tab.id)
        defer { ClaudeHooks.shared.forget(tab.id) }
        func hear(_ command: String, _ args: String, _ output: String) { AgentSwitch.shared.heard(command, args, output, for: tab.id, in: store) }
        link.receive("Stop", ["model": "claude-opus-5-6", "effort": ["level": "medium"]])
        hear("model", "sonnet", "Set model to `Sonnet 5.6` and saved as your default for new sessions")
        XCTAssertEqual(store.tab(tab.id)?.model, "sonnet")
        XCTAssertNil(link.model, "it ran on that one before")
        // In Claude Code's own menu there are no words behind the command.
        hear("model", "", "Set model to `Opus 5.6` for this session only")
        XCTAssertEqual(store.tab(tab.id)?.model, "claude-opus-5-6")
        hear("model", "", "Set model to `Opus 5.6 (default)` for this session only")
        XCTAssertEqual(store.tab(tab.id)?.model, "default", "it stays the default, also when that is another model")
        hear("model", "", "Set model to `Something else`")
        XCTAssertEqual(store.tab(tab.id)?.model, "default")
        XCTAssertNil(store.tab(tab.id)?.effort)
        // The arrow keys change the effort in that menu.
        hear("model", "", "Set model to `Opus 5.6` and saved as your default for new sessions with `high` effort")
        XCTAssertEqual([store.tab(tab.id)?.model, store.tab(tab.id)?.effort], ["claude-opus-5-6", "high"])
        hear("model", "", "Set model to `Opus 5.6 (default)` for this session only with `low` effort")
        XCTAssertEqual([store.tab(tab.id)?.model, store.tab(tab.id)?.effort], ["default", "low"])
        hear("effort", "", "Set effort level to xhigh (saved as your default for new sessions): Deeper")
        XCTAssertEqual(store.tab(tab.id)?.effort, "xhigh")
        hear("effort", "auto", "Effort level set to auto")
        XCTAssertEqual(store.tab(tab.id)?.effort, "auto")
    }

    func testTheChipShowsWhatClaudeCodeRunsOn() {
        func model(_ own: String?, _ running: String?) -> String? { ComposeBox.claudeModel(own: own, running: running, last: "claude-haiku-5-5") }
        XCTAssertEqual(model("claude-opus-5-6", "claude-opus-4-8"), "claude-opus-4-8", "Claude Code fell back to it")
        XCTAssertEqual(model("claude-opus-5-6", nil), "claude-opus-5-6")
        XCTAssertEqual(model("opusplan", "claude-sonnet-5-6"), "opusplan")
        XCTAssertEqual(model("default", nil), "claude-haiku-5-5")
        XCTAssertEqual(ClaudeModels.shared.full("sonnet").prefix(14), "claude-sonnet-")
        XCTAssertEqual(ClaudeModels.shared.full("claude-opus-4-8"), "claude-opus-4-8")

        func effort(_ own: String?, _ running: String?, _ model: String = "claude-opus-5-6") -> String { ComposeBox.claudeEffort(own: own, running: running, model: model) }
        XCTAssertEqual(effort(nil, nil), "auto")
        XCTAssertEqual(effort("auto", "medium"), "auto", "nobody chose it")
        XCTAssertEqual(effort("auto", "high"), "high")
        XCTAssertEqual(effort("max", nil), "max")
        XCTAssertEqual(effort("xhigh", "high", "claude-opus-4-6"), "high", "it doesn't have that one")
    }

    /// The level saved for all models is for the older ones; each has its own default.
    func testTheSavedEffortOfAModel() {
        let saved = AgentConfig.ClaudeDefaults(effort: "low", effortByModel: ["claude-opus-5-6": "high"])
        XCTAssertEqual(["claude-opus-5-6", "claude-opus-5", "claude-sonnet-5-5", "sonnet"].map { saved.savedEffort(for: $0) }, ["high", "low", nil, nil])
        XCTAssertNil(saved.savedEffort(for: nil))
        for model in ["claude-opus-5-5", "claude-sonnet-5-6", "claude-haiku-5-5", "claude-fable-5-2", "claude-opus-6", "opus"] {
            XCTAssertEqual(AgentConfig.defaultEffort(of: model), "medium", model)
        }
        XCTAssertEqual(["claude-opus-4-7", "claude-opus-4-20250514", "claude-sonnet-5", "claude-fable-5-1"].map { AgentConfig.defaultEffort(of: $0) }, ["xhigh", "high", "high", "high"])
    }

    func testCodexTakesAModelWithoutARestart() throws {
        var settings = try XCTUnwrap(CodexSettings(["model": "gpt-a", "effort": "xhigh"]))
        let plain = AgentSwitch.codexChange(model: "gpt-b", effort: nil, settings: settings)
        XCTAssertEqual(plain["model"] as? String, "gpt-b")
        XCTAssertNil(plain["effort"]); XCTAssertNil(plain["collaborationMode"])
        settings.plan = true
        let planned = AgentSwitch.codexChange(model: "gpt-b", effort: "medium", settings: settings)
        let inner = (planned["collaborationMode"] as? [String: Any])?["settings"] as? [String: Any]
        XCTAssertEqual(inner?["model"] as? String, "gpt-b")
        XCTAssertEqual(inner?["reasoning_effort"] as? String, "medium")
    }

    func testTheLaunchBringsUpAFewAtATimeAndTheOneOnScreenFirst() {
        let ids = (0..<5).map { _ in UUID() }
        XCTAssertEqual(Store.nextToStart(ids, selected: ids[3], coming: 0), ids[3])
        XCTAssertEqual(Store.nextToStart(ids, selected: ids[3], coming: 3), ids[3])
        XCTAssertEqual(Store.nextToStart(ids, selected: UUID(), coming: 2), ids[0])
        XCTAssertNil(Store.nextToStart(ids, selected: nil, coming: 3))
        XCTAssertNil(Store.nextToStart([], selected: ids[0], coming: 0))
    }

    func testWhatAnAgentMissedGoesWithTheNextMessage() throws {
        let id = UUID()
        let file = try XCTUnwrap(Handoffs.write("# Hand-off", for: id))
        defer { try? FileManager.default.removeItem(atPath: file) }
        Handoffs.owe(.init(from: "Claude Code", file: file, returns: false), id, to: .codex)
        // A command isn't the moment, nor is another agent the one to tell.
        XCTAssertEqual(Handoffs.joined("/status", id, to: .codex), "/status")
        XCTAssertEqual(Handoffs.joined("hi", id, to: .claude), "hi")
        let full = Handoffs.joined("add tests", id, to: .codex)
        XCTAssertTrue(SessionTranscript.isHandoffPrompt(full))
        XCTAssertTrue(full.contains(file))
        XCTAssertEqual(SessionTranscript.ownWords(full), "add tests")
        XCTAssertEqual(Handoffs.joined("and more", id, to: .codex), "and more")
        // Never taken, the message comes back as it was written, and the agent is told next time.
        XCTAssertEqual(Handoffs.returned(full, id), "add tests")
        XCTAssertEqual(Handoffs.joined("add tests", id, to: .codex), full)
        XCTAssertEqual(Handoffs.returned("plain", id), "plain")
        let carries = Handoffs.Prompt(from: "Codex", file: file, returns: true).carryingOn(from: "fix the build")
        XCTAssertTrue(carries.hasSuffix(" Then carry on from the last request: fix the build"))
        XCTAssertEqual(SessionTranscript.ownWords(carries), "")
        XCTAssertEqual(Handoffs.returned(carries, UUID()), "fix the build")
        XCTAssertEqual(SessionTranscript.ownWords("plain"), "plain")
    }

    func testANoticeAboutSomethingThatGoesOnStaysWithItsSession() {
        let delivery = PromptDelivery(), a = UUID(), b = UUID()
        delivery.say("Starting…", a, lasts: true)
        delivery.say("Counts from the next turn", b)
        delivery.leftScreen(a); delivery.leftScreen(b)
        XCTAssertEqual(delivery.notice(a), "Starting…")
        XCTAssertNil(delivery.notice(b))
        delivery.binding(a).wrappedValue = nil
        XCTAssertNil(delivery.notice(a))
    }

    /// A choice in the message box is for this session: in Claude Code's own picker it can be,
    /// and typed with a name it would be the default of every new one.
    func testClaudeCodesPickersAreReadFromTheScreen() {
        let wide = """
        ▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔
          Select model
          Your pick is the default for new sessions. For other models, use --model.

            1. Default (recommended)  Use the default model (currently Opus 5.6) ·
                                      $4/$20 per Mtok
          ❯ 2. Opus ✔                 Opus 5.6 · For complex work and everyday tasks ·
                                      $4/$20 per Mtok
            3. Fable                  Fable 5.2 · For your toughest challenges ·
                                      $8/$40 per Mtok

          ◐ Medium effort (default) ←/→ to adjust

          ↑/↓ to navigate · s to use this session only · enter to save · esc to cancel
        """.components(separatedBy: "\n")
        XCTAssertEqual(ClaudeScreen.modelPicker(wide), .init(choices: ["default", "Opus 5.6", "Fable 5.2"], selected: 1))
        let narrow = """
          Select model
            1. Default (recommended)  Use the default model
                                      (currently Opus 5.6)
            2. Opus ✔                 Opus 5.6
          ❯ 3. Fable                  Fable 5.2

          s to use this session only · enter to save · esc to
          cancel
        """.components(separatedBy: "\n")
        XCTAssertEqual(ClaudeScreen.modelPicker(narrow), .init(choices: ["default", "Opus 5.6", "Fable 5.2"], selected: 2))
        XCTAssertNil(ClaudeScreen.modelPicker(Array(wide.dropLast())), "an older version saves every choice")
        XCTAssertNil(ClaudeScreen.modelPicker(["❯ Select model", "1. Default (recommended)  x"]))

        func effort(_ mark: String, _ keys: String = "s to use this session only · enter to save") -> ClaudeScreen.Picker? {
            ClaudeScreen.effortPicker(["  Effort", "", "         Faster                             Smarter", mark + "      Ultracode  off",
                                       "         low     medium     high     xhigh      max      tab to toggle", "", "  ←/→ to adjust · \(keys) · esc to cancel"])
        }
        let levels = ["low", "medium", "high", "xhigh", "max"]
        XCTAssertEqual(effort("         ─▲────────────────────────────────────────"), .init(choices: levels, selected: 0))
        XCTAssertEqual(effort("         ──────────▲───────────────────────────────"), .init(choices: levels, selected: 1))
        XCTAssertEqual(effort("         ────────────────────▲─────────────────────"), .init(choices: levels, selected: 2))
        XCTAssertEqual(effort("         ────────────────────────────────────────▲─", "enter to use this session only"), .init(choices: levels, selected: 4))
        XCTAssertNil(effort("         ──────────▲───────────────────────────────", "enter to save"))
    }
}
