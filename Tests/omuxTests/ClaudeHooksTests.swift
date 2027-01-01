import XCTest
import OmuxCLIProtocol
@testable import omux
@testable import OmuxCore

/// What Claude Code tells omux itself. The payloads are as Claude Code 2.1.358 writes them.
final class ClaudeHooksTests: XCTestCase {
    private let bash: [String: Any] = [
        "session_id": "ce60b637", "transcript_path": "/secret/path.jsonl", "permission_mode": "default",
        "context_window": ["context_window_size": 1_000_000], "hook_event_name": "PermissionRequest", "tool_name": "Bash",
        "tool_input": ["command": "curl -s http://127.0.0.1:9/ ; echo done", "description": "Check a closed port"],
        "permission_suggestions": [["type": "addRules", "rules": [["toolName": "Bash", "ruleContent": "curl -s http://127.0.0.1:9/"]],
                                    "behavior": "allow", "destination": "localSettings"]],
    ]
    private let ask: [String: Any] = [
        "tool_name": "AskUserQuestion",
        "tool_input": ["questions": [
            ["question": "Which color?", "header": "Color", "multiSelect": false, "options": [["label": "Red", "description": "warm"], ["label": "Blue"]]],
            ["question": "Which sizes?", "header": "Size", "multiSelect": true, "options": [["label": "Small"], ["label": "Large"]]],
        ]],
    ]

    private func json(_ object: Any) -> Data { try! JSONSerialization.data(withJSONObject: object) }
    private func object(_ data: Data?) throws -> [String: Any] {
        try XCTUnwrap(JSONSerialization.jsonObject(with: XCTUnwrap(data)) as? [String: Any])
    }

    // MARK: On the wire

    func testOnlyWhatOmuxShowsIsSentAndLongTextIsCut() throws {
        var payload = bash
        payload["tool_input"] = ["content": String(repeating: "x", count: 90_000), "file_path": "/a"]
        let request = try XCTUnwrap(ClaudeHook.request(event: "PermissionRequest", input: json(payload)))
        XCTAssertEqual(request.command, "hook")
        XCTAssertEqual(request.name, "PermissionRequest")
        let sent = try object(Data(try XCTUnwrap(request.text).utf8))
        XCTAssertNil(sent["transcript_path"])
        let input = try XCTUnwrap(sent["tool_input"] as? [String: Any])
        XCTAssertEqual((input["content"] as? String)?.count, 40_002)
        XCTAssertEqual(input["file_path"] as? String, "/a")
        XCTAssertEqual(sent["shortened"] as? Bool, true)
        // A list that goes on says so as well.
        for (count, cut) in [(200, false), (201, true)] {
            payload["tool_name"] = "mcp__files__remove"
            payload["tool_input"] = ["paths": Array(repeating: "a", count: count)]
            let sent = try object(Data(try XCTUnwrap(ClaudeHook.request(event: "PermissionRequest", input: json(payload))?.text).utf8))
            XCTAssertEqual(sent["shortened"] as? Bool, cut ? true : nil)
            XCTAssertEqual(ClaudeRequest(sent)?.notes, cut ? ["Too long to show in full"] : [])
        }
        XCTAssertNil(ClaudeHook.request(event: "PreCompact", input: json(payload)))
        XCTAssertNil(ClaudeHook.request(event: "Stop", input: Data("nope".utf8)))
    }

    func testWhatASessionRunsOnAndLeavesRunningIsSentAlong() throws {
        let stop: [String: Any] = ["model": "claude-sonnet-5-6", "effort": ["level": "high"], "last_assistant_message": "Done.",
                                   "background_tasks": [["id": "b1", "type": "shell", "status": "running", "description": "Serve", "command": "npm run dev"]]]
        let sent = try object(Data(try XCTUnwrap(ClaudeHook.request(event: "Stop", input: json(stop))?.text).utf8))
        XCTAssertEqual(Set(sent.keys), ["model", "effort", "background_tasks"])
        let start = try object(Data(try XCTUnwrap(ClaudeHook.request(event: "SessionStart", input: json(["source": "clear", "session_id": "a", "transcript_path": "/p/a.jsonl", "cwd": "/a"]))?.text).utf8))
        XCTAssertEqual(start as NSDictionary, ["source": "clear", "session_id": "a", "transcript_path": "/p/a.jsonl"])
    }

    func testAnswersBecomeWhatClaudeCodeExpects() throws {
        func decision(_ answer: ClaudeHook.Decision, _ payload: [String: Any]) throws -> [String: Any] {
            let output = try object(ClaudeHook.output(for: answer.encoded, input: json(payload)))
            let specific = try XCTUnwrap(output["hookSpecificOutput"] as? [String: Any])
            XCTAssertEqual(specific["hookEventName"] as? String, "PermissionRequest")
            return try XCTUnwrap(specific["decision"] as? [String: Any])
        }
        let once = try decision(.allow(permissions: nil, answers: nil), bash)
        XCTAssertEqual(once as NSDictionary, ["behavior": "allow"])
        let always = try decision(.allow(permissions: json(bash["permission_suggestions"]!), answers: nil), bash)
        XCTAssertEqual(always["updatedPermissions"] as? NSArray, bash["permission_suggestions"] as? NSArray)
        XCTAssertEqual(try decision(.deny(message: "No.", stop: true), bash) as NSDictionary, ["behavior": "deny", "message": "No.", "interrupt": true])
        XCTAssertEqual(try decision(.deny(message: "Later."), bash) as NSDictionary, ["behavior": "deny", "message": "Later."])
        let answered = try decision(.allow(permissions: nil, answers: ["Which color?": "Blue"]), ask)
        let input = try XCTUnwrap(answered["updatedInput"] as? [String: Any])
        XCTAssertEqual(input["answers"] as? [String: String], ["Which color?": "Blue"])
        XCTAssertEqual((input["questions"] as? [Any])?.count, 2)
        // A plan counts as approved only with its input, and it is the whole plan, not the shown part.
        let plan = String(repeating: "Step. ", count: 20_000)
        let approved = try decision(.allow(permissions: nil, answers: nil), ["tool_name": "ExitPlanMode", "tool_input": ["plan": plan]])
        XCTAssertEqual((approved["updatedInput"] as? [String: Any])?["plan"] as? String, plan)
        XCTAssertNil(ClaudeHook.output(for: "{}", input: json(bash)))
    }

    // MARK: What is asked

    func testRequestsSayInFullWhatWillHappen() throws {
        let request = try XCTUnwrap(ClaudeRequest(bash))
        XCTAssertEqual(request.detail, "Check a closed port\ncurl -s http://127.0.0.1:9/ ; echo done")
        XCTAssertEqual(request.rules.map(\.title), ["Always allow Bash(curl -s http://127.0.0.1:9/) in this project"])
        XCTAssertNil(request.agent)
        let edit = try XCTUnwrap(ClaudeRequest(["tool_name": "Edit", "agent_id": "a1", "agent_type": "Explore",
                                                "tool_input": ["file_path": "/p/a.swift", "old_string": "one", "new_string": "two"]]))
        XCTAssertEqual(edit.detail, "Edit /p/a.swift")
        XCTAssertEqual(edit.tool.old, "one"); XCTAssertEqual(edit.tool.new, "two")
        XCTAssertEqual(edit.agent, "Explore")
        let mcp = try XCTUnwrap(ClaudeRequest(["tool_name": "mcp__shop__refund_order", "tool_input": ["order": "/42"]]))
        XCTAssertEqual(mcp.detail, "Use refund_order from shop\norder: /42")
        XCTAssertNil(ClaudeRequest(["tool_input": [:]]))
    }

