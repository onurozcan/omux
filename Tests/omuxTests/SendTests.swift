import XCTest
@testable import omux
@testable import OmuxCore

final class SendTests: XCTestCase {
    /// A Return Codex took as a line break leaves the prompt in its input box: the last screen
    /// line starting with the prompt mark. A submitted prompt leaves the box empty.
    func testPromptStillInTheInputBoxIsRecognised() {
        let head = Store.inputHead(of: "whats graph engineering\nsecond line")
        XCTAssertEqual(head, "whats graph engineering")
        XCTAssertTrue(Store.inputHolds(head, in: ["› whats graph engineering", "  ? for shortcuts"]))
        XCTAssertFalse(Store.inputHolds(head, in: ["  whats graph engineering", "› ", "  ? for shortcuts"]))
        XCTAssertFalse(Store.inputHolds(head, in: ["Trust this folder?", "  1. Yes"]))
        XCTAssertFalse(Store.inputHolds("ok", in: ["› ok"]))
        XCTAssertTrue(Store.inputHolds("/approvals", in: ["› an earlier message", "» /approvals"]))
    }

    /// Codex updates itself on launch and quits asking for a restart; omux reads that off the
    /// screen. The input box of either agent is a line starting with its prompt mark.
    func testScreenTellsASelfUpdateFromAnInputBox() {
        XCTAssertTrue(Store.asksForRestart(["changed 2 packages in 8s", "", "🎉 Update ran successfully! Please restart Codex.", "onur@mac ~ %"]))
        XCTAssertFalse(Store.asksForRestart(["› ", "  ? for shortcuts"]))
        XCTAssertTrue(Store.showsComposer(["› ", "  ? for shortcuts"]))
        XCTAssertTrue(Store.showsComposer(["──────", "❯ ", "──────"]))
        // Codex's startup questions put the same mark before the chosen answer.
        let question = ["  Codex just got an upgrade.", "› 1. Try new model", "  2. Use existing model"]
        XCTAssertFalse(Store.showsComposer(question))
        XCTAssertTrue(Store.showsChoice(question))
        XCTAssertFalse(Store.showsChoice(["› ", "  ? for shortcuts"]))
        XCTAssertFalse(Store.showsComposer(["Updating Codex via `npm install -g @openai/codex`", "onur@mac ~ %"]))
    }

    /// A list or page Codex has open takes what is typed after it. Otherwise its input box is the
    /// last line with a mark, under messages that can look like a choice.
    func testAListOrPageInCodexsTerminalCoversItsBox() {
        let list = ["› 1. fix the header", "• Updated the plan", "  Implement this plan?", "", "› 1. Yes, implement this plan          Switch to Default and start coding",
                    "  2. Yes, clear context and implement  Fresh thread with this plan", "  3. No, stay in Plan mode             Continue planning with the model"]
        XCTAssertTrue(Store.coversCodexBox(list))
        XCTAssertTrue(Store.coversCodexBox(list + ["", "  Press enter to confirm or esc to go back"]))
        XCTAssertTrue(Store.coversCodexBox(["› hello", "  Session status", "  Model:   gpt-5.5-codex", "", "  ←/→ tabs · ↑/↓/j/k select · c copy all · esc close", ""]))
        XCTAssertTrue(Store.coversCodexBox(["›                    │", "  gpt-5.5-codex      │ +more", "                     │ esc close · ↑/↓ read"]))
        // The last lines of /title, /experimental, /resume, /config and /warnings in 0.180.
        for last in [["  space toggle · ←/→ reorder · enter save · esc cancel"], ["  space toggle · enter save · esc cancel"],
                     [" enter resume   ⌃a archive   esc exit   ⌃c exit   tab focus   ←/→ option", " ⌃o comfy   ⌃t preview   ⌃e exp   ↑/↓ browse"],
                     [" enter resume   ⌃a archive   esc clear   ⌃c exit   tab focus   ←/→ option", " ⌃o comfy   ⌃t preview   ⌃e exp   ↑/↓ browse"],
                     ["  left/right group · / search · enter open · esc clear search/close"], ["  k keep & next · esc dismiss & close · ⌃o copy"]] {
            XCTAssertTrue(Store.coversCodexBox(["› hello", "• Hi"] + last), last[0])
        }
        let footer = ["  gpt-5.5-codex default · ~/work", "  esc again to edit previous message"]
        // The agents under the box: it takes commands.
        XCTAssertFalse(Store.coversCodexBox(["› Ask Codex to do anything", "  gpt-5.5-codex default · ~/work · hello          d · delete   esc · close", "  ← for agents · ? for shortcuts"]))
        XCTAssertFalse(Store.coversCodexBox(["› 1. fix the header", "• Working (1s • esc to interrupt)", "› Ask Codex to do anything"] + footer))
        XCTAssertFalse(Store.coversCodexBox(["› 1. fix the header", "• Press esc back there", "» /status"] + footer))
        XCTAssertFalse(Store.coversCodexBox(["  1. a list in a reply"]))
        XCTAssertFalse(Store.coversCodexBox([]))

        XCTAssertTrue(Store.asksAboutPlan(list))
        XCTAssertFalse(Store.asksAboutPlan(list + ["› Ask Codex to do anything"] + footer), "answered, and only still in sight")
        XCTAssertFalse(Store.asksAboutPlan(["  Select Model and Effort", "› 1. gpt-5.5-codex", "  enter select · esc back"]))
    }

