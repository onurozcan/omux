import XCTest
import OmuxCore
@testable import omux

final class GeminiTests: XCTestCase {
    @MainActor
    func testDelegationStatusAndProviderIsolation() {
        let tab = UUID(), activity = BackgroundAgents.shared
        defer { activity.forgetGemini(tab) }
        let task = ["toolCallId": "child", "kind": "think", "title": "Delegating to agent 'reviewer'"]
        activity.updateGemini(tab, calls: [task, ["toolCallId": "other", "kind": "think", "title": "Working"]])
        XCTAssertEqual(activity.list(tab, .gemini).map(\.name), ["reviewer"])
        XCTAssertTrue(activity.list(tab, .codex).isEmpty)
        XCTAssertTrue(activity.list(tab, .claude).isEmpty)
        activity.updateGemini(tab, waiting: ["child"])
        XCTAssertEqual(activity.list(tab, .gemini).first?.blocked, true)
        activity.updateGemini(tab, calls: [["toolCallId": "child", "status": "completed"]])
        activity.updateGemini(tab, calls: [task], ended: true)
        XCTAssertEqual(activity.list(tab, .gemini).first?.label, "Completed")
        activity.updateGemini(tab, calls: [task, ["toolCallId": "invoke_agent-2", "status": "failed",
                                                  "rawInput": ["agent_name": "auditor"]]], replay: true)
        XCTAssertEqual(activity.list(tab, .gemini).map(\.label), ["Stopped", "Failed"])
        XCTAssertEqual(activity.list(tab, .gemini).last?.name, "auditor")
        XCTAssertTrue(activity.list(tab, .gemini).allSatisfy(\.finished))
        activity.updateGemini(tab, replay: true)
        XCTAssertTrue(activity.list(tab, .gemini).isEmpty)
    }