    /// What the user would only find out afterwards: it stands apart from the request's own words.
    func testWhatIsEasilyOverlookedIsSaid() throws {
        func notes(_ tool: String, _ input: [String: Any]) throws -> [String] {
            try PermissionRequest.claudeCode(XCTUnwrap(ClaudeRequest(["tool_name": tool, "tool_input": input]))).notes
        }
        let file = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try Data("old".utf8).write(to: file)
        defer { try? FileManager.default.removeItem(at: file) }
        XCTAssertEqual(try notes("Bash", ["command": "npm test"]), [])
        XCTAssertEqual(try notes("Bash", ["command": "npm test", "dangerouslyDisableSandbox": true]), ["Outside the sandbox"])
        XCTAssertEqual(try notes("Edit", ["file_path": "/p/a", "old_string": "a", "new_string": "b", "replace_all": false]), [])
        XCTAssertEqual(try notes("Edit", ["file_path": "/p/a", "old_string": "a", "new_string": "b", "replace_all": true]), ["Replaces every occurrence"])
        XCTAssertEqual(try notes("Write", ["file_path": file.path, "content": "new"]), ["Replaces the file"])
        XCTAssertEqual(try notes("Write", ["file_path": file.path + "2", "content": "new"]), [])
        XCTAssertEqual(try notes("Write", ["file_path": "/p/a", "content": String(repeating: "x", count: 30_000)]), ["Too long to show in full"])
        XCTAssertEqual(try notes("NotebookEdit", ["notebook_path": "/p/a.ipynb", "edit_mode": "delete", "new_source": ""]), ["Deletes a cell"])

        var outside = bash
        outside["tool_input"] = ["command": "npm test", "description": "Run the tests", "dangerouslyDisableSandbox": true]
        let shown = PermissionRequest.claudeCode(try XCTUnwrap(ClaudeRequest(outside)))
        XCTAssertEqual(shown.heading, "Run the tests")
        XCTAssertEqual(shown.subject, "npm test")
    }

    /// A file by its place in the session's folder, and any other by its whole path.
    func testAFileIsNamedByItsPlaceInTheSessionsFolder() throws {
        func detail(_ path: String) throws -> String {
            let payload: [String: Any] = ["tool_name": "Edit", "cwd": "/p/src", "tool_input": ["file_path": path, "old_string": "a", "new_string": "b"]]
            let sent = try XCTUnwrap(ClaudeHook.request(event: "PermissionRequest", input: json(payload), folder: "/p")?.text)
            return try XCTUnwrap(ClaudeRequest(object(Data(sent.utf8)))).detail
        }
        XCTAssertEqual(try detail("/p/src/a.swift"), "Edit src/a.swift")
        XCTAssertEqual(try detail("/etc/hosts"), "Edit /etc/hosts")
        XCTAssertEqual(try detail("/p/../etc/hosts"), "Edit /p/../etc/hosts")
    }

    func testAnEditIsShownWithTheLinesAroundIt() {
        let old = (1...20).map { "line \($0)" }.joined(separator: "\n")
        let shown = DiffPreview.lines(old: old, new: old.replacingOccurrences(of: "line 10\n", with: "ten\n"))
        XCTAssertEqual(shown.map(\.text), ["", "line 8", "line 9", "line 10", "ten", "line 11", "line 12", ""])
        XCTAssertEqual(shown.map(\.kind), [.gap, .same, .same, .removed, .added, .same, .same, .gap])
        XCTAssertEqual(DiffPreview.lines(old: nil, new: old).count, 20)
        XCTAssertEqual(DiffPreview.lines(old: "a\n", new: "a"), [])
    }

    func testARuleOmuxCantDescribeIsNotOffered() {
        func title(_ update: [String: Any]) -> String? { ClaudeRequest.title(of: update) }
        XCTAssertEqual(title(["type": "setMode", "mode": "acceptEdits", "destination": "session"]), "Allow all edits for this session")
        XCTAssertEqual(title(["type": "addDirectories", "directories": ["/tmp/a"], "destination": "session"]), "Allow access to /tmp/a for this session")
        XCTAssertEqual(title(["type": "addRules", "behavior": "allow", "rules": [["toolName": "WebFetch"], ["toolName": "Bash", "ruleContent": "ls:*"]], "destination": "userSettings"]),
                       "Always allow WebFetch, Bash(ls:*) in all projects")
        XCTAssertNil(title(["type": "setMode", "mode": "bypassPermissions", "destination": "session"]))
        XCTAssertNil(title(["type": "addRules", "behavior": "deny", "rules": [["toolName": "Bash"]], "destination": "session"]))
        XCTAssertNil(title(["type": "addRules", "behavior": "allow", "rules": [["toolName": "Bash"]], "destination": "elsewhere"]))
        XCTAssertNil(title(["type": "removeRules", "destination": "session"]))
    }

    // MARK: Following a session

    @MainActor
    func testARequestGoesAwayWhenClaudeCodeMovesOn() throws {
        let link = ClaudeLink()
        link.receive("PermissionRequest", bash)
        XCTAssertEqual(link.window, 1_000_000)
        XCTAssertNotNil(link.request)
        var other = bash
        other["tool_input"] = ["command": "ls"]
        link.receive("PostToolUse", other)
        XCTAssertNotNil(link.request, "another command finishing answers nothing")
        link.receive("PostToolUse", bash)
        XCTAssertNil(link.request)

        link.receive("PermissionRequest", bash)
        link.settle()
        XCTAssertNotNil(link.request, "a request that just came may be newer than the status")
        link.settle(blockedUntil: Date().addingTimeInterval(-5))
        XCTAssertNotNil(link.request, "asked since, which in auto mode doesn't block the session")
        link.settle(blockedUntil: Date().addingTimeInterval(2))
        XCTAssertNil(link.request)
    }

    private func from(_ agent: String, _ payload: [String: Any]) -> [String: Any] {
        payload.merging(["agent_id": agent, "agent_type": "general-purpose"]) { $1 }
    }

    @MainActor
    func testWhatABackgroundAgentAsksStandsUntilItIsAnswered() {
        let link = ClaudeLink()
        link.receive("PermissionRequest", from("a1", bash))
        link.receive("PermissionRequest", bash)
        link.receive("PermissionRequest", from("a2", bash))
        XCTAssertEqual(link.requests.map(\.agentID), ["agent-a1", nil, "agent-a2"], "one after the other, as they came")
        link.settle(blockedUntil: Date().addingTimeInterval(60))
        XCTAssertEqual(link.requests.map(\.agentID), ["agent-a1", "agent-a2"], "the session's status says nothing about its agents")
        link.receive("Stop", [:])
        // The same command, run by the session itself and by one of the two.
        link.receive("PostToolUse", bash)
        XCTAssertEqual(link.requests.count, 2)
        link.receive("PostToolUse", from("a1", bash))
        XCTAssertEqual(link.requests.map(\.agentID), ["agent-a2"])
        link.reset()
        XCTAssertNil(link.request)
        XCTAssertFalse(link.connected)
    }

    /// A request omux holds: its reply, and the end the tool reads the answer at.
    private func held() -> (reply: HeldReply, tool: FileHandle) {
        var ends: [Int32] = [0, 0]
        XCTAssertEqual(socketpair(AF_UNIX, SOCK_STREAM, 0, &ends), 0)
        return (HeldReply(ends[0]), FileHandle(fileDescriptor: ends[1], closeOnDealloc: true))
    }

