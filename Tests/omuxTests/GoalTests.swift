import XCTest
import OmuxCore
@testable import omux

final class GoalTests: XCTestCase {
    private func entry(_ attachment: [String: Any]) -> [TranscriptParser.Event] {
        TranscriptParser.events(of: ["type": "attachment", "attachment": attachment])
    }

    private func marks(_ events: [TranscriptParser.Event]) -> [SessionGoal.Mark] {
        events.compactMap { if case .goal(let mark) = $0 { mark } else { nil } }
    }

    func testClaudesGoalIsReadFromItsTranscript() {
        XCTAssertEqual(marks(entry(["type": "goal_status", "met": false, "sentinel": true, "condition": "tests pass"])), [.set("tests pass")])
        XCTAssertEqual(marks(entry(["type": "goal_status", "met": false, "condition": "tests pass", "reason": "two fail"])), [.checked("tests pass", met: false, reason: "two fail")])
        XCTAssertEqual(marks(entry(["type": "goal_status", "met": true, "sentinel": true, "condition": "tests pass"])), [.cleared])
        XCTAssertEqual(marks(entry(["type": "hook_success"])), [])
        XCTAssertEqual(marks(TranscriptParser.events(of: ["type": "system", "subtype": "informational", "content": "Goal paused · goal checks kept finding it unmet"])), [.paused])
    }

    /// The bar over the message box went on showing a goal that was gone, and its × did nothing.
    @MainActor
    func testAGoalClaudeCodeDroppedLeavesTheBar() {
        let m = SessionTranscript(tab: TabItem(name: "t"), provider: .claude, claudeFile: { nil }, codexThread: { nil })
        func set() { m.ingest([["type": "attachment", "attachment": ["type": "goal_status", "met": false, "sentinel": true, "condition": "tests pass"]]]) }
        let failed = "Goal cleared after an unrecoverable error: the credit balance is too low. Run /goal again to continue"
        set()
        m.ingest([["type": "system", "subtype": "informational", "content": failed]])
        XCTAssertNil(m.goal)
        XCTAssertEqual(m.blocks.last?.text, failed)
        set()
        m.ingest([["type": "system", "subtype": "local_command", "content": "<local-command-stdout>No goal set</local-command-stdout>"]])
        XCTAssertNil(m.goal)
    }

    /// Also for a message sent from omux, whose record only takes the place of its echo.
    @MainActor
    func testAMessageGoesOnWithAPausedGoalAndLeavesAReachedOne() {
        let m = SessionTranscript(tab: TabItem(name: "t"), provider: .claude, claudeFile: { nil }, codexThread: { nil })
        func check(met: Bool) { m.ingest([["type": "attachment", "attachment": ["type": "goal_status", "met": met, "condition": "tests pass"]]]) }
        func send(_ text: String) {
            m.echo(text, queued: false)
            m.ingest([["type": "user", "message": ["role": "user", "content": text]]])
        }
        check(met: false)
        m.ingest([["type": "system", "subtype": "informational", "content": "Goal paused · the API is overloaded"]])
        XCTAssertEqual(m.goal?.state, .paused)
        send("go on")
        XCTAssertEqual(m.goal?.state, .active)
        check(met: true)
        XCTAssertEqual(m.goal?.state, .done)
        send("thanks")
        XCTAssertNil(m.goal)
    }

    /// /clear removes the goal in Claude Code, a branch keeps it: the most rounds it may take go with it.
    @MainActor
    func testTheRoundLimitGoesWithTheConversation() {
        let link = ClaudeLink()
        func start(_ source: String, _ session: String) { link.receive("SessionStart", ["source": source, "session_id": session]) }
        link.goal = .init(limit: 5)
        start("resume", "one"); start("compact", "one"); start("fork", "two")
        link.reset()
        start("resume", "two")
        XCTAssertEqual(link.goal?.limit, 5)
        start("clear", "three")
        XCTAssertNil(link.goal)
    }

