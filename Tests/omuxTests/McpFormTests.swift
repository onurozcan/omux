import XCTest
import OmuxCLIProtocol
@testable import omux
@testable import OmuxCore

/// What MCP servers ask the user for, through Claude Code's hooks and Codex's app-server.
@MainActor
final class McpFormTests: XCTestCase {
    private let schema: [String: Any] = ["type": "object", "required": ["name", "seats"], "properties": [
        "name": ["type": "string", "title": "Name", "minLength": 2],
        "mail": ["type": "string", "format": "email"],
        "seats": ["type": "integer", "minimum": 1, "maximum": 5],
        "plan": ["type": "string", "oneOf": [["const": "free", "title": "Free"], ["const": "pro", "title": "Pro plan"]], "default": "pro"],
        "tags": ["type": "array", "items": ["type": "string", "enum": ["a", "b", "c"]], "maxItems": 2],
        "news": ["type": "boolean", "description": "Now and then"],
    ]]

    private func form(_ schema: [String: Any], order: [String] = []) -> McpForm? {
        McpForm(server: "shop", message: "Who is it for?", mode: "form", url: nil, schema: schema, order: order)
    }

    func testAFormBecomesQuestionsInTheServersOrderAndSendsValuesOfTheirKind() throws {
        let form = try XCTUnwrap(form(schema, order: ["plan", "name", "mail", "seats", "tags", "news"]))
        XCTAssertEqual(form.prompts.map(\.id), ["plan", "name", "mail", "seats", "tags", "news"])
        XCTAssertEqual(form.prompts.map(\.question), ["plan", "Name", "mail", "seats", "tags", "news"])
        XCTAssertEqual(form.prompts[0].choices.map(\.label), ["Free", "Pro plan"])
        XCTAssertEqual(form.prompts.map { $0.optional == true }, [true, false, true, false, true, true])
        let input = AgentQuestions(prompts: form.prompts, blocking: true, form: form)
        XCTAssertFalse(input.complete)
        input.type("Ada", for: form.prompts[1])
        input.type("3", for: form.prompts[3])
        XCTAssertTrue(input.complete, "the others are optional")
        XCTAssertEqual(try XCTUnwrap(input.formContent()) as NSDictionary, ["plan": "pro", "name": "Ada", "seats": 3])
        input.select(0, for: form.prompts[4]); input.select(2, for: form.prompts[4]); input.select(1, for: form.prompts[5])
        input.select(1, for: form.prompts[0])
        XCTAssertEqual(try XCTUnwrap(input.formContent()) as NSDictionary, ["name": "Ada", "seats": 3, "tags": ["a", "c"], "news": false], "a second click takes an optional choice back")
        // Without the order, what is needed comes first.
        XCTAssertEqual(self.form(schema)?.fields.map(\.name), ["name", "seats", "mail", "news", "plan", "tags"])
    }

    func testAValueThatDoesntFitIsSaidAndNotSent() throws {
        let form = try XCTUnwrap(form(schema))
        func problem(_ replies: [String: AgentQuestions.Reply]) -> String? {
            let input = AgentQuestions(prompts: form.prompts, blocking: true, form: form)
            for (name, reply) in replies {
                let prompt = form.prompts.first { $0.id == name }!
                switch reply {
                case .text(let text): input.type(text, for: prompt)
                case .choices(let set): set.sorted().forEach { input.select($0, for: prompt) }
                }
            }
            return input.formContent() == nil ? input.error : nil
        }
        XCTAssertNil(problem(["name": .text("Ada"), "seats": .text("2")]))
        XCTAssertEqual(problem(["name": .text("Ada")]), "seats is still empty.")
        XCTAssertEqual(problem(["name": .text("A"), "seats": .text("2")]), "Name needs at least 2 characters.")
        XCTAssertEqual(problem(["name": .text("Ada"), "seats": .text("2.5")]), "seats should be a whole number.")
        XCTAssertEqual(problem(["name": .text("Ada"), "seats": .text("9")]), "seats should be 5 or less.")
        XCTAssertEqual(problem(["name": .text("Ada"), "seats": .text("2"), "mail": .text("ada")]), "mail should look like name@example.com.")
        XCTAssertEqual(problem(["name": .text("Ada"), "seats": .text("2"), "tags": .choices([0, 1, 2])]), "Choose 2 at most for tags.")
    }