    /// Until Claude Code has gone on its prompt is still on the screen. The card stays over it,
    /// and nothing can be answered on it a second time.
    @MainActor
    func testTheAnsweredCardStaysUntilClaudeCodeHasGoneOn() async throws {
        let link = ClaudeLink(), yes = ClaudeHook.Decision.allow(permissions: nil, answers: nil)
        var tools: [FileHandle] = []
        func ask(_ payload: [String: Any]) -> UUID {
            let end = held()
            tools.append(end.tool)
            link.receive("PermissionRequest", payload, reply: end.reply)
            return link.requests.last!.id
        }
        let own = ask(bash)
        XCTAssertTrue(link.answer(own, yes))
        XCTAssertEqual(link.shown?.id, own)
        XCTAssertNil(link.request)
        XCTAssertFalse(link.answer(own, yes))
        let agent = ask(from("a1", bash))
        XCTAssertEqual(link.shown?.id, own)
        XCTAssertFalse(link.answer(agent, yes), "its card isn't up yet")
        link.goneOn()
        XCTAssertEqual(link.shown?.id, agent)
        XCTAssertTrue(link.answer(agent, yes))
        XCTAssertNil(link.shown, "its prompt was never on the session's screen")

        // The next prompt, and the end of the tool, say that it has gone on too.
        let first = ask(bash)
        link.answer(first, yes)
        var next = bash
        next["tool_input"] = ["command": "ls"]
        let second = ask(next)
        XCTAssertEqual(link.request?.id, second)
        link.answer(second, yes)
        link.receive("PostToolUse", next)
        XCTAssertNil(link.shown)

        // Several at once: the next one is up right away.
        let one = ask(bash), other = ask(from("a2", next)), last = ask(next)
        for (id, following) in [(one, other), (other, last)] {
            XCTAssertTrue(link.answer(id, yes, onScreen: true))
            XCTAssertEqual(link.request?.id, following)
        }
        link.answer(last, yes)
        XCTAssertEqual(link.shown?.id, last)
        link.goneOn()

        // Claude Code can wait for an agent: then its prompt is on the session's screen.
        let waited = ask(from("a1", bash))
        link.answer(waited, yes, onScreen: true)
        XCTAssertEqual(link.shown?.id, waited)
        link.receive("PostToolUse", from("a1", bash))
        XCTAssertNil(link.shown)

        // It got the answer and asks all the same: that is said, until it does something else.
        link.answer(ask(bash), yes, within: .milliseconds(20))
        try await Task.sleep(for: .milliseconds(80))
        XCTAssertNil(link.shown)
        XCTAssertTrue(link.again)
        link.receive("PostToolUse", bash)
        XCTAssertFalse(link.again)

        // What was chosen for a question stays in sight as well.
        let question = ask(self.ask), input = try XCTUnwrap(link.questions)
        link.answer(question, yes)
        XCTAssertTrue(link.questions === input)
        XCTAssertTrue(input.sending)
        link.goneOn()
        XCTAssertNil(link.questions)
    }

    /// The chat knows a refusal by its first words. What follows is for Claude, unless the user said it.
    func testARefusalIsNoFailureInTheChat() throws {
        func message(_ refusal: Refusal) throws -> String {
            guard case let .deny(message, _) = refusal.decision else { return "" }
            return try XCTUnwrap(message)
        }
        for refusal in [Refusal.tool, .agentTool, .plan, .question, .saying("Use pnpm.")] {
            let said = try message(refusal)
            XCTAssertEqual(ToolWords.outcome(of: "Bash", text: said, error: true), "Declined")
            if case .saying = refusal { XCTAssertEqual(ToolWords.trouble(in: said), "Use pnpm.") }
            else { XCTAssertNil(ToolWords.trouble(in: said), said) }
        }
    }

    /// Denying what an agent wants doesn't stop it, as in the terminal, and neither does saying
    /// what to do instead.
    @MainActor
    func testDenyStopsOnlyTheSessionItself() throws {
        _ = NSApplication.shared
        let other = TabItem(name: "Write tests"), tab = TabItem(name: "Fix login")
        let store = Store(testing: [TabGroup(name: "Studio", tabs: [other, tab])], runtime: [tab.id: TabRuntime(provider: .claude, busy: true, statusState: .working)])
        store.selectedTabID = other.id
        let link = ClaudeHooks.shared.link(tab.id)
        defer { ClaudeHooks.shared.forget(tab.id) }
        link.onRequests = { store.applyAsk(link.shown?.ask, for: tab.id) }
        func deny(_ payload: [String: Any], saying words: String? = nil) throws -> [String: Any] {
            let end = held()
            link.receive("PermissionRequest", payload, reply: end.reply)
            XCTAssertTrue(store.answerPermission(tab.id, request: .claudeCode(try XCTUnwrap(link.request)), choice: .deny, saying: words))
            XCTAssertTrue(store.runtime[tab.id]?.needsDecision == (payload["agent_id"] == nil), "the card is up until it has gone on")
            link.goneOn()
            XCTAssertFalse(store.runtime[tab.id]?.needsDecision ?? true)
            let answer = try JSONDecoder().decode(CLIResponse.self, from: end.tool.readToEnd() ?? Data())
            let output = try object(ClaudeHook.output(for: XCTUnwrap(answer.result), input: json(payload)))
            return try XCTUnwrap((output["hookSpecificOutput"] as? [String: Any])?["decision"] as? [String: Any])
        }
        XCTAssertEqual(try deny(bash)["interrupt"] as? Bool, true)
        XCTAssertNotEqual(try deny(from("a1", bash))["interrupt"] as? Bool, true)
        let told = try deny(bash, saying: "Use pnpm.")
        XCTAssertNotEqual(told["interrupt"] as? Bool, true)
        XCTAssertEqual((told["message"] as? String).flatMap(ToolWords.trouble), "Use pnpm.")
    }

    /// Read off the screen, the prompt of an agent would be there to answer a second time.
    @MainActor
    func testAnAgentsCardStaysWhileItsPromptIsOnTheScreen() throws {
        _ = NSApplication.shared
        let tab = TabItem(name: "Fix login")
        let store = Store(testing: [TabGroup(name: "Studio", tabs: [tab])], runtime: [tab.id: TabRuntime(provider: .claude, busy: true, statusState: .working)])
        let link = ClaudeHooks.shared.link(tab.id)
        defer { ClaudeHooks.shared.forget(tab.id) }
        link.onRequests = { store.applyAsk(link.shown?.ask, for: tab.id) }
        func status(_ state: TabRuntime.StatusState, _ command: String? = nil) {
            store.applyStatus(state, kind: command.map { _ in "permission" }, message: command.map { "approve Bash: " + $0 }, children: [], for: tab.id)
        }
        func answer() throws -> ClaudeRequest? {
            let end = held()
            link.receive("PermissionRequest", from("a1", bash), reply: end.reply)
            XCTAssertTrue(store.answerPermission(tab.id, request: .claudeCode(try XCTUnwrap(link.request)), choice: .allow))
            return link.shown
        }
        XCTAssertNil(try answer(), "a background agent's never was there")
        status(.blocked, "npm test")
        XCTAssertNil(try answer(), "that is another one")
        XCTAssertFalse(link.again)
        status(.blocked, "curl -s http://127.0.0.1:9/ ; echo done")
        XCTAssertTrue(link.again, "in auto mode it comes up only after the answer")
        XCTAssertNotNil(try answer())
        status(.working)
        XCTAssertNil(link.shown)
        XCTAssertFalse(link.again)
        XCTAssertFalse(store.runtime[tab.id]?.needsDecision ?? true)
    }

    /// Another hook can answer a server's form before Claude Code shows it, and then no hook says so.
    @MainActor
    func testAFormThatNeverCameUpIsGoneAfterTheTurn() async throws {
        _ = NSApplication.shared
        let tab = TabItem(name: "Fix login")
        let store = Store(testing: [TabGroup(name: "Studio", tabs: [tab])], runtime: [tab.id: TabRuntime(provider: .claude, busy: true, statusState: .working)])
        let link = ClaudeHooks.shared.link(tab.id)
        defer { ClaudeHooks.shared.forget(tab.id) }
        link.receive("Elicitation", ["mcp_server_name": "demo", "message": "Which customer?"])
        try await Task.sleep(for: .milliseconds(350))
        link.receive("Stop", [:])
        store.applyStatus(.done, kind: nil, message: nil, children: [], for: tab.id)
        for _ in 0..<40 where link.form != nil { try await Task.sleep(for: .milliseconds(50)) }
        XCTAssertNil(link.form)
    }

    func testAnAgentGoesByWhatItWasSentToDo() throws {
        let request = try XCTUnwrap(ClaudeRequest(from("a1", bash)))
        func agent(_ id: String, _ description: String) -> SubAgent {
            SubAgent(id: id, type: "general-purpose", description: description, background: true, depth: 1, finished: false,
                     started: Date(), transcript: URL(fileURLWithPath: "/x"), toolCount: 0)
        }
        XCTAssertEqual(request.asker(among: [agent("agent-a2", "Read the docs"), agent("agent-a1", "Look around")]), "Agent “Look around”")
        XCTAssertEqual(request.asker(among: []), "general-purpose agent", "its files aren't read yet")
        XCTAssertEqual(ClaudeRequest(bash.merging(["agent_id": "a1"]) { $1 })?.asker(among: []), "Background agent")
        XCTAssertNil(ClaudeRequest(bash)?.asker(among: [agent("agent-a1", "Look around")]))
    }

