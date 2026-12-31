import XCTest
@testable import omux
@testable import OmuxCore

final class AgentQuestionTests: XCTestCase {
    private let theme: [String: Any] = [
        "id": "theme", "header": "Theme", "question": "Which theme?",
        "options": [["label": "Indigo", "description": "Use indigo"], ["label": "Mint"]]
    ]

    private func request(_ questions: [[String: Any]], thread: String = "root", turn: String = "t",
                         id: Int = 1, blocking: Bool = true) -> [String: Any] {
        let params: [String: Any] = ["questions": questions, "threadId": thread, "turnId": turn,
                                     "itemId": "item-\(id)", "isBlocking": blocking]
        return ["method": "item/tool/requestUserInput", "id": id, "params": params]
    }

    @MainActor
    func testTypedAnswerReplacesSelectionAndIncompleteAnswersStayLocal() throws {
        let input = try XCTUnwrap(CodexInput(message: request([theme, ["id": "why", "question": "Why?"]])))
        let first = input.prompts[0], second = input.prompts[1]
        XCTAssertNil(input.result())
        XCTAssertNil(input.result(skipping: true))
        input.select(0, for: first)
        XCTAssertEqual(input.answers(for: first), ["Indigo"])
        input.type(" Mint ", for: first)
        input.type("\n", for: second)
        XCTAssertNil(input.result())
        input.type("It fits", for: second)
        XCTAssertEqual(input.result()?["answers"] as? [String: [String: [String]]],
                       ["theme": ["answers": ["Mint"]], "why": ["answers": ["It fits"]]])
        input.sending = true
        input.select(0, for: first)
        XCTAssertEqual(input.answers(for: first), ["Mint"])
    }

    @MainActor
    func testAnswersRespectOptionsPrivacyAndOptionalRequests() throws {
        var multi = theme
        multi["multiSelect"] = true
        let input = try XCTUnwrap(CodexInput(message: request([multi, ["id": "key", "question": "Key?", "isSecret": true]], blocking: false)))
        let first = input.prompts[0], second = input.prompts[1]
        input.select(1, for: first)
        input.select(0, for: first)
        XCTAssertEqual(input.answers(for: first), ["Indigo", "Mint"])
        input.select(0, for: first)
        XCTAssertEqual(input.answers(for: first), ["Mint"])
        XCTAssertTrue(second.secret)
        input.type("  x  ", for: second)
        XCTAssertEqual(input.answers(for: second), ["  x  "])
        XCTAssertEqual(input.result(skipping: true)?["answers"] as? [String: [String: [String]]], [:])
        XCTAssertNil(CodexInput(message: request([theme, theme])))
        XCTAssertNil(CodexInput(message: request([])))
        XCTAssertNil(CodexInput(message: request([["id": "bad"]])))
    }

    @MainActor
    func testQueueIsScopedToOneSessionTurnAndRequest() async throws {
        let manager = CodexManager(), tab = UUID(), other = UUID()
        manager.register(tabID: tab, threadID: "root")
        manager.register(tabID: other, threadID: "other")
        var last: CodexStatus?
        manager.onStatus = { if $0 == tab { last = $1 } }
        manager.receive(["method": "turn/started", "params": ["threadId": "root", "turn": ["id": "t"]]], owner: tab)
        manager.receive(request([theme]), owner: other)
        manager.receive(request([theme], turn: "old"), owner: tab)
        XCTAssertNil(manager.question(for: tab))
        manager.receive(request([theme]), owner: tab)
        let input = try XCTUnwrap(manager.question(for: tab))
        input.select(0, for: input.prompts[0])
        manager.receive(request([theme]), owner: tab)
        manager.receive(request([theme], id: 2), owner: tab)
        XCTAssertEqual(manager.questions["root"]?.count, 2)
        XCTAssertTrue(manager.question(for: tab) === input)
        XCTAssertNil(manager.question(for: other))
        XCTAssertEqual(last?.kind, "question")
        XCTAssertEqual(last?.state, .blocked)
        manager.receive(["method": "serverRequest/resolved", "params": ["requestId": 1]], owner: other)
        XCTAssertTrue(manager.question(for: tab) === input)
        manager.receive(["method": "serverRequest/resolved", "params": ["requestId": 1]], owner: tab)
        XCTAssertEqual(manager.question(for: tab)?.itemID, "item-2")
        await manager.submit(input, tabID: tab)
        XCTAssertNil(input.error, "An old card must never try to send an answer")
        manager.receive(["method": "item/completed", "params": ["threadId": "root", "turnId": "t", "item": ["id": "item-2"]]], owner: tab)
        XCTAssertNil(manager.question(for: tab))
        XCTAssertEqual(last?.state, .working)
        manager.receive(request([theme], id: 3, blocking: false), owner: tab)
        XCTAssertEqual(last?.kind, "optionalQuestion")
        XCTAssertEqual(last?.state, .working)
        manager.receive(["method": "turn/completed", "params": ["threadId": "root", "turn": ["id": "t"]]], owner: tab)
        manager.receive(request([theme]), owner: tab)
        XCTAssertNil(manager.question(for: tab))
        XCTAssertEqual(last?.state, .done)
    }