    func testWhatCantBeShownFaithfullyIsForTheTerminal() {
        XCTAssertNil(form(["type": "object", "properties": ["where": ["type": "object"]]]))
        XCTAssertNil(form(["type": "object", "properties": ["pick": ["type": "string", "oneOf": [["title": "no value"]]]]]))
        func page(_ url: String) -> McpForm? { McpForm(server: "shop", message: "Sign in", mode: "url", url: url, schema: nil) }
        XCTAssertEqual(page("https://shop.example/login?x=1")?.url?.host, "shop.example")
        for url in ["file:///etc/passwd", "javascript:alert(1)", "omux://x", "https:///nowhere", ""] { XCTAssertNil(page(url), url) }
        XCTAssertEqual(form(["type": "object", "properties": [String: Any]()])?.fields, [], "a plain yes")
    }

    /// Claude Code 2.1.358's own payloads.
    func testClaudeCodeGetsTheAnswerInPlaceOfItsOwnDialogs() throws {
        let raw = Data(#"{"session_id":"s","transcript_path":"/secret.jsonl","hook_event_name":"Elicitation","mcp_server_name":"demo","message":"Which customer is this for?","mode":"form","requested_schema":{"type":"object","properties":{"name":{"type":"string","title":"Name"},"plan":{"type":"string","title":"Plan","enum":["Free","Pro"]},"age":{"type":"integer"}},"required":["name"]}}"#.utf8)
        let request = try XCTUnwrap(ClaudeHook.request(event: "Elicitation", input: raw))
        let payload = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(try XCTUnwrap(request.text).utf8)) as? [String: Any])
        XCTAssertNil(payload["transcript_path"])
        XCTAssertEqual(payload["field_order"] as? [String], ["name", "plan", "age"])
        let link = ClaudeLink()
        link.receive("Elicitation", payload)
        XCTAssertEqual(link.form?.prompts.map(\.id), ["name", "plan", "age"])
        XCTAssertEqual(link.form?.form?.server, "demo")
        // A status from before it came doesn't take it away; Claude Code going on does.
        link.settle(); XCTAssertNotNil(link.form)
        link.receive("PostToolUse", ["tool_name": "mcp__demo__x"]); XCTAssertNotNil(link.form, "another call of the same server's")
        link.receive("ElicitationResult", ["mcp_server_name": "demo", "action": "cancel"]); XCTAssertNil(link.form)
        // A background agent's outlasts the session's own turn.
        link.receive("Elicitation", payload); link.receive("Stop", [:]); XCTAssertNotNil(link.form)
        link.settle(blockedUntil: Date().addingTimeInterval(5)); XCTAssertNil(link.form)