    /// The hook and the terminal's status say the same thing on separate ways.
    func testASessionReadsTheSameWhicheverSaysThatItWaits() throws {
        func hook(_ tool: String, _ input: [String: Any]) throws -> TabRuntime {
            var rt = TabRuntime(provider: .claude, statusState: .working)
            rt.asks = try XCTUnwrap(ClaudeRequest(["tool_name": tool, "tool_input": input])).ask
            return rt
        }
        func terminal(_ message: String, _ kind: String = "permission") -> TabRuntime {
            TabRuntime(provider: .claude, statusState: .blocked, statusDetail: message, statusKind: kind)
        }
        for (asked, said) in [(try hook("Bash", ["command": "npm test", "description": "Run the tests"]), terminal("approve Bash: npm test")),
                              (try hook("mcp__shop__refund_order", ["order": 1]), terminal("approve shop - refund_order (MCP)")),
                              (try hook("SomeTool", [:]), terminal("permission prompt")),
                              (try hook("ExitPlanMode", ["plan": "# Plan"]), terminal("approve plan")),
                              (try hook("AskUserQuestion", ask["tool_input"] as! [String: Any]), terminal("Which color?", "question"))] {
            XCTAssertEqual(asked.statusLine(), said.statusLine())
            XCTAssertEqual(asked.awaitsPermission, said.awaitsPermission, said.statusDetail ?? "")
            XCTAssertEqual(asked.shownState, .blocked)
            XCTAssertTrue(asked.needsDecision)
            XCTAssertFalse(asked.hasInputDialog, "a message still goes to a session that works on")
        }
        XCTAssertEqual(try hook("Bash", ["command": "npm test"]).statusLine(), "Needs you · Bash: npm test")
        XCTAssertEqual(try hook("Edit", ["file_path": "/p/src/a.ts", "old_string": "a", "new_string": "b"]).statusLine(), "Needs you · Edit: a.ts")
        XCTAssertEqual(terminal("approve plan").statusLine(), "Plan ready to review")
        // The terminal can have other words for a tool than omux knows.
        var odd = terminal("approve Edit Notebook: a.ipynb")
        XCTAssertFalse(odd.awaitsPermission)
        odd.asks = try hook("NotebookEdit", ["notebook_path": "/p/a.ipynb"]).asks
        XCTAssertTrue(odd.awaitsPermission)
    }

    /// By the words of its status, as Claude Code 2.1.358 has them: why it asks is read off the
    /// screen, and another request's prompt can be there.
    func testARequestKnowsWhetherItsPromptIsOnTheScreen() throws {
        func onScreen(_ status: String?, _ tool: String, _ input: [String: Any]) throws -> Bool {
            try XCTUnwrap(ClaudeRequest(["tool_name": tool, "tool_input": input])).isOnScreen(status)
        }
        let test = ["command": "npm test"]
        XCTAssertTrue(try onScreen("approve Bash: npm test", "Bash", test))
        for other in ["approve Bash: npm test && npm publish", "approve Bash: cd a && npm test", "approve Write: /p/npm test", "approve plan", "permission prompt", nil] {
            XCTAssertFalse(try onScreen(other, "Bash", test), other ?? "nothing")
        }
        XCTAssertTrue(try onScreen(#"approve Bash: echo 'a: b' > "ü ß.txt" && \ echo 'two spaces'"#, "Bash",
                                   ["command": "echo  'a: b'  > \"ü ß.txt\" && \\\n   echo 'two  spaces'\n"]))
        let edit = ["file_path": "/p/src/a.ts", "old_string": "a", "new_string": "b"]
        XCTAssertTrue(try onScreen("approve Update: /p/src/a.ts", "Edit", edit))
        XCTAssertFalse(try onScreen("approve Update: /p/lib/a.ts", "Edit", edit))
        XCTAssertTrue(try onScreen("approve Fetch: https://example.com/a?x=1", "WebFetch", ["url": "https://example.com/a?x=1", "prompt": "Sum it up"]))
        XCTAssertTrue(try onScreen("approve shop - refund_order (MCP)", "mcp__shop__refund_order", ["order": 1, "url": "/42"]))
        XCTAssertFalse(try onScreen("approve shop - list_orders (MCP)", "mcp__shop__refund_order", ["order": 1]))
    }

    func testAttentionFollowsWhatTheSessionNeeds() {
        var rt = TabRuntime(provider: .claude, statusState: .working)
        func change(watched: Bool = false, _ how: (inout TabRuntime) -> Void) {
            let before = rt.shownState
            how(&rt); rt.attend(from: before, watched: watched)
        }
        change { $0.asks = .init(kind: "permission", message: "approve Bash: ls") }
        XCTAssertTrue(rt.needsAttention)
        // The session itself asks as well, and is answered: its agent still waits.
        change { $0.statusState = .blocked }
        change { $0.statusState = .working }
        XCTAssertTrue(rt.needsAttention)
        change { $0.asks = nil }
        XCTAssertFalse(rt.needsAttention)
        change(watched: true) { $0.asks = .init(kind: "permission", message: "approve Bash: ls") }
        XCTAssertFalse(rt.needsAttention, "the user sees the card")
        change(watched: true) { $0.asks = nil }
        change { $0.statusState = .done }
        XCTAssertTrue(rt.needsAttention)
        // Seen, and then only reported again.
        rt.needsAttention = false
        change { $0.statusState = .done }
        XCTAssertFalse(rt.needsAttention)
        change { $0.statusState = .error }
        XCTAssertTrue(rt.needsAttention)
    }

    func testOnlyWhatAsksIsMarkedAsWaiting() {
        func marks(_ state: TabRuntime.StatusState?, unseen: Bool = true, kind: String? = nil) -> [Bool] {
            var rt = TabRuntime(provider: .claude, statusState: state, statusKind: kind)
            rt.needsAttention = unseen
            return [rt.needsDecision, rt.hasNews]
        }
        XCTAssertEqual(marks(.blocked), [true, false])
        XCTAssertEqual(marks(.blocked, unseen: false), [true, false], "looked at and left without an answer")
        XCTAssertEqual(marks(.working, kind: "optionalQuestion"), [true, false])
        XCTAssertEqual(marks(.done), [false, true])
        XCTAssertEqual(marks(.done, unseen: false), [false, false])
        XCTAssertEqual(marks(.error), [false, false], "it has its own mark")
        XCTAssertEqual(marks(.working), [false, false])
        XCTAssertEqual(marks(nil), [false, true], "a shell rang its bell")

        let counts = SessionCounts([.init(statusState: .done), .init(needsAttention: true, statusState: .done), .init(statusState: .working)])
        XCTAssertEqual([counts.waiting, counts.failed, counts.working, counts.news], [0, 0, 1, 1])
        XCTAssertEqual(counts.first?.text, "1 working")
    }

    @MainActor
    func testQuestionsAreAnsweredByTheirText() throws {
        let link = ClaudeLink()
        link.receive("PermissionRequest", ask)
        let input = try XCTUnwrap(link.questions)
        XCTAssertNil(input.result)
        input.select(1, for: input.prompts[0])
        input.select(0, for: input.prompts[1]); input.select(1, for: input.prompts[1])
        XCTAssertEqual(input.result, ["Which color?": "Blue", "Which sizes?": "Small, Large"])
        input.type("Teal", for: input.prompts[0])
        XCTAssertEqual(input.result?["Which color?"], "Teal")
        link.receive("PostToolUse", ["tool_name": "AskUserQuestion", "tool_input": ["answers": [:]]])
        XCTAssertNil(link.questions)
    }

