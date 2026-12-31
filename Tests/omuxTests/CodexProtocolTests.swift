import XCTest
@testable import omux
@testable import OmuxCore

final class CodexProtocolTests: XCTestCase {
    @MainActor
    func testInterruptedTurnStaysInterruptedThroughIdleAndYieldsToNextPrompt() {
        let manager = CodexManager(), tab = UUID()
        manager.register(tabID: tab, threadID: "root")
        var latest: CodexStatus?
        manager.onStatus = { _, status in latest = status }
        func turn(_ id: String, _ status: String? = nil) {
            var value = ["id": id]
            value["status"] = status
            manager.receive(["method": status == nil ? "turn/started" : "turn/completed",
                             "params": ["threadId": "root", "turn": value]], owner: tab)
        }
        turn("first")
        turn("first", "interrupted")
        XCTAssertEqual(latest?.state, .idle)
        XCTAssertEqual(latest?.kind, "interrupted")
        manager.receive(["method": "thread/status/changed", "params": [
            "threadId": "root", "status": ["type": "idle"]
        ]], owner: tab)
        XCTAssertEqual(latest?.kind, "interrupted")
        turn("second")
        turn("first", "interrupted")
        XCTAssertEqual(latest?.state, .working)
        XCTAssertNil(latest?.kind)
        turn("second", "completed")
        XCTAssertEqual(latest?.state, .done)
    }

    @MainActor
    func testAgentActivityAndToolNotificationsShareOneChild() {
        let manager = CodexManager(), tab = UUID(), other = UUID()
        manager.register(tabID: tab, threadID: "root")
        manager.register(tabID: other, threadID: "other")
        func activity(_ kind: String, owner: UUID) {
            manager.receive(["method": "item/completed", "params": ["threadId": "root", "item": [
                "type": "subAgentActivity", "agentThreadId": "worker", "agentPath": "/root/verify", "kind": kind
            ]]], owner: owner)
        }
        activity("started", owner: other)
        XCTAssertNil(manager.agents[other])
        activity("started", owner: tab)
        XCTAssertEqual(manager.agents[tab]?.first?.name, "verify")
        XCTAssertEqual(manager.agents[tab]?.first?.finished, false)
        manager.receive(["method": "item/completed", "params": ["threadId": "root", "item": [
            "type": "collabAgentToolCall", "status": "completed", "agentsStates": ["worker": ["status": "running"]]
        ]]], owner: tab)
        XCTAssertEqual(manager.agents[tab]?.map(\.id), ["worker"])
        XCTAssertEqual(manager.agents[tab]?.first?.finished, false)
        activity("completed", owner: tab)
        XCTAssertEqual(manager.agents[tab]?.first?.finished, true)
        manager.synchronizeAgent(["id": "worker", "status": ["type": "active"],
                                  "turns": [["id": "old", "status": "inProgress"]]], owner: tab)
        manager.restoreAgents([["id": "worker", "parentThreadId": "root", "status": ["type": "active"]]], owner: tab)
        XCTAssertEqual(manager.agents[tab]?.first?.state, "completed")
        manager.receive(["method": "turn/started", "params": ["threadId": "worker", "turn": ["id": "new"]]], owner: tab)
        XCTAssertEqual(manager.agents[tab]?.first?.state, "running")
        manager.register(tabID: tab, threadID: "replacement")
        activity("started", owner: tab)
        XCTAssertNil(manager.agents[tab])
    }

    @MainActor
    func testAgentDiscoveryChecksSpawnParentAndThreadOwnership() {
        let manager = CodexManager(), tab = UUID(), other = UUID()
        manager.register(tabID: tab, threadID: "root")
        manager.register(tabID: other, threadID: "other")
        manager.restoreAgents([
            ["id": "a", "parentThreadId": "root", "agentNickname": "Check", "status": ["type": "active"]],
            ["id": "b", "parentThreadId": "other", "status": ["type": "active"]],
            ["id": "c", "status": ["type": "active"]],
            ["id": "other", "parentThreadId": "root", "status": ["type": "active"]]
        ], owner: tab)
        XCTAssertEqual(manager.agents[tab]?.map(\.id), ["a"])
        manager.receive(["method": "thread/started", "params": ["thread": [
            "id": "d", "source": ["subAgent": ["thread_spawn": ["parent_thread_id": "a", "agent_nickname": "Nested"]]]
        ]]], owner: tab)
        XCTAssertEqual(manager.agents[tab]?.map(\.name), ["Check", "Nested"])
        manager.receive(["method": "thread/status/changed", "params": [
            "threadId": "d", "status": ["type": "active", "activeFlags": ["waitingOnApproval"]]
        ]], owner: tab)
        XCTAssertEqual(manager.agents[tab]?.last?.state, "waiting")
        manager.receive(["method": "thread/status/changed", "params": ["threadId": "d", "status": ["type": "idle"]]], owner: tab)
        XCTAssertEqual(manager.agents[tab]?.last?.finished, true)
        XCTAssertEqual(manager.thread(for: tab), "root")
        XCTAssertNil(manager.agents[other])
    }