    func testSettingAGoalIsAMessageAndClearingItIsNot() {
        func events(_ args: String) -> [TranscriptParser.Event] {
            TranscriptParser.userEvents("<command-name>/goal</command-name>\n<command-message>goal</command-message>\n<command-args>\(args)</command-args>", images: [], time: nil)
        }
        guard case .user("/goal tests pass", _, _)? = events("tests pass").first else { return XCTFail("a message") }
        guard case .command("goal", "clear")? = events("clear").first else { return XCTFail("a command") }
        guard case .command("goal", "")? = events("").first else { return XCTFail("a command") }
    }

    func testAGoalGoesFromSetToReached() {
        var (goal, note) = SessionGoal.after(.set("tests pass"), nil)
        XCTAssertEqual(goal, SessionGoal(text: "tests pass"))
        XCTAssertNil(note)
        (goal, note) = SessionGoal.after(.checked("tests pass", met: false, reason: "two fail"), goal)
        XCTAssertEqual(goal?.checks, 1)
        XCTAssertEqual(note, "Goal not reached yet: two fail")
        (goal, note) = SessionGoal.after(.paused, goal)
        XCTAssertEqual(goal?.state, .paused)
        (goal, note) = SessionGoal.after(.checked("tests pass", met: true, reason: nil), goal)
        XCTAssertEqual(goal?.state, .done)
        XCTAssertEqual(goal?.checks, 2)
        XCTAssertEqual(note, "Goal reached")
        XCTAssertNil(SessionGoal.after(.cleared, goal).goal)
    }

    func testCodexsGoalIsRead() throws {
        let goal = try XCTUnwrap(SessionGoal(codex: ["objective": "tests pass", "status": "budgetLimited", "tokensUsed": 100_860, "tokenBudget": 100_000]))
        XCTAssertEqual(goal.state, .budgetLimited)
        XCTAssertEqual(GoalBar.progress(goal, provider: .codex, working: false, limited: false), "Limit reached · 100k of 100k tokens")
        XCTAssertEqual(SessionGoal(codex: ["objective": "x", "status": "complete"])?.state, .done)
        XCTAssertEqual(SessionGoal(codex: ["objective": "x", "status": "something new"])?.state, .paused)
        XCTAssertNil(SessionGoal(codex: ["status": "active"]))
    }

    func testTheCommandStaysOnOneLine() {
        XCTAssertEqual(GoalLimit.command("  all tests\npass "), "/goal all tests pass")
        XCTAssertNil(GoalLimit.command(" Clear "))
        XCTAssertNil(GoalLimit.command(" \n"))
        XCTAssertNil(GoalLimit.command(String(repeating: "a", count: 4001)))
        XCTAssertEqual(GoalLimit.label(tokens: 1_000_000), "1M tokens")
        XCTAssertEqual(GoalLimit.label(tokens: nil), "No limit")
    }

    @MainActor
    func testClaudeIsStoppedOnceItGoesOnAfterTheLastRound() {
        let link = ClaudeLink()
        var stopped = 0
        link.onGoalLimit = { stopped += 1 }
        func round() {
            link.receive("MessageDisplay", ["message_id": UUID().uuidString, "delta": "x"])
            link.receive("Stop", [:])
        }
        round(); round()
        XCTAssertEqual(stopped, 0, "no goal, no limit")
        link.goal = .init(limit: 2)
        link.receive("UserPromptSubmit", [:])
        round(); round()
        XCTAssertEqual(stopped, 0, "the last round may still have reached it")
        link.receive("Stop", ["agent_id": "helper"])
        link.receive("PostToolUse", ["tool_name": "Bash"])
        XCTAssertEqual(stopped, 1)
        link.receive("MessageDisplay", ["message_id": "m", "delta": "x"])
        XCTAssertEqual(stopped, 1, "asked once")
        XCTAssertEqual(link.goal?.reached, true)
        link.receive("UserPromptSubmit", [:])
        round()
        XCTAssertEqual(stopped, 1, "a new message starts over")
        XCTAssertEqual(link.goal?.reached, false)
        link.reset()
        XCTAssertEqual(link.goal, .init(limit: 2), "Claude Code takes the goal up again with the conversation")
    }