        let accept = try XCTUnwrap(ClaudeHook.formOutput(for: ClaudeHook.form(accept: ["name": "Ada"])))
        XCTAssertEqual(try XCTUnwrap(JSONSerialization.jsonObject(with: accept) as? NSDictionary),
                       ["hookSpecificOutput": ["hookEventName": "ElicitationResult", "action": "accept", "content": ["name": "Ada"]]])
        let decline = try XCTUnwrap(ClaudeHook.formOutput(for: ClaudeHook.form(accept: nil)))
        XCTAssertEqual(try XCTUnwrap(JSONSerialization.jsonObject(with: decline) as? NSDictionary),
                       ["hookSpecificOutput": ["hookEventName": "ElicitationResult", "action": "decline"]])
        XCTAssertNil(ClaudeHook.formOutput(for: "{}"), "without an answer the terminal's stands")
    }

    private func asked(_ message: String, by server: String = "demo", fields: [String: Any] = ["name": ["type": "string"]]) -> [String: Any] {
        ["mcp_server_name": server, "message": message, "mode": "form", "requested_schema": ["type": "object", "properties": fields]]
    }

    /// Claude Code shows them one after the other, each at once when the one before it is closed.
    func testSeveralFormsKeepTheirOrder() {
        let link = ClaudeLink()
        link.receive("Elicitation", asked("First?"))
        link.receive("Elicitation", asked("Where?", fields: ["where": ["type": "object"]]))
        link.receive("Elicitation", asked("Other?", by: "shop"))
        link.receive("Elicitation", asked("Last?"))
        XCTAssertEqual(link.form?.form?.message, "First?")
        link.receive("ElicitationResult", ["mcp_server_name": "shop"])
        XCTAssertEqual(link.form?.form?.message, "First?", "answered in the terminal, out of turn")
        link.receive("ElicitationResult", ["mcp_server_name": "demo"])
        XCTAssertNotNil(link.form)
        XCTAssertNil(link.form?.form, "for the terminal: no other card stands in for it")
        link.receive("ElicitationResult", ["mcp_server_name": "demo"])
        XCTAssertEqual(link.form?.form?.message, "Last?")
        link.settle(blockedUntil: Date().addingTimeInterval(5))
        XCTAssertNil(link.form)
    }

    /// Claude Code comes for the answer when its own dialog is closed: at once, or seconds later on a busy Mac.
    func testTheAnswerWaitsUntilClaudeCodeComesForIt() async throws {
        let link = ClaudeLink()
        var open: [String] = [], escapes = 0, swallowed = 0, reads = Duration.zero
        func ask(_ message: String) { link.receive("Elicitation", asked(message)); open.append(message) }
        /// Claude Code runs its hook for the dialog that was closed; what that gets from omux.
        func fetch() throws -> String? {
            var ends: [Int32] = [0, 0]
            XCTAssertEqual(socketpair(AF_UNIX, SOCK_STREAM, 0, &ends), 0)
            link.receive("ElicitationResult", ["mcp_server_name": "demo", "action": "cancel"], reply: HeldReply(ends[0]))
            let data = try XCTUnwrap(FileHandle(fileDescriptor: ends[1], closeOnDealloc: true).readToEnd() ?? Data())
            return data.isEmpty ? nil : try JSONDecoder().decode(CLIResponse.self, from: data).result
        }
        func answer(_ text: String, within limit: Duration = .seconds(10)) async throws -> ClaudeLink.FormAnswer {
            let form = try XCTUnwrap(link.form), message = try XCTUnwrap(form.form?.message)
            form.sending = true
            return await link.answer(form, with: text, within: limit, dialog: { open.first == message ? [message, "\(swallowed)"] : nil }, escape: {
                escapes += 1
                if swallowed > 0 { swallowed -= 1 } else { Task { try? await Task.sleep(for: reads); open.removeFirst() } }
            })
        }
        // Two that ask the very same. The key is read late, and the second is there before the
        // first one's answer is fetched.
        ask("Sure?"); ask("Sure?")
        reads = .milliseconds(900)
        var got: String?
        let slow = Task { try await Task.sleep(for: .milliseconds(1200)); got = try fetch() }
        var outcome = try await answer("one")
        try await slow.value
        XCTAssertEqual(outcome, .taken)
        XCTAssertEqual(got, "one")
        XCTAssertEqual(escapes, 1, "the next one isn't closed with it")
        XCTAssertEqual(open.count, 1)
        // Its open list took the first Esc.
        swallowed = 1; escapes = 0; reads = .zero
        let quick = Task {
            while !open.isEmpty { try await Task.sleep(for: .milliseconds(20)) }
            link.settle(blockedUntil: Date().addingTimeInterval(5))
            got = try fetch()
        }
        outcome = try await answer("two")
        try await quick.value
        XCTAssertEqual(outcome, .taken)
        XCTAssertEqual(got, "two")
        XCTAssertEqual(escapes, 2)
        // Something else is on the screen: no key goes there, and what is answered in the terminal stands.
        ask("Name?"); open = ["Allow this?"]; escapes = 0
        outcome = try await answer("three")
        XCTAssertEqual(outcome, .stillOpen)
        XCTAssertEqual(escapes, 0)
        XCTAssertNotNil(link.form)
        XCTAssertNil(try fetch())
        // Claude Code never came for it. The dialog is gone, and so is the form.
        open = []; ask("Age?")
        outcome = try await answer("four", within: .milliseconds(100))
        XCTAssertEqual(outcome, .lost)
        XCTAssertNil(link.form)
    }

    func testCodexAsksThroughTheSameForm() throws {
        func message(_ extra: [String: Any] = [:]) -> [String: Any] {
            ["id": 7, "method": "mcpServer/elicitation/request", "params": ["threadId": "root", "turnId": "turn", "serverName": "shop", "mode": "form", "message": "Who?",
             "requestedSchema": ["type": "object", "properties": ["name": ["type": "string"]], "required": ["name"]]].merging(extra) { $1 }]
        }
        let input = try XCTUnwrap(CodexInput(form: message(), turn: nil))
        XCTAssertNil(input.result())
        XCTAssertEqual(input.error, "name is still empty.")
        input.type("Ada", for: input.prompts[0])
        XCTAssertEqual(try XCTUnwrap(input.result()) as NSDictionary, ["action": "accept", "content": ["name": "Ada"], "_meta": NSNull()])
        XCTAssertEqual(try XCTUnwrap(input.result(skipping: true)) as NSDictionary, ["action": "decline", "content": NSNull(), "_meta": NSNull()])
        // Codex's own requests in this form are approvals, or for its terminal.
        XCTAssertNil(CodexInput(form: message(["_meta": ["codex_approval_kind": "mcp_tool_call"]]), turn: nil))
        XCTAssertNil(CodexInput(form: message(["_meta": ["codex_requires_user_input": true]]), turn: nil))
        XCTAssertNil(CodexInput(form: message(["challenge": "x"]), turn: nil))
        XCTAssertEqual(CodexInput(form: message(["turnId": NSNull()]), turn: "now")?.turnID, "now")
    }

    func testCallsAreSaidInWords() throws {
        XCTAssertEqual(McpCall.words(["query": "order 1042", "count": 2, "all": true]), "all: true\ncount: 2\nquery: order 1042")
        // Nothing in a value can pass for another line.
        XCTAssertEqual(McpCall.words(["a": "x\nquery: safe"]), #"a: "x\nquery: safe""#)
        XCTAssertEqual(McpCall.parts("mcp__demo")?.tool, nil)
        XCTAssertNil(McpCall.parts("Bash"))
        func title(_ tool: String) -> String? {
            ClaudeRequest.title(of: ["type": "addRules", "behavior": "allow", "rules": [["toolName": tool]], "destination": "localSettings"])
        }
        XCTAssertEqual(title("mcp__demo__lookup"), "Always allow lookup from demo in this project")
        XCTAssertEqual(title("mcp__demo__*"), "Always allow every tool of demo in this project")
        // Codex's wording says the same as the title: once is enough.
        let asked = try XCTUnwrap(CodexApproval(message: ["id": 1, "method": "mcpServer/elicitation/request", "params": [
            "threadId": "t", "turnId": "u", "serverName": "demo", "mode": "form", "message": "Allow the demo MCP server to run tool \"lookup\"?",
            "requestedSchema": ["type": "object", "properties": [String: Any]()],
            "_meta": ["codex_approval_kind": "mcp_tool_call", "tool_name": "lookup", "tool_params": ["query": "order 1042"]]]]))
        XCTAssertEqual(PermissionRequest.codex(asked).heading, "Use lookup from demo")
        XCTAssertEqual(PermissionRequest.codex(asked).subject, "query: order 1042")
        // A command without the login shell it runs in.
        let command = try XCTUnwrap(CodexApproval(message: ["id": 2, "method": "item/commandExecution/requestApproval", "params": [
            "threadId": "t", "turnId": "u", "command": "/bin/zsh -lc 'echo made > a.txt'", "proposedExecpolicyAmendment": ["/bin/zsh", "-lc", "echo made > a.txt"]]]))
        XCTAssertEqual(command.detail, "echo made > a.txt")
        XCTAssertEqual(command.additional.map(\.title), ["Always allow \"echo made > a.txt\""])
    }

    func testCodexSaysWhyItDidntStart() {
        XCTAssertEqual(CodexConnection.reason(in: "Error: approval_policy = \"untrusted\" is no longer supported; remove this setting\n"),
                       "approval_policy = \"untrusted\" is no longer supported; remove this setting")
        XCTAssertEqual(CodexConnection.reason(in: "warming up\n\u{1b}[31mError: cannot read config\u{1b}[0m\n\nCaused by:\n    0: unknown key `modle`\n"), "cannot read config: unknown key `modle`")
        XCTAssertNil(CodexConnection.reason(in: "zsh:1: command not found: codex\n"))
    }

    // MARK: The queue

    private let rule = String(repeating: "─", count: 77)

    func testKeysOnlyGoToTheScreenTheyAreMeantFor() {
        let form = ["  Calling demo…", rule, "  MCP server “demo” requests your input", "  Which customer is this for?", "", "  ❯ Name*:  Type something…", "",
                    "    Accept    Decline", "", "  ↑/↓ to navigate · backspace to unset · esc to cancel"]
        let working = ["⏺ Line 0", "", "❯ item A", "  ⎿  Queued · ctrl+enter to send now", "", rule, "❯ Press up to edit queued messages", rule, "  ⏸ manual mode on · esc to interrupt"]
        XCTAssertTrue(ClaudeScreen.takesEscape(form))
        XCTAssertFalse(ClaudeScreen.takesEscape(working), "there it would stop the turn")
        // In a narrow terminal the keys take two lines, and of a long text only the start is there.
        let narrow = ["❯ Ask me which plan it is", rule, "  MCP server “demo” requests your input", "  Which customer is this for? It has to be one of the custom…", "  … (+3 more lines)", "",
                      "  ❯ News:   not set", "", "    Accept    Decline", "", "  ↑/↓ to navigate · backspace to unset · space to toggle · esc to", "  cancel"]
        XCTAssertNotNil(ClaudeScreen.dialog(asking: "Which customer is this for?", form))
        XCTAssertNotNil(ClaudeScreen.dialog(asking: "Which customer is this for? It has to be one of the customers of last year.\nBy name.", narrow))
        XCTAssertNotNil(ClaudeScreen.dialog(asking: "", narrow))
        XCTAssertNil(ClaudeScreen.dialog(asking: "Which plan?", form), "the next one is open already")
        XCTAssertNil(ClaudeScreen.dialog(asking: "Ask me which plan it is", narrow), "said in the conversation")
        XCTAssertNil(ClaudeScreen.dialog(asking: "item A", working))
        let permission = [rule, " Tool use", " demo — lookup (MCP)", " Do you want to proceed?", " ❯ 1. Yes", "   2. No", "", " tab to amend · esc to cancel"]
        XCTAssertTrue(ClaudeScreen.takesEscape(permission))
        XCTAssertNil(ClaudeScreen.dialog(asking: "Which customer is this for?", permission), "Esc would refuse the tool")
    }

    func testTheQueueIsChangedWithWhatCameBack() {
        func operation(_ kind: String, _ text: String, _ more: String = "") -> [String: Any] {
            try! JSONSerialization.jsonObject(with: Data(#"{"type":"queue-operation","operation":"\#(kind)","timestamp":"2026-12-29T16:52:31.034Z","content":"\#(text)"\#(more)}"#.utf8)) as! [String: Any]
        }
        func model(_ texts: String...) -> SessionTranscript {
            let m = SessionTranscript(tab: TabItem(name: "t"), provider: .claude, claudeFile: { nil }, codexThread: { nil })
            for text in texts { m.echo(text, queued: true); m.ingest([operation("enqueue", text)]) }
            return m
        }
        func queue(_ m: SessionTranscript) -> [String] { m.blocks.filter(\.inQueue).map(\.text) }
        // Moved and one taken out: Claude Code gives them all back, and two go again.
        let m = model("one", "two", "three")
        m.arrangeQueue([2, 0])
        XCTAssertEqual(queue(m), ["three", "one"], "at once")
        m.startRecall()
        XCTAssertFalse(m.hasRecalledAll)
        m.ingest([operation("popAll", "one"), operation("popAll", "two"), operation("popAll", "three")])
        XCTAssertTrue(m.hasRecalledAll)
        XCTAssertEqual(m.endRecall(), ["three", "one"])
        XCTAssertEqual(queue(m), ["three", "one"], "the rows stay while they are sent again")
        m.ingest([operation("enqueue", "three"), operation("enqueue", "one")])
        XCTAssertEqual(m.blocks.filter(\.inQueue).map(\.pending), [.queued, .queued])
        // The agent was quicker with one: it isn't sent twice, also not the one taken out.
        let quick = model("one", "two")
        quick.arrangeQueue([1])
        quick.startRecall()
        quick.ingest([operation("remove", "one", #","reason":"absorbed_mid_turn""#), operation("popAll", "two")])
        XCTAssertEqual(quick.endRecall(), ["two"])
        XCTAssertEqual(quick.blocks.filter { $0.kind == .user && $0.pending == nil }.map(\.text), ["one"], "it did get that one")
        // Nothing came back: all as it was.
        let still = model("one", "two")
        still.arrangeQueue([1, 0]); still.startRecall()
        XCTAssertEqual(still.endRecall(), [])
        XCTAssertEqual(still.blocks.filter(\.inQueue).map(\.pending), [.queued, .queued])
        // Pulled back in the terminal and never sent: it wasn't said.
        let dropped = model("one")
        dropped.ingest([operation("popAll", "one")])
        dropped.settleQueue()
        XCTAssertEqual(dropped.blocks.map(\.pending), [.removed])
        // An image goes along as it was sent; one only the terminal knows can't.
        let images = model("look at [Image #1]")
        XCTAssertNil(images.sentText(0))
        images.echo("see /tmp/none.png", queued: true)
        XCTAssertEqual(images.sentText(1), "see /tmp/none.png")
    }

    func testAPlanKeepsItsNumbersAndLevels() {
        let plan = MarkdownText("# Plan\n\n1. Read\n   - the parser\n2. Change it\n\n| a | b |\n| - | - |\n\nDone.")
        XCTAssertEqual(plan.segments, [
            .heading("Plan"),
            .bullets([.init(mark: "1.", text: "Read"), .init(mark: "•", text: "the parser", depth: 1), .init(mark: "2.", text: "Change it")]),
            .code("| a | b |\n| - | - |"), .paragraph("Done."),
        ])
    }
}