    /// The app-server runs under a shell that follows omux out, so a crash leaves no Codex
    /// behind holding the conversation's writer lock. When one does, the error says what to do.
    func testAppServerFollowsOmuxOut() {
        let command = CodexConnection.watchedCommand("codex app-server --listen ws://127.0.0.1:1", parent: 4242)
        XCTAssertTrue(command.hasPrefix("codex app-server --listen ws://127.0.0.1:1 & child=$!"))
        XCTAssertTrue(command.contains("kill -0 4242"))
        XCTAssertTrue(command.contains("trap 'kill $child"))
        XCTAssertTrue(Store.codexStartFailure(CodexError.server("thread 01a1 already has an active writer")).contains("Another Codex"))
        XCTAssertEqual(Store.codexStartFailure(CodexError.server("no such thread")), CodexError.server("no such thread").localizedDescription)
    }

    func testClaudeDialogsOnTheScreenAreRecognised() {
        XCTAssertTrue(Store.showsDialog(["Switch model?", "", "The conversation is cached…", "  Yes, switch", "  No, go back"]))
        XCTAssertTrue(Store.showsDialog(["Do you trust this folder?", "  1. Yes"]))
        XCTAssertFalse(Store.showsDialog(["● pong7", "", "❯ "]))
        // Talked about in the conversation, with the prompt box below.
        XCTAssertFalse(Store.showsDialog(["● Claude Code asks “Do you trust this folder?”", "", "────────────────────", "❯ ", "────────────────────"]))
    }

    /// The agents animate a spinner in front of the title; the title is what comes after it.
    func testSpinnersAreNotPartOfTheTitle() {
        XCTAssertEqual(Store.cleanTitle("⠙ LocaleSwitcher review | acme-web"), "LocaleSwitcher review | acme-web")
        XCTAssertEqual(Store.cleanTitle("✳ Settings i18n"), "Settings i18n")
        XCTAssertEqual(Store.cleanTitle("Settings i18n"), "Settings i18n")
        XCTAssertEqual(Store.cleanTitle("⋮ LocaleSwitcher review"), "LocaleSwitcher review")
    }