    func testWaitingForInputIsNotAToolApproval() {
        let state = CodexStatus.decode(["type": "active", "activeFlags": ["waitingOnUserInput"]])
        XCTAssertEqual(state?.state, .blocked)
        XCTAssertEqual(state?.kind, "question")
    }

    func testUnsupportedPermissionRequestsStayInTheTerminal() {
        XCTAssertNil(CodexApproval(message: ["method": "item/permissions/requestApproval", "id": 1,
                                            "params": ["threadId": "a", "turnId": "t"]]))
    }

    @MainActor
    func testApprovalsAreBoundToTheirThreadAndActiveTurn() {
        let manager = CodexManager()
        let tab = UUID(), other = UUID()
        manager.register(tabID: tab, threadID: "a")
        manager.register(tabID: other, threadID: "b")
        manager.receive(["method": "turn/started", "params": ["threadId": "a", "turn": ["id": "turn-1"]]], owner: tab)
        let approval: [String: Any] = ["id": "request-1", "method": "item/commandExecution/requestApproval",
                                      "params": ["threadId": "a", "turnId": "turn-1", "command": "git status"]]
        manager.receive(approval, owner: other)
        XCTAssertNil(manager.approval(for: tab))
        manager.receive(approval, owner: tab)
        XCTAssertEqual(manager.approval(for: tab)?.id, .string("request-1"))
        XCTAssertNil(manager.approval(for: other))
        manager.receive(["method": "turn/completed", "params": ["threadId": "a", "turn": ["id": "old-turn", "status": "completed"]]], owner: tab)
        XCTAssertNotNil(manager.approval(for: tab))
        manager.receive(["method": "serverRequest/resolved", "params": ["threadId": "a", "requestId": "request-1"]], owner: tab)
        XCTAssertNil(manager.approval(for: tab))
        manager.receive(["method": "turn/completed", "params": ["threadId": "a", "turn": ["id": "turn-1", "status": "completed"]]], owner: tab)
        manager.receive(approval, owner: tab)
        XCTAssertNil(manager.approval(for: tab), "A late request from a completed turn must not become clickable")
    }

    /// A request to edit names only its step; what that changes was said when it began.
    @MainActor
    func testARequestToEditSaysWhatItChanges() throws {
        let manager = CodexManager(), tab = UUID()
        manager.register(tabID: tab, threadID: "root")
        manager.receive(["method": "thread/settings/updated", "params": ["threadId": "root", "threadSettings": ["model": "m", "cwd": "/work/app"]]], owner: tab)
        manager.receive(["method": "thread/started", "params": ["thread": ["id": "child", "parentThreadId": "root", "agentNickname": "Ada"]]], owner: tab)
        for thread in ["root", "child"] {
            manager.receive(["method": "turn/started", "params": ["threadId": thread, "turn": ["id": "turn"]]], owner: tab)
            func step(_ method: String) { manager.receive(["method": method, "params": ["threadId": thread, "turnId": "turn", "item": [
                "type": "fileChange", "id": "call", "status": "inProgress", "changes": [
                    ["path": "/work/app/src/a.swift", "kind": ["type": "update"], "diff": "@@ -1,3 +1,3 @@\n one\n-two\n+zwei\n three\n"],
                    ["path": "/etc/hosts", "kind": ["type": "add"], "diff": "- new\n"],
                    ["path": "/work/app/old.txt", "kind": ["type": "delete"], "diff": "gone\n"]
                ]]]], owner: tab) }
            func ask(_ id: Int, _ reason: Any = NSNull()) { manager.receive(["id": id, "method": "item/fileChange/requestApproval", "params": [
                "threadId": thread, "turnId": "turn", "itemId": "call", "reason": reason]], owner: tab) }
            step("item/started")
            ask(1, "Needs your OK")
            let asked = try XCTUnwrap(manager.approval(for: tab)), request = PermissionRequest.codex(asked)
            XCTAssertEqual(asked.threadID, thread)
            XCTAssertEqual(request.heading, "Needs your OK")
            XCTAssertEqual(request.subject, "Edit src/a.swift\nWrite /etc/hosts\nDelete old.txt", "a file outside the folder by its whole path")
            XCTAssertEqual(asked.edits.map { DiffPreview.lines(old: $0.passages.old, new: $0.passages.new).map { "\($0.kind) \($0.text)" } }, [
                ["same one", "removed two", "added zwei", "same three"], ["added - new"], ["removed gone"]])
            manager.receive(["method": "serverRequest/resolved", "params": ["threadId": thread, "requestId": 1]], owner: tab)
            // Over, it says nothing about a later request.
            step("item/completed")
            ask(2)
            XCTAssertEqual(manager.approval(for: tab)?.detail, "Approve file changes")
            manager.receive(["method": "serverRequest/resolved", "params": ["threadId": thread, "requestId": 2]], owner: tab)
        }
    }

