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
        XCTAssertEqual(card.rows.first?.note, "This project")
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

    /// A session on a scripted CLI. `reply N` answers request N, `say` streams text, and `await F`
    /// waits for the test to put down a file, so nothing depends on timing.
    @MainActor
    private func scripted(_ script: String, images: Bool = false) throws -> (session: GeminiSession, transcript: SessionTranscript, root: URL) {
        let root = try fixture(), cli = root.appendingPathComponent("fixture")
        let sid = UUID().uuidString.lowercased()
        try write("""
        #!/bin/sh
        expect() { IFS= read -r line && case "$line" in *"$1"*) return 0;; esac; exit 1; }
        keep() { IFS= read -r line; printf '%s' "$line" > "$1"; }
        await() { while [ ! -f "$1" ]; do sleep 0.01; done; }
        reply() { echo '{"jsonrpc":"2.0","id":'$1',"result":{"stopReason":"'$2'"}}'; }
        say() { echo '{"jsonrpc":"2.0","method":"session/update","params":{"sessionId":"\(sid)","update":{"sessionUpdate":"agent_message_chunk","content":{"type":"text","text":"'$1'"}}}}'; }
        expect initialize
        echo '{"jsonrpc":"2.0","id":1,"result":{"protocolVersion":1,"agentCapabilities":{"promptCapabilities":{"image":\(images)}}}}'
        expect new
        echo '{"jsonrpc":"2.0","id":2,"result":{"sessionId":"\(sid)"}}'
        \(script)
        IFS= read -r line
        """, cli)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: cli.path)
        let transcript = SessionTranscript(tabID: UUID(), provider: .gemini, claudeFile: { nil }, codexThread: { nil })
        let session = GeminiSession(folder: root.path, sessionID: nil, model: nil, transcript: transcript,
                                    environment: ["SHELL": cli.path, "PATH": "/usr/bin:/bin", "HOME": root.path])
        return (session, transcript, root)
    }

    @MainActor
    private func shown(_ transcript: SessionTranscript) -> [String] {
        transcript.blocks.filter { $0.pending != .removed }.map(\.text)
    }

    @MainActor
    func testQueuedPromptsGoInTheirOrderWhenTheTurnEnds() async throws {
        let (session, transcript, root) = try scripted("""
        expect first
        say par
        await go
        say tial
        reply 3 end_turn
        expect third
        reply 4 end_turn
        expect second
        reply 5 end_turn
        """)
        defer { session.close() }
        var states: [TabRuntime.StatusState] = [], unsent: [String] = []
        session.onStatus = { state, _ in states.append(state) }
        session.onUnsent = { unsent.append($0) }
        XCTAssertFalse(session.submit("early"), "Nothing is queued before Gemini is connected")
        await session.connect()
        XCTAssertTrue(session.submit("first"))
        try await waitUntil { transcript.blocks.last?.text == "par" }
        for text in ["second", "dropped", "third"] { XCTAssertTrue(session.submit(text)) }
        XCTAssertFalse(session.submit("  "))
        XCTAssertFalse(session.send("strict"), "Another agent's prompt is not queued behind the user's")
        func queue() -> [ChatBlock] { transcript.blocks.filter(\.inQueue) }
        session.requeue("remove", block: queue()[1].id)
        session.requeue("down", block: queue()[1].id)
        XCTAssertEqual(queue().map(\.text), ["second", "third"], "The last one can't go further down")
        session.requeue("up", block: queue()[1].id)
        XCTAssertEqual(queue().map(\.text), ["third", "second"])
        XCTAssertEqual(queue().map { session.queued($0.id) }, ["third", "second"])
        try write("", root.appendingPathComponent("go"))
        try await waitUntil { !session.working }
        XCTAssertEqual(shown(transcript), ["first", "partial", "third", "second"], "The reply isn't cut in two by a prompt queued in the middle of it")
        XCTAssertEqual(states, [.idle, .working, .working, .working, .done], "Done once, after the last")
        XCTAssertEqual(transcript.promptCount, 3)
        XCTAssertFalse(transcript.hasQueuedEchoes)
        XCTAssertTrue(unsent.isEmpty)
    }

    @MainActor
    func testStopGivesTheQueueBackAndTheNextMessageStillGoes() async throws {
        let (session, transcript, root) = try scripted("""
        expect first
        say working
        expect cancel
        await go
        reply 3 cancelled
        expect after
        reply 4 end_turn
        """)
        defer { session.close() }
        var states: [TabRuntime.StatusState] = [], unsent: [String] = []
        session.onStatus = { state, _ in states.append(state) }
        session.onUnsent = { unsent.append($0) }
        await session.connect()
        XCTAssertTrue(session.submit("first"))
        try await waitUntil { transcript.blocks.last?.text == "working" }
        XCTAssertTrue(session.submit("second"))
        XCTAssertTrue(session.submit("third"))
        session.cancel()
        XCTAssertEqual(unsent, ["second\n\nthird"])
        XCTAssertFalse(transcript.hasQueuedEchoes)
        // Written while Gemini is still stopping.
        XCTAssertTrue(session.submit("after"))
        try write("", root.appendingPathComponent("go"))
        try await waitUntil { !session.working }
        XCTAssertEqual(unsent.count, 1)
        XCTAssertEqual(shown(transcript), ["first", "working", "Interrupted", "after"])
        XCTAssertEqual(states, [.idle, .working, .working, .done])
    }

    @MainActor
    func testSendNowStopsTheTurnAndKeepsTheQueue() async throws {
        let (session, transcript, _) = try scripted("""
        expect first
        say working
        expect cancel
        reply 3 cancelled
        expect second
        reply 4 end_turn
        """)
        defer { session.close() }
        var unsent: [String] = []
        session.onUnsent = { unsent.append($0) }
        await session.connect()
        XCTAssertTrue(session.submit("first"))
        try await waitUntil { transcript.blocks.last?.text == "working" }
        XCTAssertTrue(session.submit("second"))
        session.requeue("now", block: try XCTUnwrap(transcript.blocks.last(where: \.inQueue)).id)
        try await waitUntil { !session.working }
        XCTAssertEqual(shown(transcript), ["first", "working", "Interrupted", "second"])
        XCTAssertTrue(unsent.isEmpty)
    }

    @MainActor
    func testTheQueueComesBackWhenGeminiQuits() async throws {
        let (session, transcript, root) = try scripted("""
        expect first
        say working
        await go
        exit 0
        """)
        defer { session.close() }
        var unsent: [String] = []
        session.onUnsent = { unsent.append($0) }
        await session.connect()
        XCTAssertTrue(session.submit("first"))
        try await waitUntil { transcript.blocks.last?.text == "working" }
        XCTAssertTrue(session.submit("second"))
        try write("", root.appendingPathComponent("go"))
        try await waitUntil { !unsent.isEmpty }
        XCTAssertEqual(unsent, ["second"])
        XCTAssertFalse(session.ready)
        XCTAssertNotNil(session.error)
    }

    private func image(_ width: Int, _ height: Int, _ type: NSBitmapImageRep.FileType, clear: Bool = false) throws -> Data {
        let rep = try XCTUnwrap(NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: width, pixelsHigh: height, bitsPerSample: 8, samplesPerPixel: 4,
                                                 hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0))
        if !clear, let bytes = rep.bitmapData { memset(bytes, 0xff, rep.bytesPerRow * height) }
        return try XCTUnwrap(rep.representation(using: type, properties: [:]))
    }

    @MainActor
    func testAnImageGoesWithTheUsersPromptOnly() async throws {
        let (session, transcript, root) = try scripted("""
        keep one
        reply 3 end_turn
        keep two
        reply 4 end_turn
        """, images: true)
        defer { session.close() }
        var title: String?
        session.onConversation = { title = $1 }
        let file = root.appendingPathComponent("a shot.png"), data = try image(20, 10, .png)
        try data.write(to: file)
        let text = "what is this \"\(file.path)\""
        await session.connect()
        XCTAssertTrue(session.submit(text, images: true))
        try await waitUntil { !session.working }
        XCTAssertTrue(session.send(text))
        try await waitUntil { !session.working }
        func prompt(_ name: String) throws -> [[String: Any]] {
            let object = try JSONSerialization.jsonObject(with: Data(contentsOf: root.appendingPathComponent(name))) as? [String: Any]
            return try XCTUnwrap((object?["params"] as? [String: Any])?["prompt"] as? [[String: Any]])
        }
        let first = try prompt("one")
        XCTAssertEqual(first.map { $0["type"] as? String }, ["text", "image"])
        XCTAssertEqual(first[0]["text"] as? String, text, "The path stays, for a request to use the file")
        XCTAssertEqual(first[1]["mimeType"] as? String, "image/png")
        XCTAssertEqual(first[1]["data"] as? String, data.base64EncodedString())
        XCTAssertEqual(try prompt("two").map { $0["type"] as? String }, ["text"], "A file another agent names isn't read")
        XCTAssertEqual(title, "what is this")
        XCTAssertEqual(shown(transcript), ["what is this", "what is this"])
        try await waitUntil { transcript.blocks.first?.images.isEmpty == false }
    }

    func testImagesAreConvertedToWhatGeminiTakes() throws {
        let root = try fixture()
        func file(_ name: String, _ data: Data) throws -> String {
            let url = root.appendingPathComponent(name)
            try data.write(to: url)
            return url.path
        }
        let gif = try XCTUnwrap(GeminiImages.picture(at: file("a.gif", image(8, 8, .gif))))
        XCTAssertEqual(gif.type, "image/jpeg")
        let wide = try XCTUnwrap(GeminiImages.picture(at: file("wide.png", image(4000, 40, .png, clear: true))))
        let read = try XCTUnwrap(NSBitmapImageRep(data: wide.data))
        XCTAssertEqual(read.pixelsWide, GeminiImages.longestSide)
        XCTAssertGreaterThan(try XCTUnwrap(read.colorAt(x: 5, y: 5)).redComponent, 0.95, "What is clear turns white, not black")
        // Its contents decide, not its name.
        let named = try XCTUnwrap(GeminiImages.picture(at: file("really-jpeg.png", image(8, 8, .jpeg))))
        XCTAssertEqual(named.type, "image/jpeg")
        let secret = try file("not-an-image.png", Data("password".utf8))
        XCTAssertNil(GeminiImages.picture(at: secret))
        XCTAssertNil(GeminiImages.picture(at: root.path))

        let a = try file("one.png", image(8, 8, .png)), b = try file("two.png", image(8, 8, .png))
        let size = try Data(contentsOf: URL(fileURLWithPath: a)).count
        let found = GeminiImages.read(from: "\(a) \(secret) \(b) \(a) /missing.png", limit: size)
        XCTAssertEqual(found.pictures.count, 1, "Each once, and no more than fit")
        XCTAssertEqual(found.leftOut, 2)
    }

    @MainActor
    func testAReopenedPromptShowsItsImage() async throws {
        let root = try fixture(), file = root.appendingPathComponent("shot.png")
        try image(20, 10, .png).write(to: file)
        let model = SessionTranscript(tabID: UUID(), provider: .gemini, claudeFile: { nil }, codexThread: { nil })
        model.beginGeminiConversation(UUID(), replay: [
            ["sessionUpdate": "user_message_chunk", "content": ["text": "look \(file.path)[Image: image/png, 0.2 KB]"]],
            ["sessionUpdate": "user_message_chunk", "content": ["text": "gone /no/shot.png[Image: image/png, 0.2 KB]"]]
        ])
        XCTAssertEqual(model.blocks.map(\.text), ["look", "gone /no/shot.png[Image: image/png, 0.2 KB]"])
        try await waitUntil { model.blocks.first?.images.count == 1 }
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
