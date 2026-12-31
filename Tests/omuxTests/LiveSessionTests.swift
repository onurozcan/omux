import XCTest
@testable import omux

/// The conversation a session's `claude` is on, which its transcript and its subagents follow.
final class LiveSessionTests: XCTestCase {
    /// KERN_PROCARGS2 as macOS lays it out: argc, the executable's path padded with NULs, the
    /// arguments, then the environment up to an empty string.
    private func procargs(arguments: [String], environment: [String]) -> [UInt8] {
        var argc = Int32(arguments.count)
        var bytes = withUnsafeBytes(of: &argc) { Array($0) }
        bytes += Array("/usr/local/bin/claude".utf8) + [0, 0, 0, 0]
        for string in arguments + environment { bytes += Array(string.utf8) + [0] }
        return bytes + [0, 0, 0]
    }

    func testReadsTheEnvironmentAfterTheArguments() {
        let bytes = procargs(arguments: ["claude", "", "--resume", "a1b2"],
                             environment: ["HOME=/Users/me", "CLAUDE_CONFIG_DIR=/Users/me/.claude-work", "EMPTY="])
        let parsed = Store.processArguments(bytes)
        XCTAssertEqual(parsed.arguments, ["claude", "", "--resume", "a1b2"])
        XCTAssertEqual(parsed.environment["CLAUDE_CONFIG_DIR"], "/Users/me/.claude-work")
        XCTAssertEqual(parsed.environment["HOME"], "/Users/me")
        XCTAssertEqual(parsed.environment["EMPTY"], "")
    }

    func testTruncatedRecordGivesWhatItHas() {
        XCTAssertTrue(Store.processArguments([1, 0]).arguments.isEmpty)
        let cut = Array(procargs(arguments: ["claude"], environment: ["A=1"]).prefix(30))
        XCTAssertTrue(Store.processArguments(cut).environment.isEmpty)
    }

    func testTheRecordIsInTheProcesssConfigFolder() {
        XCTAssertEqual(Store.claudePidFile(42, configDirectory: nil, home: "/Users/me"), "/Users/me/.claude/sessions/42.json")
        XCTAssertEqual(Store.claudePidFile(42, configDirectory: "", home: "/Users/me"), "/Users/me/.claude/sessions/42.json")
        XCTAssertEqual(Store.claudePidFile(42, configDirectory: "/Users/me/.claude-work", home: "/Users/me"),
                       "/Users/me/.claude-work/sessions/42.json")
        XCTAssertTrue(Store.claudePidFile(42, configDirectory: "~/.claude-work", home: "/Users/me").hasSuffix("/.claude-work/sessions/42.json"))
    }

    /// The case in #88: `claude --resume` typed into the session put it on another conversation,
    /// and the subagents were still looked for under the id omux had started it with.
    func testSubagentsAreReadFromTheConversationClaudeIsOn() {
        let project = URL(fileURLWithPath: "/projects/app")
        let transcripts = ["resumed": URL(fileURLWithPath: "/projects/other/resumed.jsonl")]
        let resumed = Store.claudeConversation(pinned: "pinned", live: ["resumed"], project: project, lookup: { transcripts[$0] })
        XCTAssertEqual(resumed.session, "resumed")
        XCTAssertEqual(resumed.project?.path, "/projects/other")
        // Not written yet: the session's own conversation, in its own folder.
        let fresh = Store.claudeConversation(pinned: "pinned", live: ["unwritten"], project: project, lookup: { transcripts[$0] })
        XCTAssertEqual(fresh.session, "pinned")
        XCTAssertEqual(fresh.project, project)
        // The session goes on with the conversation it moved to: its own one can be elsewhere too.
        let own = Store.claudeConversation(pinned: "resumed", live: ["resumed"], project: project, lookup: { transcripts[$0] })
        XCTAssertEqual(own.session, "resumed")
        XCTAssertEqual(own.project?.path, "/projects/other")
        // With no `claude` running: unchanged.
        let idle = Store.claudeConversation(pinned: "pinned", live: [], project: project, lookup: { _ in URL(fileURLWithPath: "/x/pinned.jsonl") })
        XCTAssertEqual(idle.session, "pinned")
        XCTAssertEqual(idle.project, project)
    }