    @MainActor
    func testWhatIsWrittenForAPlanStaysUntilThePlanIsOver() throws {
        let link = ClaudeLink()
        func plan() { link.receive("PermissionRequest", ["tool_name": "ExitPlanMode", "tool_input": ["plan": "# Plan"]]) }
        plan()
        link.planNote.text = "Leave the API"
        link.receive("PermissionRequest", ["tool_name": "Bash", "tool_input": ["command": "ls"], "agent_id": "a1", "agent_type": "Explore"])
        link.receive("PostToolUse", ["tool_name": "Bash", "tool_input": ["command": "ls"], "agent_id": "a1"])
        XCTAssertEqual(link.planNote.text, "Leave the API", "an agent asked meanwhile")
        plan()
        XCTAssertEqual(link.planNote.text, "Leave the API")
        link.receive("Stop", [:])
        XCTAssertEqual(link.planNote.text, "", "not on the next plan")
    }

    @MainActor
    func testReplyGrowsAsItIsWrittenAndBackgroundAgentsStayOut() {
        let link = ClaudeLink()
        func say(_ text: String, _ message: String, agent: String? = nil) {
            var payload: [String: Any] = ["message_id": message, "delta": text]
            payload["agent_id"] = agent
            link.receive("MessageDisplay", payload)
        }
        say("One.\n", "a"); say("Two.", "a"); say("Noise", "z", agent: "a1")
        XCTAssertEqual(link.live?.text, "One.\nTwo.")
        // A message sent meanwhile waits in the queue; the reply goes on.
        link.receive("UserPromptSubmit", ["prompt": "next"])
        XCTAssertEqual(link.live?.text, "One.\nTwo.")
        say("Three.", "b")
        XCTAssertEqual(link.live?.text, "Three.")
        link.receive("Stop", [:])
        link.receive("UserPromptSubmit", ["prompt": "again"])
        XCTAssertNil(link.live)
        // Stopped by the user there is no Stop: half a reply stood under the next message as if it were new.
        say("Fo", "c")
        link.stopped()
        XCTAssertEqual(link.live?.text, "Fo")
        link.receive("UserPromptSubmit", ["prompt": "differently"])
        XCTAssertNil(link.live)
        link.stopped()
        XCTAssertNil(link.live)
    }

    /// A report that came just as a message was typed counted as its receipt.
    @MainActor
    func testAnAgentsReportIsNoReceipt() async throws {
        let link = ClaudeLink()
        link.receive("SessionStart", ["source": "startup"])
        link.expect("Hello", within: .milliseconds(50))
        link.receive("UserPromptSubmit", ["prompt": "<task-notification>\n<summary>Done</summary>\n</task-notification>"])
        XCTAssertTrue(link.settling)
        try await Task.sleep(for: .milliseconds(200))
        XCTAssertEqual(link.unconfirmed, "Hello")
        link.receive("UserPromptSubmit", ["prompt": "<task-notification>\n<summary>Done</summary>\n</task-notification>"])
        XCTAssertEqual(link.unconfirmed, "Hello")
        // The user's own words can start like that, too.
        link.expect("<div> isn't closed", within: .milliseconds(50))
        link.receive("UserPromptSubmit", ["prompt": "<div> isn't closed"])
        XCTAssertNil(link.unconfirmed)
        try await Task.sleep(for: .milliseconds(200))
        XCTAssertNil(link.unconfirmed)
    }

    /// /clear, /branch and /resume put Claude Code on another conversation without a restart.
    @MainActor
    func testClaudeCodeSaysWhichConversationItIsOn() {
        let link = ClaudeLink()
        var told: [String] = []
        link.onConversation = { session, file in told.append(session + (file ?? "")) }
        link.receive("SessionStart", ["source": "clear", "session_id": "one"])
        link.receive("UserPromptSubmit", ["prompt": "hi", "session_id": "two", "transcript_path": "/two.jsonl"])
        // Neither a subagent nor what comes in the middle of a turn moves the session.
        link.receive("UserPromptSubmit", ["prompt": "look around", "session_id": "three", "agent_id": "a1"])
        link.receive("Stop", ["session_id": "four"])
        link.receive("UserPromptSubmit", [:])
        XCTAssertEqual(told, ["one", "two/two.jsonl"])
    }

    /// The chip shows what the last turn ran on, until something else is chosen.
    @MainActor
    func testClaudeCodeSaysWhatItRunsOn() {
        let link = ClaudeLink()
        func ran(_ model: String, _ effort: String, agent: String? = nil) {
            var payload: [String: Any] = ["model": model, "effort": ["level": effort]]
            payload["agent_id"] = agent
            link.receive("PostToolUse", payload)
        }
        ran("claude-opus-5-6", "medium")
        ran("claude-haiku-5-5", "low", agent: "a1")
        XCTAssertEqual([link.model, link.effort], ["claude-opus-5-6", "medium"])
        link.receive("UserPromptSubmit", ["prompt": "go on"])
        XCTAssertEqual(link.model, "claude-opus-5-6")
        link.chose("/effort")
        XCTAssertEqual([link.model, link.effort], ["claude-opus-5-6", nil])
        ran("claude-opus-4-8", "medium")
        link.chose("/model")
        XCTAssertEqual([link.model, link.effort], [nil, nil])
        ran("claude-sonnet-5-6", "high")
        link.reset()
        XCTAssertEqual([link.model, link.effort], [nil, nil])
    }

    /// A command or a skill with a model or an effort of its own, and "ultrathink", count for one turn.
    /// The button went on saying them until the next one. The order of events is Claude Code's own.
    @MainActor
    func testWhatOneTurnRanOnGoesWithIt() {
        let link = ClaudeLink()
        func hook(_ event: String, _ model: String, _ effort: String, tool: String? = nil) {
            link.receive(event, ["model": model, "effort": ["level": effort], "tool_name": tool ?? "Bash"])
        }
        func say(_ prompt: String) { link.receive("UserPromptSubmit", ["prompt": prompt]) }
        var now: [String?] { [link.model, link.effort] }
        let opus = "claude-opus-5-6", haiku = "claude-haiku-5-5"
        say("hello"); hook("Stop", opus, "low")
        say("/quick here"); hook("PostToolUse", haiku, "low")
        XCTAssertEqual(now, [haiku, "low"], "it does run on that one now")
        hook("Stop", haiku, "low")
        XCTAssertEqual(now, [opus, "low"])
        say("Ultrathink please"); hook("PostToolUse", opus, "xhigh"); hook("Stop", opus, "xhigh")
        XCTAssertEqual(now, [opus, "low"])
        // Sent while it works, it joins that turn or becomes the next, which starts without a word.
        say("run it"); say("ultrathink about it"); hook("PostToolUse", opus, "low"); hook("Stop", opus, "xhigh")
        XCTAssertEqual(now, [opus, "low"])
        hook("PostToolUse", opus, "xhigh"); hook("Stop", opus, "xhigh")
        XCTAssertEqual(now, [opus, "low"])
        // A skill Claude picks by itself, and a turn the user stops.
        say("tidy up"); hook("PostToolUse", opus, "low", tool: "Skill"); hook("PostToolUse", opus, "max"); hook("Stop", opus, "max")
        XCTAssertEqual(now, [opus, "low"])
        say("/quick here"); hook("PostToolUse", haiku, "low"); link.stopped()
        XCTAssertEqual(now, [opus, "low"])
        // Claude Code falls back to another model by itself: that one stays, also from round to round of a goal.
        say("/goal the tests pass"); hook("PostToolUse", "claude-opus-4-8", "low"); hook("Stop", "claude-opus-4-8", "low")
        XCTAssertEqual(now, ["claude-opus-4-8", "low"])
        say("go on")
        XCTAssertEqual(now, ["claude-opus-4-8", "low"])
    }

    /// Chosen while Claude works, a model counts from its next request: the tool that runs, and a
    /// reply that is being written, still name the one before.
    @MainActor
    func testAChoiceIsNotUndoneByTheTurnItWasMadeIn() {
        let link = ClaudeLink()
        func hook(_ event: String, _ model: String) { link.receive(event, ["model": model, "effort": ["level": "high"]]) }
        link.receive("UserPromptSubmit", ["prompt": "work"])
        hook("PostToolUse", "claude-sonnet-5-6")
        link.chose("/model")
        hook("PostToolUse", "claude-sonnet-5-6"); hook("Stop", "claude-sonnet-5-6")
        XCTAssertEqual([link.model, link.effort], [nil, nil])
        link.receive("UserPromptSubmit", ["prompt": "more"])
        hook("PostToolUse", "claude-opus-5-6")
        XCTAssertEqual([link.model, link.effort], ["claude-opus-5-6", "high"])
        hook("Stop", "claude-opus-5-6")
        // Nor does the end of a turn with a model of its own bring the old one back.
        link.receive("UserPromptSubmit", ["prompt": "/quick here"])
        hook("PostToolUse", "claude-haiku-5-5")
        link.chose("/model")
        hook("Stop", "claude-haiku-5-5")
        XCTAssertEqual([link.model, link.effort], [nil, nil])
        // At rest there is nothing to wait for.
        link.chose("/model")
        hook("PostToolUse", "claude-fable-5-2")
        XCTAssertEqual(link.model, "claude-fable-5-2")
    }