    /// Swift takes "\r\n" for one character, and joins an accent that stands alone to the mark before
    /// it: the card said that next to nothing changes, whatever the edit did.
    func testAnEditIsShownWhateverItsLinesAreMadeOf() {
        func edit(_ kind: String, _ diff: String) -> CodexFileChange { CodexFileChange(["path": "/work/win.bat", "kind": ["type": kind], "diff": diff]) }
        func shown(_ edit: CodexFileChange) -> [String] { DiffPreview.lines(old: edit.passages.old, new: edit.passages.new).map { "\($0.kind) \($0.text)" } }
        // As Codex 0.180 sends them for a file with Windows line ends.
        let update = edit("update", "@@ -1,3 +1,3 @@\n one\r\n-two\r\n+del /q *.*\r\n three\r\n")
        XCTAssertEqual(shown(update), ["same one", "removed two", "added del /q *.*", "same three"])
        XCTAssertEqual(update.patch, "@@ -1,3 +1,3 @@\n one\n-two\n+del /q *.*\n three")
        XCTAssertEqual(shown(edit("add", "one\r\ntwo\r\n")), ["added one", "added two"])
        XCTAssertEqual(shown(edit("delete", "one\r\ntwo")), ["removed one", "removed two"])
        XCTAssertEqual(shown(edit("update", "@@ -1 +1,2 @@\n one\r\r\n+two\r\r\n")), ["same one", "added two"])
        XCTAssertEqual(shown(edit("update", "@@ -1 +1,2 @@\n one\n+\u{301}two\n")), ["same one", "added \u{301}two"])
        // What can't be seen here is said, so the terminal stays within reach.
        let ends = edit("update", "@@ -1,2 +1,2 @@\n-one\r\n-two\r\n+one\n+two\n")
        XCTAssertEqual(shown(ends), [])
        XCTAssertEqual([ends, update, edit("add", "one\r\n"), edit("add", "")].map(\.looksTheSame), [true, false, false, false])
    }

    func testConversationIDsAndTimestampsDecodeWithoutUUIDAssumptions() {
        let row = CodexConversation(["id": "opaque-thread", "cwd": "/tmp/project", "name": "Fix login", "updatedAt": 1000])
        XCTAssertEqual(row?.id, "opaque-thread")
        XCTAssertEqual(row?.date, Date(timeIntervalSince1970: 1000))
        XCTAssertNil(CodexConversation(["cwd": "/tmp"]))
    }

    /// Codex saves an edit its reviewer refused but not a command, and never the reason.
    @MainActor
    func testWhatTheReviewerRefusedKeepsItsPlaceAndReason() {
        func item(_ id: String, _ began: Int, _ status: String = "completed") -> [String: Any] { ["type": "commandExecution", "id": id, "status": status, "startedAtMs": Double(began)] }
        func rows(_ page: CodexPage) -> [String] { page.items.map { ($0["id"] as? String ?? "") + (($0["refusal"] as? String).map { ": " + $0 } ?? "") } }
        let refused = [item("old", 1, "declined"), item("command", 25, "declined"), item("edit", 30, "declined"), item("last", 45, "declined")]
            .map { $0.merging(["refusal": "no"]) { $1 } }
        let page = CodexPage(items: [item("a", 10), item("b", 20), item("edit", 30, "declined"), item("c", 40)], older: "more")
        XCTAssertEqual(rows(page.adding(refused: refused, newest: true)), ["a", "b", "command: no", "edit: no", "c", "last: no"], "one before the page stays out")
        XCTAssertEqual(rows(page.adding(refused: refused, newest: false)), ["a", "b", "command: no", "edit: no", "c"], "the next page has what follows")
        XCTAssertEqual(page.adding(refused: refused, newest: true).older, "more")
    }