    /// Claude Code takes own words beside the ticks of a question with several choices.
    @MainActor
    func testClaudeGetsTheTicksAndWhatWasTyped() throws {
        let options = ["iOS", "Android", "Web"].map { ["label": $0] }
        let request = try XCTUnwrap(ClaudeRequest(["tool_name": "AskUserQuestion", "tool_input": ["questions": [
            ["question": "Which platforms?", "header": "Platforms", "multiSelect": true, "options": options],
            ["question": "Which first?", "header": "First", "multiSelect": false, "options": options],
        ]]]))
        let input = ClaudeInput(request), several = input.prompts[0], one = input.prompts[1]
        var changes = 0
        let watching = input.objectWillChange.sink { changes += 1 }
        input.type("and the watch ", for: several)
        XCTAssertEqual(changes, 1)
        XCTAssertEqual(input.answers(for: several), ["and the watch"], "it is an answer by itself")
        input.select(1, for: several); input.select(0, for: several)
        XCTAssertEqual(input.text(for: several), "and the watch ")
        XCTAssertNil(input.result)
        input.type("the web", for: one); input.select(0, for: one)
        XCTAssertEqual(input.text(for: one), "", "there one takes the place of the other")
        XCTAssertEqual(input.result, ["Which platforms?": "iOS, Android, and the watch", "Which first?": "iOS"])
        input.type("", for: several)
        XCTAssertEqual(input.answers(for: several), ["iOS", "Android"])
        withExtendedLifetime(watching) {}
    }

    @MainActor
    func testChildQuestionsAndApprovalsDoNotHideEachOtherPermanently() throws {
        let manager = CodexManager(), tab = UUID()
        manager.register(tabID: tab, threadID: "root")
        var last: CodexStatus?
        manager.onStatus = { _, state in last = state }
        manager.receive(["method": "thread/started", "params": ["thread": [
            "id": "child", "parentThreadId": "root", "agentNickname": "Designer"
        ]]], owner: tab)
        manager.receive(["method": "turn/started", "params": ["threadId": "root", "turn": ["id": "t"]]], owner: tab)
        manager.receive(request([theme], thread: "child"), owner: tab)
        let question = try XCTUnwrap(manager.question(for: tab))
        XCTAssertEqual(manager.source(of: question, in: tab), "Designer")
        XCTAssertEqual(manager.agents[tab]?.first?.state, "waiting")
        manager.receive(["id": 2, "method": "item/fileChange/requestApproval", "params": ["threadId": "root", "turnId": "t"]], owner: tab)
        XCTAssertEqual(last?.kind, "permission")
        manager.receive(["method": "serverRequest/resolved", "params": ["threadId": "root", "requestId": 2]], owner: tab)
        XCTAssertEqual(last?.kind, "question")
        XCTAssertTrue(manager.question(for: tab) === question)
        manager.receive(["method": "item/completed", "params": ["threadId": "root", "item": [
            "type": "subAgentActivity", "agentThreadId": "child", "kind": "completed"
        ]]], owner: tab)
        XCTAssertNil(manager.question(for: tab))
        XCTAssertEqual(last?.state, .working)
    }