    /// The copy that /fork puts to work in the background has the session's hooks as well.
    @MainActor
    func testACopyInTheBackgroundIsNotTheSession() {
        let link = ClaudeLink()
        func hook(_ event: String, _ session: String, _ more: [String: Any] = [:]) { link.receive(event, more.merging(["session_id": session]) { $1 }) }
        hook("SessionStart", "one")
        link.followed = "one"
        link.goal = .init(limit: 3)
        hook("Stop", "one", ["model": "claude-opus-5-6", "background_tasks": [["id": "b1", "type": "shell", "command": "npm run dev"]]])
        hook("SessionStart", "copy", ["source": "fork"])
        hook("UserPromptSubmit", "copy", ["prompt": "look around"])
        hook("PostToolUse", "copy", ["model": "claude-haiku-5-5"])
        hook("Stop", "copy", ["model": "claude-haiku-5-5", "background_tasks": []])
        XCTAssertEqual(link.background, "npm run dev")
        XCTAssertEqual(link.model, "claude-opus-5-6")
        hook("UserPromptSubmit", "one", ["prompt": "go on"])
        XCTAssertNotNil(link.goal, "the session never left its conversation")
        XCTAssertNil(link.background)
        // /clear does leave it.
        hook("SessionStart", "two", ["source": "clear"])
        XCTAssertNil(link.goal)
    }

    @MainActor
    func testASubagentsContextWindowIsNotTheSessions() {
        let link = ClaudeLink()
        link.receive("PostToolUse", ["tool_name": "Bash", "context_window": ["context_window_size": 1_000_000]])
        link.receive("PostToolUse", ["tool_name": "Bash", "agent_id": "a1", "context_window": ["context_window_size": 200_000]])
        XCTAssertEqual(link.window, 1_000_000)
    }

    /// A server, a watcher or a build that Claude Code left behind isn't part of the turn.
    @MainActor
    func testWhatATurnLeftRunningIsKnownUntilTheNextOne() {
        let link = ClaudeLink()
        var told = 0
        link.onBackground = { told += 1 }
        func stop(_ tasks: [String: Any]...) { link.receive("Stop", ["background_tasks": tasks]) }
        let server: [String: Any] = ["id": "b1", "type": "shell", "status": "running", "description": "Start the server", "command": "npm run dev\n# port 3000"]
        stop(server)
        XCTAssertEqual(link.background, "npm run dev")
        // The end of a turn and its last words come in either order, and /clear stops no command.
        link.receive("MessageDisplay", ["message_id": "m", "delta": "It runs."])
        link.receive("SessionStart", ["session_id": "next"])
        XCTAssertEqual(link.background, "npm run dev")
        XCTAssertEqual(told, 1)
        link.receive("UserPromptSubmit", ["prompt": "and now"])
        XCTAssertNil(link.background)
        XCTAssertEqual(told, 2)
        stop(server, ["id": "m1", "type": "monitor", "status": "running", "description": "Watch the log"])
        XCTAssertEqual(link.background, "npm run dev and 1 more")
        // A turn can go on without a new message, as after a hook that sends Claude Code on.
        link.receive("PostToolUse", ["tool_name": "Bash"])
        XCTAssertNil(link.background)
        // An agent at work in the background is work.
        stop(server, ["id": "a1", "type": "subagent", "status": "running", "description": "Audit", "agent_type": "general-purpose"])
        XCTAssertNil(link.background)
        stop()
        XCTAssertNil(link.background)
        stop(server)
        link.reset()
        XCTAssertNil(link.background)
    }

    /// Claude Code reports a session as working for as long as such a command runs. The chat said
    /// "Working…" for hours, no notification came, and a switch to another agent waited for ever.
    @MainActor
    func testATurnIsOverWhileACommandItStartedRuns() {
        _ = NSApplication.shared
        let tab = TabItem(name: "one")
        let store = Store(testing: [TabGroup(name: "p", tabs: [tab])], runtime: [tab.id: TabRuntime(provider: .claude)])
        let link = ClaudeHooks.shared.link(tab.id)
        defer { ClaudeHooks.shared.forget(tab.id) }
        func status(_ state: TabRuntime.StatusState, _ message: String? = nil) {
            store.handle(.status(state, kind: nil, message: message, children: []), for: tab.id)
        }
        func hook(_ event: String, _ payload: [String: Any] = [:]) {
            link.receive(event, payload)
            store.backgroundChanged(tab.id)
        }
        var line: String? { store.runtime[tab.id]?.statusLine() }
        let left: [String: Any] = ["background_tasks": [["id": "b1", "type": "shell", "command": "npm run dev"]]]

        status(.working)
        hook("Stop", left)
        XCTAssertEqual(line, "Working…", "until the terminal says that it only waits")
        status(.working, "1 shell still running")
        XCTAssertEqual(line, "Done · still running: npm run dev")
        XCTAssertEqual(store.closeWarning(tab.id), "“npm run dev” is still running")
        // The next message: the state doesn't change for Claude Code.
        hook("UserPromptSubmit", ["prompt": "more"])
        XCTAssertEqual(line, "Working…")
        // The other way round.
        status(.working, "1 shell still running")
        hook("Stop", left)
        XCTAssertEqual(line, "Done · still running: npm run dev")
        status(.done)
        XCTAssertEqual(line, "Done")
        // A later turn ends as done, though the server still runs: only the hook says so, before or after.
        hook("UserPromptSubmit", ["prompt": "again"]); status(.working); hook("Stop", left)
        XCTAssertEqual(line, "Working…")
        status(.done)
        XCTAssertEqual(line, "Done · still running: npm run dev")
        hook("UserPromptSubmit", ["prompt": "again"])
        XCTAssertEqual(line, "Working…")
        status(.working); status(.done); hook("Stop", left)
        XCTAssertEqual(line, "Done · still running: npm run dev")
        // A message that had waited is next, and Claude Code said so before the turn ended.
        hook("UserPromptSubmit", ["prompt": "again"]); status(.working); hook("UserPromptSubmit", ["prompt": "run the tests"])
        hook("Stop", left)
        status(.working, "Running the test suite")
        XCTAssertEqual(line, "Working · Running the test suite")
        // What a command is for can sound like it.
        status(.working, "Checking what is still running")
        XCTAssertEqual(line, "Working · Checking what is still running")
        status(.done)
        XCTAssertEqual(line, "Done · still running: npm run dev")
        // The hook that says it can come after the state of the next turn.
        hook("UserPromptSubmit", ["prompt": "again"]); status(.working, "Running the test suite"); hook("Stop", left)
        XCTAssertEqual(line, "Working · Running the test suite")
        status(.done)
        // An agent of its own in the background: it does work.
        hook("UserPromptSubmit"); hook("Stop", ["background_tasks": [["id": "a1", "type": "subagent"]]])
        status(.working, "Waiting for 1 background agent to finish")
        XCTAssertEqual(line, "Working · Waiting for 1 background agent to finish")
    }