    /// Conversations from before Codex 0.151 come by whole turns. As the real server lists them.
    func testWholeTurnsBecomeItems() {
        func ids(_ page: CodexPage) -> [String] { page.items.compactMap { $0["id"] as? String } }
        let running = CodexPage(turns: [["id": "two", "startedAt": 20.0, "completedAt": NSNull(), "items": [
            ["type": "userMessage", "id": "8f57eff2", "startedAtMs": 20_100.0, "completedAtMs": 20_100.0], ["type": "commandExecution", "id": "call", "startedAtMs": 21_000.0, "completedAtMs": 22_000.0],
            ["type": "commandExecution", "id": "next", "startedAtMs": 23_000.0, "completedAtMs": NSNull()], ["type": "agentMessage", "id": "msg", "text": "Half", "startedAtMs": 23_000.0]
        ]]], older: nil)
        XCTAssertEqual(ids(running), ["two/prompt-1", "call"], "a step is told by the ID its events have, and only what is over counts")
        XCTAssertEqual(running.items.map { $0["startedAtMs"] as? Double }, [20_100, 21_000])
        let over = CodexPage(turns: [
            ["id": "two", "startedAt": 20.0, "completedAt": 25.0, "items": [["type": "userMessage", "id": "item-3", "startedAtMs": NSNull()], ["type": "agentMessage", "id": "item-4"]]],
            ["id": "one", "startedAt": 10.0, "completedAt": 11.0, "items": [["type": "userMessage", "id": "item-1"], ["type": "userMessage", "id": "item-2"]]]
        ], older: "more")
        XCTAssertEqual(ids(over), ["one/prompt-1", "one/prompt-2", "two/prompt-1", "two/item-4"])
        XCTAssertEqual(over.items.map { $0["startedAtMs"] as? Double }, [10_000, nil, 20_000, nil])
        XCTAssertEqual(over.items.map { $0["completedAtMs"] as? Double }, [nil, 11_000, nil, 25_000])
        XCTAssertEqual(over.items.map { $0["turnId"] as? String }, ["one", "one", "two", "two"])
        XCTAssertEqual(over.older, "more")
        XCTAssertEqual(ids(over.adding(refused: [["id": "refused", "startedAtMs": 21_000.0]], newest: true)),
                       ["one/prompt-1", "one/prompt-2", "two/prompt-1", "refused", "two/item-4"])
    }

    @MainActor
    func testTheChatHearsOfRetriesAndWarnings() {
        let manager = CodexManager(), tab = UUID()
        var status: CodexStatus?, warnings: [String] = []
        manager.onStatus = { status = $1 }
        manager.onWarning = { warnings.append($1) }
        manager.register(tabID: tab, threadID: "t")
        func say(_ method: String, _ params: [String: Any]) { manager.receive(["method": method, "params": ["threadId": "t", "turnId": "turn"].merging(params) { $1 }], owner: tab) }
        say("warning", ["message": "A setting is unknown"])
        say("turn/started", ["turn": ["id": "turn"]])
        say("error", ["error": ["message": "Reconnecting... 1/5"], "willRetry": true])
        XCTAssertEqual(status, CodexStatus(state: .working, detail: "Reconnecting... 1/5"))
        say("item/started", ["item": ["type": "agentMessage", "id": "reply"]])
        XCTAssertEqual(status, CodexStatus(state: .working))
        XCTAssertEqual(warnings, [], "before the first turn it is about the settings")
        for _ in 1...2 { say("warning", ["message": "Long conversations are less accurate"]) }
        say("guardianWarning", ["message": "Automatic approval review approved (risk: low, authorization: high): You asked for it."])
        say("guardianWarning", ["message": "Automatic approval review denied (risk: high, authorization: low): It writes outside."])
        say("guardianWarning", ["message": "Automatic approval review rejected too many approval requests for this turn (3 consecutive, 3 in the last 50 reviews); interrupting the turn."])
        XCTAssertEqual(warnings, ["Long conversations are less accurate", "The reviewer refused too many steps, so Codex stopped."])
    }