    private func fixture() throws -> URL {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: dir) }
        return dir
    }

    private func write(_ text: String, _ url: URL) throws {
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try text.write(to: url, atomically: true, encoding: .utf8)
    }

    func testProviderAndSessionIdentity() throws {
        XCTAssertEqual(SessionProvider.infer(command: "gemini"), .gemini)
        XCTAssertEqual(SessionProvider.infer(command: "gemini --resume latest"), .custom)
        XCTAssertEqual(SessionProvider.withBypassPermissions("gemini"), "gemini")
        XCTAssertFalse(SessionProvider.gemini.startsAutomatically(in: "/me/", home: "/me"))
        var tab = TabItem(name: "Session", command: "gemini")
        tab.provider = .gemini
        tab.geminiSessionID = UUID()
        let saved = try JSONDecoder().decode(TabItem.self, from: JSONEncoder().encode(tab))
        XCTAssertEqual(saved.provider, .gemini)
        XCTAssertEqual(saved.geminiSessionID, tab.geminiSessionID)
        XCTAssertNil(saved.codexThreadID)
    }

    func testWorktreeSetupReportsSuccessAndFailureBeforeStartingGemini() throws {
        let token = UUID()
        for (command, expected) in [("true;", "ok"), ("false", "failed")] {
            let shell = Process(), output = Pipe()
            shell.executableURL = URL(fileURLWithPath: "/bin/sh")
            shell.arguments = ["-c", Store.geminiSetup(command, token: token)]
            shell.standardOutput = output
            try shell.run()
            shell.waitUntilExit()
            let data = output.fileHandleForReading.readDataToEndOfFile()
            XCTAssertEqual(String(decoding: data, as: UTF8.self), "\u{1b}]7502;\(token):\(expected)\u{7}")
        }
    }

    func testHistoryUsesProjectRegistryAndSkipsContext() throws {
        let home = try fixture()
        try write(#"{"projects":{"/project":"p","/ignore":".."}}"#, home.appendingPathComponent("projects.json"))
        let dir = home.appendingPathComponent("tmp/p/chats")
        let id = UUID(), legacy = UUID()
        try write("""
        {"sessionId":"\(id)"}
        {"type":"user","content":[{"text":"<session_context>ignore</session_context>"}]}
        {"type":"user","content":[{"text":"hello"}]}
        """, dir.appendingPathComponent("session-one.jsonl"))
        try write("""
        {"sessionId":"\(legacy)","messages":[{"type":"user","content":"previous"}]}
        """, dir.appendingPathComponent("session-two.json"))
        try write("{}", dir.appendingPathComponent("session-unknown.jsonl"))
        let sessions = GeminiHistory.recent(home: home)
        XCTAssertEqual(sessions.count, 2)
        XCTAssertEqual(sessions.first { $0.id == id }?.prompt, "hello")
        XCTAssertEqual(sessions.first { $0.id == legacy }?.prompt, "previous")
        XCTAssertTrue(sessions.allSatisfy { $0.cwd == "/project" })
        XCTAssertEqual(GeminiHistory.recent(home: home, limit: 1).count, 1)
    }

    @MainActor
    func testToolsUseGeminiScopeAndRedactServerArguments() throws {
        let dir = try fixture(), home = dir.appendingPathComponent(".gemini"), project = dir.appendingPathComponent("work")
        try write(#"{"mcpServers":{"docs":{"command":"example","args":["secret"]}}}"#, home.appendingPathComponent("settings.json"))
        try write(#"{"mcpServers":{"docs":{"httpUrl":"https://example.org/secret","headers":{"X":"secret"}}}}"#,
                  project.appendingPathComponent(".gemini/settings.json"))
        try write(#"{"name":"disabled","mcpServers":{"ignored":{"command":"secret"}}}"#,
                  home.appendingPathComponent("extensions/disabled/gemini-extension.json"))
        try write(#"{"disabled":{"overrides":["!**"]}}"#, home.appendingPathComponent("extensions/extension-enablement.json"))
        let card = try XCTUnwrap(AgentConfig.geminiOverview(for: "mcp", project: project.path, home: home))
        XCTAssertEqual(card.rows.map(\.name), ["docs"])
        XCTAssertEqual(card.rows.first?.note, "project")
        XCTAssertEqual(card.rows.first?.detail, "HTTP")
        XCTAssertFalse(String(describing: card).contains("secret"))
        XCTAssertTrue(TranscriptPanel.offers(card, action: "mcp-add", message: ["fields": ["scope": "user", "transport": "stdio"]]))
        XCTAssertFalse(TranscriptPanel.offers(card, action: "mcp-add", message: ["fields": ["scope": "local", "transport": "stdio"]]))
        XCTAssertFalse(TranscriptPanel.offers(card, action: "mcp-import", message: [:]))
        XCTAssertEqual(HarnessCatalog.skillToken("review", provider: .gemini), "Use the review skill.")
    }

    @MainActor
    func testReplayingSameConversationIsIdempotentAndFreshStartClearsIt() {
        let model = SessionTranscript(tabID: UUID(), provider: .gemini, claudeFile: { nil }, codexThread: { nil })
        let id = UUID(), history: [[String: Any]] = [["sessionUpdate": "user_message_chunk", "content": ["text": "old"]]]
        model.beginGeminiConversation(id, replay: history)
        model.beginGeminiConversation(id, replay: history)
        XCTAssertEqual(model.blocks.map(\.text), ["old"])
        model.beginGeminiConversation(UUID(), replay: [])
        XCTAssertTrue(model.blocks.isEmpty)
        XCTAssertEqual(model.promptCount, 0)
        XCTAssertTrue(model.loaded)
    }

    @MainActor
    func testTranscriptMergesStreamAndUpdatesMatchingTool() {
        let model = SessionTranscript(tabID: UUID(), provider: .gemini, claudeFile: { nil }, codexThread: { nil })
        model.geminiUpdates([
            ["sessionUpdate": "user_message_chunk", "content": ["text": "<session_context>omit"]],
            ["sessionUpdate": "user_message_chunk", "content": ["text": "make a change"]],
            ["sessionUpdate": "tool_call", "kind": "edit", "toolCallId": "a", "title": "file"]
        ], history: true)
        model.geminiUpdates([
            ["sessionUpdate": "tool_call_update", "toolCallId": "a", "status": "completed",
             "content": [["type": "diff", "path": "file", "oldText": "1", "newText": "2"]]],
            ["sessionUpdate": "agent_message_chunk", "content": ["text": "Don"]]
        ])
        model.geminiUpdates([["sessionUpdate": "agent_message_chunk", "content": ["text": "e"]]])
        XCTAssertEqual(model.promptCount, 1)
        XCTAssertEqual(model.blocks.map(\.text), ["make a change", "", "Done"])
        XCTAssertEqual(model.blocks.first { $0.kind == .tools }?.tools.first?.new, "2")
        XCTAssertTrue(model.filesTouched.contains("file"))
    }

    @MainActor
    func testLargeImageUpdateLeavesTheACPPipeUsable() async throws {
        let root = try fixture(), cli = root.appendingPathComponent("fixture")
        let payload = String(repeating: "A", count: 4 * 1024 * 1024)
        let image = #"{"type":"image","data":"\#(payload)","mimeType":"image/png"}"#
        let update = #"{"sessionUpdate":"agent_message_chunk","content":\#(image)}"#
        try write(#"{"jsonrpc":"2.0","method":"session/update","params":{"sessionId":"test","update":\#(update)}}"# + "\n",
                  root.appendingPathComponent("update"))
        try write("""
        #!/bin/sh
        IFS= read -r line
        echo '{"jsonrpc":"2.0","id":1,"result":{"protocolVersion":1}}'
        IFS= read -r line
        cat update
        echo '{"jsonrpc":"2.0","id":2,"result":{"stopReason":"end_turn"}}'
        IFS= read -r line
        """, cli)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: cli.path)
        let connection = GeminiConnection()
        defer { connection.close() }
        var received = 0
        connection.onUpdate = { _, update in
            let content = update["content"] as? [String: Any]
            received = (content?["data"] as? String)?.utf8.count ?? 0
        }
        try await connection.start(in: root.path, environment: ["SHELL": cli.path, "PATH": "/usr/bin:/bin", "HOME": root.path])
        let response = try await connection.request("session/prompt", ["sessionId": "test"])
        XCTAssertEqual(received, payload.utf8.count)
        XCTAssertEqual(response["stopReason"] as? String, "end_turn")
    }

    @MainActor
    func testCancelKeepsPartialReplyAndTheNextTurnCanFinish() async throws {
        let root = try fixture(), cli = root.appendingPathComponent("fixture")
        let sid = UUID().uuidString.lowercased()
        try write("""
        #!/bin/sh
        expect() { IFS= read -r line && case "$line" in *"$1"*) return 0;; esac; exit 1; }
        expect initialize
        echo '{"jsonrpc":"2.0","id":1,"result":{"protocolVersion":1}}'
        expect new
        echo '{"jsonrpc":"2.0","id":2,"result":{"sessionId":"\(sid)"}}'
        expect first
        echo '{"jsonrpc":"2.0","method":"session/update","params":{"sessionId":"\(sid)","update":{"sessionUpdate":"agent_message_chunk","content":{"type":"text","text":"partial"}}}}'
        expect cancel
        echo '{"jsonrpc":"2.0","id":3,"result":{"stopReason":"cancelled"}}'
        expect second
        echo '{"jsonrpc":"2.0","id":4,"result":{"stopReason":"end_turn"}}'
        IFS= read -r line
        """, cli)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: cli.path)
        let transcript = SessionTranscript(tabID: UUID(), provider: .gemini, claudeFile: { nil }, codexThread: { nil })
        let session = GeminiSession(folder: root.path, sessionID: nil, model: nil, transcript: transcript,
                                    environment: ["SHELL": cli.path, "PATH": "/usr/bin:/bin", "HOME": root.path])
        defer { session.close() }
        var states: [TabRuntime.StatusState] = []
        session.onStatus = { state, _ in states.append(state) }
        await session.connect()
        XCTAssertTrue(session.send("first"))
        for _ in 0..<200 where transcript.blocks.last?.text != "partial" { try await Task.sleep(for: .milliseconds(10)) }
        session.cancel()
        for _ in 0..<200 where session.working { try await Task.sleep(for: .milliseconds(10)) }
        XCTAssertTrue(transcript.endsWithInterruption)
        XCTAssertEqual(transcript.blocks.map(\.text), ["first", "partial", "Interrupted"])
        XCTAssertTrue(session.send("second"))
        for _ in 0..<200 where session.working { try await Task.sleep(for: .milliseconds(10)) }
        XCTAssertFalse(transcript.endsWithInterruption)
        XCTAssertEqual(states, [.idle, .working, .idle, .working, .done])
        XCTAssertNil(session.error)
    }

    /// Exercise the actual line transport and request IDs with an isolated script. Never
    /// touch an installed agent, its login or a network endpoint from the test suite.
    @MainActor
    func testACPConversationAndApproval() async throws {
        let root = try fixture(), cli = root.appendingPathComponent("fixture")
        let id = UUID(), sid = id.uuidString.lowercased()
        try write("""
        #!/bin/sh
        expect() { IFS= read -r line && case "$line" in *"$1"*) return 0;; esac; exit 1; }
        expect initialize
        echo '{"jsonrpc":"2.0","id":1,"result":{"protocolVersion":1}}'
        expect new
        echo '{"jsonrpc":"2.0","id":2,"result":{"sessionId":"\(sid)","modes":{"availableModes":[{"id":"default"},{"id":"plan"}]},"models":{"availableModels":[{"modelId":"fast"}]}}}'
        expect plan
        echo '{"jsonrpc":"2.0","id":3,"result":{}}'
        expect fast
        echo '{"jsonrpc":"2.0","id":4,"result":{}}'
        expect sample
        echo '{"jsonrpc":"2.0","id":0,"method":"session/request_permission","params":{"sessionId":"\(sid)","toolCall":{"title":"write"},"options":[{"optionId":"deny-once","kind":"reject_once","name":"Reject"}]}}'
        expect deny-once
        echo '{"jsonrpc":"2.0","method":"session/update","params":{"sessionId":"\(sid)","update":{"sessionUpdate":"agent_message_chunk","content":{"type":"text","text":"reply"}}}}'
        echo '{"jsonrpc":"2.0","id":5,"result":{"stopReason":"end_turn"}}'
        IFS= read -r line
        """, cli)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: cli.path)
        let transcript = SessionTranscript(tabID: UUID(), provider: .gemini, claudeFile: { nil }, codexThread: { nil })
        let session = GeminiSession(folder: root.path, sessionID: nil, model: nil, transcript: transcript,
                                    environment: ["SHELL": cli.path, "PATH": "/usr/bin:/bin", "HOME": root.path])
        defer { session.close() }
        var saved: UUID?
        session.onConversation = { saved = $0; XCTAssertEqual($1, "sample") }
        await session.connect()
        XCTAssertTrue(session.ready, session.error ?? "not connected")
        XCTAssertNil(saved)
        await session.change("plan", mode: true)
        await session.change("fast", mode: false)
        XCTAssertEqual(session.mode, "plan")
        XCTAssertEqual(session.model, "fast")
        XCTAssertTrue(session.send("sample"))
        XCTAssertFalse(session.send("another"))
        await session.change("default", mode: true)
        XCTAssertEqual(session.mode, "plan", "A prompt in progress keeps its confirmed approval mode")
        XCTAssertEqual(saved, id)
        for _ in 0..<200 where session.approvals.isEmpty { try await Task.sleep(for: .milliseconds(10)) }
        let approval = try XCTUnwrap(session.approvals.first)
        session.answer(UUID(), option: "deny-once")
        session.answer(approval.id, option: "forged")
        XCTAssertEqual(session.approvals.count, 1)
        session.answer(approval.id, option: "deny-once")
        for _ in 0..<200 where session.working { try await Task.sleep(for: .milliseconds(10)) }
        XCTAssertFalse(session.working)
        XCTAssertNil(session.error)
        XCTAssertEqual(transcript.blocks.map(\.text), ["sample", "reply"])
    }
}