    /// The next start resumes the conversation the session was on last, not the one it began with.
    @MainActor
    func testTheSessionGoesOnWithTheConversationClaudeMovedTo() {
        let cleared = UUID(uuidString: "AB12CD34-0000-4000-8000-000000000001")!, id = "ab12cd34-0000-4000-8000-000000000001"
        let copy = "ab12cd34-0000-4000-8000-000000000002"
        let tab = TabItem(name: "one"), away = TabItem(name: "two")
        var server = TabGroup(name: "server", tabs: [away])
        server.host = "me@server"
        let store = Store(testing: [TabGroup(name: "p", tabs: [tab]), server])
        store.claudeMoved(tab.id, to: id, front: id)
        XCTAssertEqual(store.tab(tab.id)?.claudeSessionID, cleared)
        // Another Claude Code under the same session: a copy in the background, `claude -p` in a tool.
        store.claudeMoved(tab.id, to: copy, front: id)
        store.claudeMoved(tab.id, to: copy, front: nil)
        store.claudeMoved(tab.id, to: "nonsense", front: "nonsense")
        XCTAssertEqual(store.tab(tab.id)?.claudeSessionID, cleared)
        // A remote session's conversation is on the other machine.
        store.claudeMoved(away.id, to: id, front: id)
        XCTAssertEqual(store.tab(away.id)?.claudeSessionID, away.claudeSessionID)
    }

    /// "Start a fresh conversation on next restart": the next message named the running one, and the
    /// session was back on that.
    @MainActor
    func testAFreshConversationWaitsForTheNextStart() {
        let tab = TabItem(name: "one"), running = tab.claudeSessionID.uuidString.lowercased(), fresh = UUID()
        let store = Store(testing: [TabGroup(name: "p", tabs: [tab])])
        defer { ClaudeHooks.shared.forget(tab.id) }
        store.claudeMoved(tab.id, to: running, front: running)
        store.updateTab(tab.id) { $0.claudeSessionID = fresh }
        XCTAssertTrue(store.claudeMoved(tab.id, to: running, front: running))
        XCTAssertEqual(store.tab(tab.id)?.claudeSessionID, fresh)
        // Another one is news, and so is any after a start.
        let cleared = "ab12cd34-0000-4000-8000-000000000001"
        store.claudeMoved(tab.id, to: cleared, front: cleared)
        XCTAssertEqual(store.tab(tab.id)?.claudeSessionID, UUID(uuidString: cleared))
        ClaudeHooks.shared.reset(tab.id)
        store.updateTab(tab.id) { $0.claudeSessionID = fresh }
        store.claudeMoved(tab.id, to: cleared, front: cleared)
        XCTAssertEqual(store.tab(tab.id)?.claudeSessionID, UUID(uuidString: cleared))
    }