    func testARecentConversationSaysWhatItIsAbout() {
        func row(_ name: Any, _ preview: String) -> [String?] {
            let row = CodexConversation(["id": "t", "cwd": "/tmp", "name": name, "preview": preview])
            return [row?.name, row?.title]
        }
        let asked = "fix the header on phones\nand then the footer"
        for name in ["Session 3", "Shell", "Codex conversation", "", NSNull()] as [Any] {
            XCTAssertEqual(row(name, asked), [asked, "Fix the header on phones"], "\(name) is nobody's name for it")
        }
        XCTAssertEqual(row("Session plan", asked), ["Session plan", "Session plan"])
        XCTAssertEqual(row("Session 3", ""), ["Session 3", "Session 3"])
        XCTAssertEqual(row(NSNull(), ""), ["Codex conversation", "Codex conversation"])
        XCTAssertEqual(row("Session 3", "Continue my work from a conversation with Claude Code."), ["Session 3", "Session 3"], "omux wrote that message")
        XCTAssertEqual(row("Session 3", String(repeating: "word ", count: 20_000))[0]?.count, 500)
    }

    @MainActor
    func testIdenticalRequestIDsFromTwoServersResolveIndependently() {
        let manager = CodexManager(), a = UUID(), b = UUID()
        for (tab, thread) in [(a, "a"), (b, "b")] {
            manager.register(tabID: tab, threadID: thread)
            manager.receive(["method": "turn/started", "params": ["threadId": thread, "turn": ["id": "turn"]]], owner: tab)
            manager.receive(["id": 1, "method": "item/commandExecution/requestApproval",
                             "params": ["threadId": thread, "turnId": "turn", "command": "git status"]], owner: tab)
        }
        manager.receive(["method": "serverRequest/resolved", "params": ["threadId": "a", "requestId": 1]], owner: a)
        XCTAssertNil(manager.approval(for: a))
        XCTAssertNotNil(manager.approval(for: b))
    }

    /// A click answers the approval the buttons showed. Once that one is gone, the next one
    /// (which the user hasn't seen yet) isn't answered in its place.
    @MainActor
    func testAnswerOnlyTheShownApproval() async throws {
        let manager = CodexManager(), tab = UUID()
        manager.register(tabID: tab, threadID: "t")
        manager.receive(["method": "turn/started", "params": ["threadId": "t", "turn": ["id": "turn"]]], owner: tab)
        for (id, command) in [(10, "git status"), (11, "rm -rf ~/project")] {
            manager.receive(["id": id, "method": "item/commandExecution/requestApproval",
                             "params": ["threadId": "t", "turnId": "turn", "command": command]], owner: tab)
        }
        let shown = try XCTUnwrap(manager.approval(for: tab))
        manager.receive(["method": "serverRequest/resolved", "params": ["threadId": "t", "requestId": 10]], owner: tab)
        try await manager.answer(shown, tabID: tab, choice: .allow)  // no connection: answering anything would throw
        XCTAssertEqual(manager.approval(for: tab)?.detail, "rm -rf ~/project")
    }

    @MainActor
    func testSparseQuotaUpdatesPreserveOtherWindows() {
        let manager = CodexManager(), tab = UUID()
        manager.receive(["method": "account/rateLimits/updated", "params": ["rateLimits": [
            "primary": ["usedPercent": 10, "windowDurationMins": 300],
            "secondary": ["usedPercent": 30, "windowDurationMins": 10080]
        ]]], owner: tab)
        manager.receive(["method": "account/rateLimits/updated", "params": ["rateLimits": [
            "primary": ["usedPercent": 15]
        ]]], owner: tab)
        XCTAssertEqual(manager.limits.map(\.percent), [15, 30])
        XCTAssertEqual(manager.limits.map(\.label), ["5h", "7d"])
    }

    /// The schema: a null in a rolling update "does not clear a previously observed value".
    @MainActor
    func testNullsInSparseQuotaUpdatesKeepKnownValues() {
        let manager = CodexManager(), tab = UUID()
        manager.receive(["method": "account/rateLimits/updated", "params": ["rateLimits": [
            "primary": ["usedPercent": 10, "windowDurationMins": 300, "resetsAt": 1_900_000_000]
        ]]], owner: tab)
        manager.receive(["method": "account/rateLimits/updated", "params": ["rateLimits": [
            "primary": ["usedPercent": 15, "windowDurationMins": NSNull(), "resetsAt": NSNull()], "secondary": NSNull()
        ]]], owner: tab)
        XCTAssertEqual(manager.limits.map(\.percent), [15])
        XCTAssertEqual(manager.limits.map(\.label), ["5h"])
        XCTAssertEqual(manager.limits.first?.resetsAt, Date(timeIntervalSince1970: 1_900_000_000))
    }

