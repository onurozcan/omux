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

    func testConversationIDsAndTimestampsDecodeWithoutUUIDAssumptions() {
        let row = CodexConversation(["id": "opaque-thread", "cwd": "/tmp/project", "name": "Fix login", "updatedAt": 1000])
        XCTAssertEqual(row?.id, "opaque-thread")
        XCTAssertEqual(row?.date, Date(timeIntervalSince1970: 1000))
        XCTAssertNil(CodexConversation(["cwd": "/tmp"]))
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
        try await manager.answer(shown, tabID: tab, allow: true)  // no connection: answering anything would throw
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