    /// A second account with CLAUDE_CONFIG_DIR: the chat stayed empty, and the next start failed
    /// because the conversation was there already.
    @MainActor
    func testASessionRemembersWhereClaudeKeepsItsFiles() throws {
        let fm = FileManager.default, root = fm.temporaryDirectory.appendingPathComponent("omux-config-\(UUID().uuidString)")
        defer { try? fm.removeItem(at: root) }
        let tab = TabItem(name: "one", directory: "/Users/me/app"), session = tab.claudeSessionID.uuidString.lowercased()
        let store = Store(testing: [TabGroup(name: "p", tabs: [tab])])
        let work = root.appendingPathComponent(".claude-work").path
        let file = work + "/projects/-Users-me-app/" + session + ".jsonl"
        store.claudeMoved(tab.id, to: session, file: file)
        XCTAssertEqual(store.tab(tab.id)?.claudeConfig, work)
        XCTAssertEqual(store.claudeProjectFolderURL(for: tab.id)?.path, work + "/projects/-Users-me-app")
        XCTAssertFalse(store.hasConversation(tab.id, with: .claude))
        try fm.createDirectory(atPath: (file as NSString).deletingLastPathComponent, withIntermediateDirectories: true)
        try Data("{}\n".utf8).write(to: URL(fileURLWithPath: file))
        XCTAssertTrue(store.hasConversation(tab.id, with: .claude))
        XCTAssertEqual(store.claudeTranscriptURL(for: tab.id)?.path, file)
        // It is saved with the session, and older files without it still open.
        let saved = try JSONDecoder().decode(TabItem.self, from: JSONEncoder().encode(XCTUnwrap(store.tab(tab.id))))
        XCTAssertEqual(saved.claudeConfig, work)
        XCTAssertNil(try JSONDecoder().decode(TabItem.self, from: Data(#"{"name":"old"}"#.utf8)).claudeConfig)
        // Back on the usual account, and on a path that says nothing.
        store.claudeMoved(tab.id, to: session, file: ClaudePaths.projects() + "/-Users-me-app/" + session + ".jsonl")
        XCTAssertNil(store.tab(tab.id)?.claudeConfig)
        XCTAssertNil(ClaudePaths.config(of: "/somewhere/else.jsonl"))
    }

    /// "Continue latest in folder" opened the conversation another session was running, and both wrote into it.
    @MainActor
    func testAnEarlierConversationIsContinuedByOneSessionOnly() throws {
        let fm = FileManager.default, config = fm.temporaryDirectory.appendingPathComponent("omux-config-\(UUID().uuidString)").path
        let setting = UserDefaults.standard.string(forKey: Prefs.startWithoutHistory)
        defer { try? fm.removeItem(atPath: config); UserDefaults.standard.set(setting, forKey: Prefs.startWithoutHistory) }
        var tabs = (1...4).map { TabItem(name: "\($0)", command: "claude") }
        tabs[0].claudeConfig = config
        let folder = config + "/projects/-Users-me-app", older = UUID()
        try fm.createDirectory(atPath: folder, withIntermediateDirectories: true)
        for (id, age) in [(tabs[0].claudeSessionID, 0.0), (older, -100.0)] {
            let path = folder + "/" + id.uuidString.lowercased() + ".jsonl"
            try Data("{}\n".utf8).write(to: URL(fileURLWithPath: path))
            try fm.setAttributes([.modificationDate: Date(timeIntervalSinceNow: age)], ofItemAtPath: path)
        }
        let store = Store(testing: [TabGroup(name: "p", directory: "/Users/me/app", tabs: tabs)])
        func starts(_ index: Int) -> UUID { store.continuing(store.tab(tabs[index].id)!, in: "/Users/me/app").claudeSessionID }
        UserDefaults.standard.set("fresh", forKey: Prefs.startWithoutHistory)
        XCTAssertEqual(starts(1), tabs[1].claudeSessionID)
        UserDefaults.standard.set("continue", forKey: Prefs.startWithoutHistory)
        XCTAssertEqual(starts(0), tabs[0].claudeSessionID, "it has one of its own")
        XCTAssertEqual(starts(1), older)
        XCTAssertEqual(store.tab(tabs[1].id)?.claudeSessionID, older)
        XCTAssertEqual(starts(2), tabs[2].claudeSessionID, "none is free: a new one")
    }

    /// Also #88: `claude` ran with CLAUDE_CONFIG_DIR set, so its record was not under ~/.claude.
    func testReadsTheSessionOfARecordInAnotherConfigFolder() throws {
        let config = FileManager.default.temporaryDirectory.appendingPathComponent("omux-config-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: config) }
        try FileManager.default.createDirectory(at: config.appendingPathComponent("sessions"), withIntermediateDirectories: true)
        let record = #"{"pid":42,"sessionId":"AB12CD34-0000-4000-8000-000000000001","kind":"interactive"}"#
        try Data(record.utf8).write(to: config.appendingPathComponent("sessions/42.json"))
        let path = Store.claudePidFile(42, configDirectory: config.path, home: "/nowhere")
        XCTAssertEqual(Store.claudeSessionID(pidFile: path), "ab12cd34-0000-4000-8000-000000000001")
        XCTAssertNil(Store.claudeSessionID(pidFile: Store.claudePidFile(42, configDirectory: nil, home: "/nowhere")))
        // The id becomes part of a path: a record that names something else is no session.
        try Data(#"{"sessionId":"../../outside"}"#.utf8).write(to: config.appendingPathComponent("sessions/43.json"))
        XCTAssertNil(Store.claudeSessionID(pidFile: Store.claudePidFile(43, configDirectory: config.path, home: "/nowhere")))
    }
}