    @MainActor
    func testNewTurnClearsPreviousApprovalAndIgnoresItsLateCompletion() {
        let manager = CodexManager(), tab = UUID()
        manager.register(tabID: tab, threadID: "root")
        manager.receive(["method": "turn/started", "params": ["threadId": "root", "turn": ["id": "old"]]], owner: tab)
        manager.receive(["id": 7, "method": "item/fileChange/requestApproval",
                         "params": ["threadId": "root", "turnId": "old"]], owner: tab)
        XCTAssertNotNil(manager.approval(for: tab))
        manager.receive(["method": "turn/started", "params": ["threadId": "root", "turn": ["id": "new"]]], owner: tab)
        XCTAssertNil(manager.approval(for: tab))
        var last: CodexStatus?
        manager.onStatus = { _, value in last = value }
        manager.receive(["method": "turn/completed", "params": ["threadId": "root", "turn": ["id": "old", "status": "completed"]]], owner: tab)
        XCTAssertNil(last)
    }

    @MainActor
    func testChildApprovalsAppearOnlyUnderTheirParentAndClearOnNewConversation() {
        let manager = CodexManager(), tab = UUID(), other = UUID()
        manager.register(tabID: tab, threadID: "root")
        manager.register(tabID: other, threadID: "other")
        manager.receive(["method": "item/started", "params": ["threadId": "root", "item": [
            "type": "collabAgentToolCall", "receiverThreadIds": ["child"], "prompt": "Inspect tests"
        ]]], owner: tab)
        XCTAssertEqual(manager.agents[tab]?.first?.id, "child")
        manager.receive(["method": "turn/started", "params": ["threadId": "child", "turn": ["id": "child-turn"]]], owner: tab)
        manager.receive(["id": 2, "method": "item/commandExecution/requestApproval", "params": [
            "threadId": "child", "turnId": "child-turn", "command": "git status"
        ]], owner: tab)
        XCTAssertEqual(manager.approval(for: tab)?.threadID, "child")
        XCTAssertNil(manager.approval(for: other))
        var saved: String?
        manager.onThreadChange = { _, id in saved = id }
        // A throwaway thread the TUI starts for itself isn't a new conversation.
        manager.receive(["method": "thread/started", "params": ["thread": [
            "id": "helper", "source": "cli", "ephemeral": true
        ]]], owner: tab)
        XCTAssertNil(saved)
        XCTAssertEqual(manager.thread(for: tab), "root")
        XCTAssertEqual(manager.agents[tab]?.first?.id, "child")
        manager.receive(["method": "thread/started", "params": ["thread": [
            "id": "new-root", "source": "cli"
        ]]], owner: tab)
        XCTAssertEqual(saved, "new-root")
        XCTAssertNil(manager.approval(for: tab))
        XCTAssertNil(manager.agents[tab])
        XCTAssertEqual(manager.thread(for: other), "other")
    }
    @MainActor
    func testLateChildSubscriptionTracksCompletionWithoutStartedEvent() {
        let manager = CodexManager(), tab = UUID()
        manager.register(tabID: tab, threadID: "root")
        manager.receive(["method": "item/started", "params": ["threadId": "root", "item": [
            "type": "collabAgentToolCall", "receiverThreadIds": ["child"]
        ]]], owner: tab)
        let snapshot: [String: Any] = ["id": "child", "status": ["type": "active"],
                                      "turns": [["id": "active-turn", "status": "inProgress"]]]
        manager.synchronizeAgent(snapshot, owner: tab)
        manager.receive(["method": "turn/completed", "params": ["threadId": "child", "turn": [
            "id": "active-turn", "status": "completed"
        ]]], owner: tab)
        XCTAssertEqual(manager.agents[tab]?.first?.state, "completed")
        // A late resume response must not revive a completed turn.
        manager.synchronizeAgent(snapshot, owner: tab)
        manager.receive(["id": 7, "method": "item/commandExecution/requestApproval", "params": [
            "threadId": "child", "turnId": "active-turn", "command": "git status"
        ]], owner: tab)
        XCTAssertNil(manager.approval(for: tab))
    }

}