    @MainActor
    func testAMessageClaudeCodeNeverTakesIsReported() async throws {
        let link = ClaudeLink()
        link.expect("Hello", within: .milliseconds(20))
        try await Task.sleep(for: .milliseconds(60))
        XCTAssertNil(link.unconfirmed, "without hooks there is nothing to wait for")
        link.receive("SessionStart", [:])
        link.expect("/model", within: .milliseconds(20))
        link.expect("Taken", within: .milliseconds(200))
        link.receive("UserPromptSubmit", ["prompt": "Taken"])
        try await Task.sleep(for: .milliseconds(260))
        XCTAssertNil(link.unconfirmed)
        link.expect("Lost", within: .milliseconds(20))
        try await waitUntil { link.unconfirmed == "Lost" }
        link.receive("UserPromptSubmit", ["prompt": "Lost"])
        XCTAssertNil(link.unconfirmed)
        // The conversation has it although the hooks said nothing: they aren't waited for any more.
        link.expect("Silent", within: .milliseconds(20))
        try await waitUntil { link.unconfirmed == "Silent" }
        link.wentSilent()
        XCTAssertNil(link.unconfirmed)
        XCTAssertFalse(link.connected)
        link.expect("Next", within: .milliseconds(20))
        try await Task.sleep(for: .milliseconds(80))
        XCTAssertNil(link.unconfirmed)
        // Until one speaks again.
        link.receive("Stop", [:])
        XCTAssertTrue(link.connected)
    }

    /// An update replaces the app, and the tool in it, under the omux that runs. Hooks from the
    /// new tool count when the same team signed it, and otherwise only from the very same tool.
    @MainActor
    func testHooksGoOnWhenTheToolIsReplacedByOneOfTheSameTeam() async throws {
        try XCTSkipUnless(FileManager.default.isExecutableFile(atPath: cli.path), "Build omux-cli alongside the app")
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let tool = folder.appendingPathComponent("omux")
        func install(_ identity: String, _ options: [String]) throws {
            try? FileManager.default.removeItem(at: tool)
            try FileManager.default.copyItem(at: cli, to: tool)
            let sign = Process()
            sign.executableURL = URL(fileURLWithPath: "/usr/bin/codesign")
            sign.arguments = ["--force", "--identifier", "omux", "--sign", identity] + options + [tool.path]
            sign.standardError = FileHandle.nullDevice
            try sign.run(); sign.waitUntilExit()
            guard sign.terminationStatus == 0 else { throw XCTSkip("codesign doesn't work here") }
        }
        func hears(_ identity: String) async throws -> (before: Bool, after: Bool) {
            try install(identity, [])
            let peer = try XCTUnwrap(ToolPeer(executable: tool)), tab = UUID(), link = ClaudeLink()
            let server = CommandServer(testPeer: peer) { parent, id in parent == getpid() && id == tab }
            server.hookHandler = { request, _, _ in link.receive(request.name!, [:]) }
            server.start()
            defer { server.stop() }
            func says() async throws -> Bool {
                link.reset()
                _ = try await finish(hook("UserPromptSubmit", ["prompt": "Hi"], server: server, tab: tab, tool: tool))
                for _ in 0..<25 where !link.connected { try await Task.sleep(for: .milliseconds(20)) }
                return link.connected
            }
            let before = try await says()
            try install(identity, ["--options", "runtime"])
            return (before, try await says())
        }
        let unsigned = try await hears("-")
        XCTAssertTrue(unsigned.before)
        XCTAssertFalse(unsigned.after, "without a team only the very same tool counts")
        guard let identity = ProcessInfo.processInfo.environment["OMUX_TEST_IDENTITY"] else { return }
        let signed = try await hears(identity)
        XCTAssertTrue(signed.before)
        XCTAssertTrue(signed.after)
    }

    func testALongReplyShowsFromAParagraphAndKeepsItsCodeBlock() {
        XCTAssertEqual(TranscriptPanel.tail("Short", limit: 100), "Short")
        let text = "Intro\n\n```\n" + String(repeating: "a\n\n", count: 40) + "```\n\nEnd"
        let tail = TranscriptPanel.tail(text, limit: 60)
        XCTAssertTrue(tail.hasPrefix("…\n\n```\na"))
        XCTAssertTrue(tail.hasSuffix("```\n\nEnd"))
        XCTAssertLessThan(tail.count, 72)
    }

    // MARK: Starting

    func testOnlyAPlainAndRecentClaudeGetsThePlugin() {
        let folder = "/Applications/omux Beta.app/Contents/Resources/claude-plugin"
        func add(_ command: String, _ version: [Int]?) -> String { ClaudeHooks.adding(plugin: folder, to: command, version: version) }
        XCTAssertEqual(add("claude --resume x", [2, 1, 358]), "claude --resume x --plugin-dir '\(folder)'")
        XCTAssertEqual(add("claude", [2, 1, 152]), "claude --plugin-dir '\(folder)'")
        for (command, version) in [("claude", [2, 1, 151]), ("claude", nil), ("claude --bare", [2, 1, 358]), ("mywrapper claude", [2, 1, 358])] as [(String, [Int]?)] {
            XCTAssertEqual(add(command, version), command)
        }
        XCTAssertEqual(ClaudeHooks.adding(plugin: nil, to: "claude", version: [2, 1, 358]), "claude")
        XCTAssertEqual(ClaudeHooks.version(of: URL(fileURLWithPath: "/x/versions/2.1.358")), [2, 1, 358])
        XCTAssertEqual(ClaudeHooks.version(of: URL(fileURLWithPath: "/x/versions/bundles/2.1.358@2e91923ba1d1.d97de12d/claude.app/Contents/MacOS/claude")), [2, 1, 358])
        XCTAssertNil(ClaudeHooks.version(of: URL(fileURLWithPath: "/x/1.2/claude")))
    }

    func testThePluginNamesOnlyEventsTheToolKnows() throws {
        let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        let file = root.appendingPathComponent("Resources/claude-plugin/hooks/hooks.json")
        let hooks = try XCTUnwrap(object(Data(contentsOf: file))["hooks"] as? [String: [[String: Any]]])
        XCTAssertEqual(Set(hooks.keys), Set(ClaudeHook.events))
        for (event, groups) in hooks {
            // For /plan. A request must not be held twice for it.
            XCTAssertEqual(groups.map { $0["matcher"] as? String }, event == "PostToolUse" ? [nil, "ExitPlanMode"] : [nil])
            for group in groups {
                let hook = try XCTUnwrap((group["hooks"] as? [[String: Any]])?.first)
                XCTAssertEqual(hook["args"] as? [String], ["hook", event])
                XCTAssertEqual(hook["command"] as? String, "${CLAUDE_PLUGIN_ROOT}/../bin/omux")
            }
        }
    }

    func testPlanMenuRowsAreFoundByWhatTheySay() {
        let now = [" Would you like to proceed?", " ❯ 1. Yes, and use auto mode", "   2. Yes, manually approve edits", "   3. Tell Claude what to change"]
        XCTAssertEqual(PlanMenu.keys(for: .askForEdits, in: now), "2")
        XCTAssertNil(PlanMenu.keys(for: .acceptEdits, in: now), "auto mode allows more than edits")
        XCTAssertEqual(PlanMenu.keys(for: .keepPlanning, in: now), "\u{1b}")
        let before = ["Would you like to proceed?", "❯ 1. Yes, and auto-accept edits", "  2. Yes, and manually approve edits", "  3. No, keep planning"]
        XCTAssertEqual(PlanMenu.keys(for: .acceptEdits, in: before), "1")
        XCTAssertNil(PlanMenu.keys(for: .keepPlanning, in: ["❯ "]))

        XCTAssertEqual(PlanMenu.choices(in: now), [.keepPlanning, .askForEdits, .autoMode])
        XCTAssertEqual(PlanMenu.keys(for: .autoMode, in: now), "1")
        XCTAssertEqual(PlanMenu.choices(in: before), [.keepPlanning, .askForEdits, .acceptEdits])
        let bypass = ["Would you like to proceed?", "❯ 1. Yes, and switch to BYPASS PERMISSIONS (no further prompts) for this", "     session", "  2. Yes, manually approve edits", "  3. No, keep planning"]
        XCTAssertEqual(PlanMenu.choices(in: bypass), [.keepPlanning, .askForEdits, .skipPermissions])
        XCTAssertEqual(PlanMenu.keys(for: .skipPermissions, in: bypass), "1")
        let clearing = ["Would you like to proceed?", "❯ 1. Yes, clear context (23% used) and use auto mode", "  2. Yes, and use auto mode", "  3. Yes, manually approve edits", "  4. No, keep planning"]
        XCTAssertEqual(PlanMenu.keys(for: .autoMode, in: clearing), "2", "nothing on the card says that the conversation goes")
        XCTAssertEqual(PlanMenu.choices(in: ["❯ "]), [])
    }