    @MainActor
    func testChangingViewsKeepsClaudeDraftOnlyForTheSameTool() {
        let models = TranscriptModels(), tab = UUID()
        let original = models.answer(for: tab, tool: "a")
        original.text[0] = "Mint"
        original.responding = true
        XCTAssertTrue(models.answer(for: tab, tool: "a").responding)
        XCTAssertEqual(models.answer(for: tab, tool: "a").text[0], "Mint")
        XCTAssertNil(models.answer(for: UUID(), tool: "a").text[0])
        XCTAssertTrue(models.answer(for: tab, tool: "b").text.isEmpty)
        models.clearAnswer(tab)
        XCTAssertFalse(models.answer(for: tab, tool: "a") === original)
    }

    @MainActor
    func testCurrentAndNextTurnPermissionsStayDistinct() {
        let manager = CodexManager(), tab = UUID()
        manager.register(tabID: tab, threadID: "root")
        func set(_ sandbox: String) {
            let settings: [String: Any] = ["model": "m", "approvalPolicy": "on-request", "approvalsReviewer": "user",
                                          "sandboxPolicy": ["type": sandbox]]
            manager.receive(["method": "thread/settings/updated", "params": ["threadId": "root", "threadSettings": settings]], owner: tab)
        }
        set("workspaceWrite")
        manager.receive(["method": "turn/started", "params": ["threadId": "root", "turn": ["id": "t"]]], owner: tab)
        set("readOnly")
        XCTAssertEqual(manager.activePermissions[tab], .ask)
        XCTAssertEqual(manager.settings[tab]?.permission, .readOnly)
        manager.receive(["method": "turn/completed", "params": ["threadId": "root", "turn": ["id": "t"]]], owner: tab)
        XCTAssertNil(manager.activePermissions[tab])
        manager.receive(["method": "turn/started", "params": ["threadId": "root", "turn": ["id": "u"]]], owner: tab)
        XCTAssertEqual(manager.activePermissions[tab], .readOnly)
    }

    func testClaudeFooterIsAuthoritativeAndQuestionsAreNotPermissions() {
        let prompt = ["Tip: default permission mode (including Plan Mode)", "────────────", "❯", "────────────"]
        XCTAssertEqual(ClaudeScreen.permissionMode(prompt + ["⏵⏵ accept edits on (shift+tab to cycle)"]), "accept edits")
        XCTAssertEqual(ClaudeScreen.permissionMode(prompt + ["⏸ plan mode on (shift+tab to cycle)"]), "plan")
        XCTAssertEqual(ClaudeScreen.permissionMode(prompt + ["manual mode on (shift+tab to cycle)"]), "default")
        XCTAssertEqual(ClaudeScreen.permissionMode(prompt + ["⏵⏵ bypass permissions on (shift+tab to cycle)"]), "bypass")
        XCTAssertEqual(ClaudeScreen.permissionMode(prompt + ["? for shortcuts"]), "default")
        XCTAssertNil(ClaudeScreen.permissionMode(["Tip: Try plan mode on your next turn"]))
        // As Claude Code 2.1.358 draws them: what stands in place of the mode doesn't say which it is.
        for hint in ["  paste again to expand", "  ctrl+c again to exit", "  ! for shell mode        esc twice to clear input"] {
            XCTAssertNil(ClaudeScreen.permissionMode(prompt + [hint, "", "  ⏺ main"]), hint)
        }
        XCTAssertEqual(ClaudeScreen.permissionMode(prompt + ["  -- INSERT -- ⏵⏵ bypass permissions on (shift+tab to cycle) · ← for agents"]), "bypass")
        XCTAssertEqual(ClaudeScreen.permissionMode(prompt + ["  -- INSERT -- ⏸ manual mode on"]), "default")
        // An older one says nothing for the asking mode, or only that it works.
        for footer in ["", "  esc to interrupt"] { XCTAssertEqual(ClaudeScreen.permissionMode(prompt + [footer]), "default") }
        var rt = TabRuntime(provider: .claude, statusState: .blocked, statusDetail: "approve AskUserQuestion: Theme", statusKind: "permission")
        XCTAssertTrue(rt.hasInputDialog)
        XCTAssertTrue(rt.awaitsQuestion)
        XCTAssertFalse(rt.awaitsPermission)
        rt.statusDetail = "approve Write: example.txt"
        XCTAssertTrue(rt.awaitsPermission)
        XCTAssertFalse(rt.awaitsQuestion)
        rt.statusState = .working
        rt.statusKind = "optionalQuestion"
        XCTAssertTrue(rt.needsDecision)
        XCTAssertFalse(rt.hasInputDialog)
    }
}