    /// Each report of a background agent started the count over: "stop after 3 rounds" never did.
    @MainActor
    func testAnAgentsReportIsNoNewStart() {
        let link = ClaudeLink()
        var stopped = 0
        link.onGoalLimit = { stopped += 1 }
        link.goal = .init(limit: 2)
        func work() { link.receive("PostToolUse", ["tool_name": "Bash"]) }
        func report() { link.receive("UserPromptSubmit", ["prompt": "<task-notification>\n<task-id>a1</task-id>\n</task-notification>"]) }
        link.receive("UserPromptSubmit", ["prompt": "go"])
        work()
        link.receive("Stop", ["background_tasks": [["id": "a1", "type": "subagent"]]])
        XCTAssertEqual(link.goal?.rounds, 0, "not checked while an agent works")
        report(); work(); link.receive("Stop", ["background_tasks": [Any]()])
        work(); report()
        XCTAssertEqual(link.goal?.rounds, 1)
        work(); link.receive("Stop", [:])
        XCTAssertEqual(stopped, 0)
        work()
        XCTAssertEqual(stopped, 1)
        // A late report sets Claude Code off again: the limit still holds.
        report(); work()
        XCTAssertEqual(stopped, 2)
        // At rest after a check the goal was met: what comes now has nothing to do with it.
        link.receive("UserPromptSubmit", ["prompt": "one more"])
        for _ in 0..<5 { work(); link.receive("Stop", [:]); report() }
        XCTAssertEqual(stopped, 2)
    }

    @MainActor
    func testRoundsOfAGoalAreNotAnnouncedOneByOne() async throws {
        let codex = CodexManager(), tab = UUID()
        codex.roundGap = .milliseconds(150)
        codex.register(tabID: tab, threadID: "t")
        var seen: [TabRuntime.StatusState] = []
        codex.onStatus = { _, status in if seen.last != status.state { seen.append(status.state) } }
        func send(_ method: String, _ params: [String: Any]) { codex.receive(["method": method, "params": params.merging(["threadId": "t"]) { $1 }], owner: tab) }
        func goal(_ status: String) { send("thread/goal/updated", ["goal": ["objective": "tests pass", "status": status, "tokensUsed": 1]]) }
        func turn(_ id: String) {
            send("turn/started", ["turn": ["id": id]])
            send("turn/completed", ["turn": ["id": id, "status": "completed"]])
            send("thread/status/changed", ["status": ["type": "idle"]])
        }
        goal("active")
        turn("1"); turn("2")
        XCTAssertEqual(seen, [.working])
        try await Task.sleep(for: .milliseconds(400))
        XCTAssertEqual(seen, [.working, .done], "no next round came")
        send("turn/started", ["turn": ["id": "3"]])
        goal("complete")
        send("turn/completed", ["turn": ["id": "3", "status": "completed"]])
        XCTAssertEqual(seen, [.working, .done, .working, .done], "the last round is announced at once")
    }

    @MainActor
    func testCodexTellsWhatItsGoalIsDoing() {
        let codex = CodexManager(), tab = UUID()
        codex.register(tabID: tab, threadID: "t")
        func update(_ thread: String, _ status: String, _ used: Int) {
            codex.receive(["method": "thread/goal/updated", "params": ["threadId": thread, "goal": ["objective": "tests pass", "status": status, "tokensUsed": used, "tokenBudget": 5000]]], owner: tab)
        }
        update("other", "active", 1)
        XCTAssertNil(codex.goals[tab])
        update("t", "active", 1200)
        XCTAssertEqual(codex.goals[tab], SessionGoal(text: "tests pass", used: 1200, budget: 5000))
        update("t", "complete", 2000)
        XCTAssertEqual(codex.goals[tab]?.state, .done)
        codex.receive(["method": "thread/goal/cleared", "params": ["threadId": "t"]], owner: tab)
        XCTAssertNil(codex.goals[tab])
        update("t", "active", 10)
        codex.close(tab)
        XCTAssertNil(codex.goals[tab])
    }
}