    /// Without a mode Claude Code goes back to the one from before the plan: after "ask for each
    /// edit" in a session that had accepted all edits, they went on unasked.
    func testAnApprovedPlanAlwaysSaysHowToGoOn() throws {
        func mode(_ choice: PlanMenu.Choice) throws -> NSArray {
            let answer = ClaudeHook.Decision.allow(permissions: choice.permissions, answers: nil).encoded
            let output = try object(ClaudeHook.output(for: answer, input: json(["tool_name": "ExitPlanMode", "tool_input": ["plan": "# Plan"]])))
            let decision = try XCTUnwrap((output["hookSpecificOutput"] as? [String: Any])?["decision"] as? [String: Any])
            return try XCTUnwrap(decision["updatedPermissions"] as? NSArray)
        }
        for (choice, name) in [(PlanMenu.Choice.askForEdits, "default"), (.acceptEdits, "acceptEdits"), (.autoMode, "auto"), (.skipPermissions, "bypassPermissions")] {
            XCTAssertEqual(try mode(choice), [["type": "setMode", "mode": name, "destination": "session"]])
        }
        XCTAssertNil(PlanMenu.Choice.keepPlanning.permissions)
    }

    // MARK: Through the real tool

    #if DEBUG
    private var cli: URL { Bundle(for: Self.self).bundleURL.deletingLastPathComponent().appendingPathComponent("omux-cli") }

    private func hook(_ event: String, _ payload: [String: Any], server: CommandServer, tab: UUID, tool path: URL? = nil) throws -> (Process, Pipe) {
        let tool = Process(), input = Pipe(), output = Pipe()
        tool.executableURL = path ?? cli
        tool.arguments = ["hook", event]
        tool.environment = ["OMUX_SOCKET": try XCTUnwrap(server.socketPath), "OMUX_TAB_ID": tab.uuidString, "OMUX_TOKEN": server.token(for: tab.uuidString)]
        tool.standardInput = input; tool.standardOutput = output
        try tool.run()
        try input.fileHandleForWriting.write(contentsOf: json(payload))
        try input.fileHandleForWriting.close()
        return (tool, output)
    }

    private func finish(_ run: (Process, Pipe)) async throws -> Data {
        try await Task.detached {
            let data = try run.1.fileHandleForReading.readToEnd() ?? Data()
            run.0.waitUntilExit()
            XCTAssertEqual(run.0.terminationStatus, 0)
            return data
        }.value
    }

    @MainActor
    func testTheToolWaitsForTheAnswerAndOmuxNoticesWhenItIsGone() async throws {
        try XCTSkipUnless(FileManager.default.isExecutableFile(atPath: cli.path), "Build omux-cli alongside the app")
        let peer = try XCTUnwrap(ToolPeer(executable: cli))
        let tab = UUID(), link = ClaudeLink()
        let server = CommandServer(testPeer: peer) { parent, id in parent == getpid() && id == tab }
        server.hookHandler = { request, _, reply in
            link.receive(request.name!, try! JSONSerialization.jsonObject(with: Data(request.text!.utf8)) as! [String: Any], reply: reply)
        }
        server.start()
        defer { server.stop() }
        func until(_ ready: () -> Bool) async throws {
            for _ in 0..<200 where !ready() { try await Task.sleep(for: .milliseconds(20)) }
            XCTAssertTrue(ready())
        }

        let told = try await finish(hook("UserPromptSubmit", ["prompt": "Hi"], server: server, tab: tab))
        XCTAssertTrue(told.isEmpty)
        try await until { link.connected }

        let asked = try hook("PermissionRequest", bash, server: server, tab: tab)
        try await until { link.request != nil }
        XCTAssertTrue(asked.0.isRunning)
        XCTAssertTrue(link.answer(link.request!.id, .allow(permissions: nil, answers: nil)))
        let output = try object(try await finish(asked))
        XCTAssertEqual(((output["hookSpecificOutput"] as? [String: Any])?["decision"] as? [String: Any])?["behavior"] as? String, "allow")
        XCTAssertNil(link.request)

        // Claude Code gives up on the hook: the card goes, and a late answer does nothing.
        let left = try hook("PermissionRequest", bash, server: server, tab: tab)
        try await until { link.request != nil }
        let id = link.request!.id
        left.0.terminate()
        try await until { link.request == nil }
        XCTAssertFalse(link.answer(id, .allow(permissions: nil, answers: nil)))

        // omux lets go without an answer: nothing is printed, and Claude Code's prompt stands.
        let dropped = try hook("PermissionRequest", bash, server: server, tab: tab)
        try await until { link.request != nil }
        link.reset()
        let nothing = try await finish(dropped)
        XCTAssertTrue(nothing.isEmpty)

        // From another session's process, or with no omux to talk to.
        let stranger = try await finish(hook("PermissionRequest", bash, server: server, tab: UUID()))
        XCTAssertTrue(stranger.isEmpty)
        XCTAssertNil(link.request)
        server.stop()
    }

    /// Two agents ask while their session works on. Nothing in its terminal says so.
    @MainActor
    func testAgentsAreAnsweredOneAfterTheOtherWhileTheSessionWorks() async throws {
        try XCTSkipUnless(FileManager.default.isExecutableFile(atPath: cli.path), "Build omux-cli alongside the app")
        _ = NSApplication.shared
        let peer = try XCTUnwrap(ToolPeer(executable: cli)), other = TabItem(name: "Write tests"), tab = TabItem(name: "Fix login")
        let store = Store(testing: [TabGroup(name: "Studio", tabs: [other, tab])], runtime: [tab.id: TabRuntime(provider: .claude, busy: true, statusState: .working)])
        store.selectedTabID = other.id
        let link = ClaudeHooks.shared.link(tab.id)
        defer { ClaudeHooks.shared.forget(tab.id) }
        link.onRequests = { store.applyAsk(link.shown?.ask, for: tab.id) }
        let server = CommandServer(testPeer: peer) { parent, id in parent == getpid() && id == tab.id }
        server.hookHandler = { ClaudeHooks.shared.receive($0, for: $1, reply: $2) }
        server.start()
        defer { server.stop() }
        func until(_ ready: () -> Bool) async throws {
            for _ in 0..<200 where !ready() { try await Task.sleep(for: .milliseconds(20)) }
            XCTAssertTrue(ready())
        }
        func state() -> TabRuntime { store.runtime[tab.id]! }

        let one = try hook("PermissionRequest", from("a1", bash), server: server, tab: tab.id)
        try await until { link.requests.count == 1 }
        let two = try hook("PermissionRequest", from("a2", bash), server: server, tab: tab.id)
        try await until { link.requests.count == 2 }
        XCTAssertEqual(NSApp.dockTile.badgeLabel, "1")
        XCTAssertEqual(state().statusState, .working)
        store.nextWaitingSession()
        XCTAssertEqual(store.selectedTabID, tab.id)

        let first = try XCTUnwrap(link.request)
        XCTAssertTrue(store.answerPermission(tab.id, request: .claudeCode(first), choice: .allow))
        let answer = try object(try await finish(one))
        XCTAssertEqual(((answer["hookSpecificOutput"] as? [String: Any])?["decision"] as? [String: Any])?["behavior"] as? String, "allow")
        XCTAssertFalse(store.answerPermission(tab.id, request: .claudeCode(first), choice: .allow), "not a second time, and not for the next one")
        XCTAssertTrue(two.0.isRunning)
        XCTAssertEqual(link.request?.agentID, "agent-a2")
        XCTAssertTrue(state().needsDecision)

        // The second agent is stopped: what it wanted goes with it.
        two.0.terminate()
        try await until { link.request == nil }
        XCTAssertFalse(state().needsDecision)
        XCTAssertNil(NSApp.dockTile.badgeLabel)
        XCTAssertEqual(state().statusLine(), "Working…")
    }
    #endif
}