    /// ▶ in a plain shell picks up the folder's newest conversation: by Claude Code's folder
    /// name for the path, newest file first, not an empty one, not one another session holds.
    func testLatestConversationOfAFolder() throws {
        XCTAssertEqual(Store.claudeProjectFolder(for: "/Users/me/Desktop/omux.app/"), "-Users-me-Desktop-omux-app")
        let fm = FileManager.default
        // A project behind a link has the folder's own name, as Claude Code sees it.
        let real = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString), link = real.path + "-link"
        XCTAssertFalse(Store.claudeProjectFolder(for: link).hasPrefix("-private"), "not there yet")
        try fm.createDirectory(at: real, withIntermediateDirectories: true)
        try fm.createSymbolicLink(atPath: link, withDestinationPath: real.path)
        defer { try? fm.removeItem(atPath: link); try? fm.removeItem(at: real) }
        for _ in 0..<2 { XCTAssertEqual(Store.claudeProjectFolder(for: link), ClaudePaths.projectFolder(for: FolderFiles.real(real.path))) }
        XCTAssertTrue(Store.claudeProjectFolder(for: link).hasPrefix("-private"))
        let projects = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString).path
        let folder = projects + "/-Users-me-app"
        try fm.createDirectory(atPath: folder, withIntermediateDirectories: true)
        defer { try? fm.removeItem(atPath: projects) }
        let older = UUID(), newer = UUID(), empty = UUID()
        func write(_ id: UUID, _ text: String, at date: Date) throws {
            let path = folder + "/" + id.uuidString.lowercased() + ".jsonl"
            try text.write(toFile: path, atomically: true, encoding: .utf8)
            try fm.setAttributes([.modificationDate: date], ofItemAtPath: path)
        }
        try write(older, "{}\n", at: Date(timeIntervalSinceNow: -100))
        try write(newer, "{}\n", at: Date(timeIntervalSinceNow: -10))
        try write(empty, "", at: Date())
        try "{}\n".write(toFile: folder + "/agent-notes.jsonl", atomically: true, encoding: .utf8)
        // `claude -p` in a script: `claude --continue` leaves those out, too.
        try write(UUID(), #"{"type":"user","entrypoint":"sdk-cli"}"# + "\n", at: Date())
        XCTAssertEqual(Store.latestClaudeConversation(in: "/Users/me/app", projects: projects), newer)
        XCTAssertEqual(Store.latestClaudeConversation(in: "/Users/me/app", taken: [newer], projects: projects), older)
        XCTAssertNil(Store.latestClaudeConversation(in: "/Users/me/other", projects: projects))
    }

    /// A project moves to the top of the sidebar when its agent starts a turn: as it comes up,
    /// or going to work after a prompt or an answered permission. Not on every status tick.
    func testAProjectIsPutToWorkWhenItsAgentStartsATurn() {
        XCTAssertTrue(Store.startsTurn(from: nil, to: .idle))
        XCTAssertTrue(Store.startsTurn(from: .idle, to: .working))
        XCTAssertTrue(Store.startsTurn(from: .done, to: .working))
        XCTAssertTrue(Store.startsTurn(from: .blocked, to: .working))
        XCTAssertFalse(Store.startsTurn(from: .working, to: .working))
        XCTAssertFalse(Store.startsTurn(from: .working, to: .blocked))
        XCTAssertFalse(Store.startsTurn(from: .working, to: .done))
        XCTAssertFalse(Store.startsTurn(from: .done, to: nil))
    }

    /// The compose box offers Claude Code's own commands, /remote-control among them, and
    /// what installed plugins add, under the names Claude Code gives those.
    func testTheCommandListHasRemoteControlAndPluginCommands() throws {
        XCTAssertTrue(CommandIndex.claude.contains { $0.name == "remote-control" })
        XCTAssertEqual(Set(CommandIndex.claude.map(\.name)).count, CommandIndex.claude.count, "no command listed twice")
        XCTAssertTrue(Set(CommandIndex.claude.map(\.name)).isDisjoint(with: ["vim", "todos", "pr-comments"]), "Claude Code has these no more")

        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("omux-plugins-" + UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: dir) }
        for path in ["mine/commands/git", "mine/skills/deploy", "theirs/commands"] {
            try FileManager.default.createDirectory(at: dir.appendingPathComponent(path), withIntermediateDirectories: true)
        }
        try "x".write(to: dir.appendingPathComponent("mine/commands/git/commit.md"), atomically: true, encoding: .utf8)
        try "x".write(to: dir.appendingPathComponent("mine/skills/deploy/SKILL.md"), atomically: true, encoding: .utf8)
        try "x".write(to: dir.appendingPathComponent("theirs/commands/audit.md"), atomically: true, encoding: .utf8)
        let registry: [String: Any] = ["version": 2, "plugins": [
            "mine@market": [["scope": "user", "installPath": dir.appendingPathComponent("mine").path]],
            "theirs@market": [["scope": "project", "projectPath": "/work/other", "installPath": dir.appendingPathComponent("theirs").path]],
        ]]
        let file = dir.appendingPathComponent("installed_plugins.json")
        try JSONSerialization.data(withJSONObject: registry).write(to: file)
        XCTAssertEqual(CommandIndex.pluginCommands(project: "/work/app", registry: file.path).map(\.name), ["mine:git:commit", "mine:deploy"])
        XCTAssertEqual(CommandIndex.pluginCommands(project: "/work/other/sub", registry: file.path).map(\.name).sorted(), ["mine:deploy", "mine:git:commit", "theirs:audit"])
    }

    func testAProjectIsActivatedByAFreshStartOrAfterAnHour() {
        let now = Date()
        // No turn on record: the first one activates, whatever is up.
        XCTAssertTrue(Store.activates(agentUp: true, lastTurn: nil, now: now))
        // Prompting a project whose agent is up, minutes after its last turn, doesn't.
        XCTAssertFalse(Store.activates(agentUp: true, lastTurn: now.addingTimeInterval(-600), now: now))
        // Starting the agent afresh does, even right away.
        XCTAssertTrue(Store.activates(agentUp: false, lastTurn: now.addingTimeInterval(-60), now: now))
        // Coming back after an hour does, with the agent still sitting at its prompt.
        XCTAssertTrue(Store.activates(agentUp: true, lastTurn: now.addingTimeInterval(-3601), now: now))
    }

    func testPagesOpenInTheBrowser() {
        XCTAssertTrue(Store.opensInBrowser(URL(fileURLWithPath: "/p/site/index.html")))
        XCTAssertTrue(Store.opensInBrowser(URL(fileURLWithPath: "/p/Report.HTM")))
        XCTAssertFalse(Store.opensInBrowser(URL(fileURLWithPath: "/p/site/style.css")))
        XCTAssertFalse(Store.opensInBrowser(URL(fileURLWithPath: "/p/notes.md")))
    }

    func testAPinnedProjectJoinsAfterTheOnesPinnedBefore() {
        // Nothing active: the first project started goes to the top.
        XCTAssertEqual(Store.offsetJoiningActive(from: 2, afterLastActive: nil), 0)
        XCTAssertNil(Store.offsetJoiningActive(from: 0, afterLastActive: nil))
        // Active projects at 0 and 1: a project below them slots in at 2, one already there stays.
        XCTAssertEqual(Store.offsetJoiningActive(from: 4, afterLastActive: 1), 2)
        XCTAssertNil(Store.offsetJoiningActive(from: 2, afterLastActive: 1))
        // A project above the active ones moves down to sit after them (move semantics: offset 3 lands it at 2).
        XCTAssertEqual(Store.offsetJoiningActive(from: 0, afterLastActive: 2), 3)
        var groups = ["new", "a", "b", "idle"]
        groups.move(fromOffsets: [0], toOffset: 3)
        XCTAssertEqual(groups, ["a", "b", "new", "idle"])
    }

    /// A pinned project reads back from an older workspace file as unpinned, and keeps the flag it saved.
    func testAProjectKeepsItsPin() throws {
        var group = TabGroup(name: "p")
        group.pinned = true
        let data = try JSONEncoder().encode(group)
        XCTAssertTrue(try JSONDecoder().decode(TabGroup.self, from: data).pinned)
        let old = try JSONDecoder().decode(TabGroup.self, from: Data(#"{"name":"old"}"#.utf8))
        XCTAssertFalse(old.pinned)
    }

    func testShellPathKeepsOrderAndDropsDuplicates() {
        XCTAssertEqual(ShellPath.joined(["/a", "", "/b", "/a", "/c"]), "/a:/b:/c")
        XCTAssertTrue(ShellPath.current.split(separator: ":").contains("/usr/bin"))
    }
}
