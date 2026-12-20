import Combine
import XCTest
@testable import omux
@testable import OmuxCore

/// The transcript parser against records shaped like Claude Code 2.1's. A change in the
/// format shows up here before it shows up as a blank page.
@MainActor
final class TranscriptTests: XCTestCase {
    private func model() -> SessionTranscript {
        SessionTranscript(tab: TabItem(name: "t"), provider: .custom, claudeFile: { nil }, codexThread: { nil })
    }

    private func object(_ json: String) -> [String: Any] {
        try! JSONSerialization.jsonObject(with: Data(json.utf8)) as! [String: Any]
    }

    /// The model announces changes by hand since it left SwiftUI's @Published behind for the
    /// core: views and the session host must both hear a new block before it lands.
    func testAChangeIsAnnouncedToSwiftUIAndToTheHost() {
        let m = model()
        var published = 0, called = 0
        let watching = m.objectWillChange.sink { published += 1 }
        m.onChange = { called += 1 }
        let before = m.version
        m.ingest([object(#"{"type":"user","timestamp":"2026-11-04T10:00:00.000Z","message":{"role":"user","content":"hello"}}"#)])
        XCTAssertGreaterThan(m.version, before)
        XCTAssertGreaterThan(published, 0)
        XCTAssertEqual(published, called)
        watching.cancel()
    }

    /// omux pins the session id it starts Claude Code with, and /clear keeps that file on disk, so
    /// the pinned transcript kept winning and the panel stayed on the cleared conversation.
    func testTheRunningClaudesConversationWinsOverThePinnedOne() {
        let files = ["pinned": URL(fileURLWithPath: "/p.jsonl"), "live": URL(fileURLWithPath: "/l.jsonl")]
        XCTAssertEqual(Store.claudeTranscriptURL(pinned: "pinned", live: ["live"], lookup: { files[$0] }), files["live"])
        XCTAssertEqual(Store.claudeTranscriptURL(pinned: "pinned", live: ["unwritten"], lookup: { files[$0] }), files["pinned"])
        XCTAssertEqual(Store.claudeTranscriptURL(pinned: "pinned", live: [], lookup: { files[$0] }), files["pinned"])
    }

    /// Claude Code wraps a pasted prompt in a tag in its queue records. Read as an injected
    /// record and dropped, the prompt stayed "Queued" after the agent had taken it mid-turn.
    func testAPastedPromptLeavesTheQueueWhenTakenMidTurn() {
        let m = SessionTranscript(tab: TabItem(name: "t"), provider: .claude, claudeFile: { nil }, codexThread: { nil })
        m.echo("what is this\nlong pasted text", queued: true)
        let wrapped = #"<pasted_content id=\"d420\">\nwhat is this\nlong pasted text\n</pasted_content id=\"d420\">"#
        m.ingest([object(#"{"type":"queue-operation","operation":"enqueue","timestamp":"2026-11-13T19:46:54.110Z","content":"\#(wrapped)"}"#)])
        XCTAssertEqual(m.blocks.filter { $0.kind == .user }.count, 1, "the record is the echo, not a second prompt")
        XCTAssertEqual(m.blocks.last?.pending, .queued)
        m.ingest([object(#"{"type":"queue-operation","operation":"remove","timestamp":"2026-11-13T19:47:16.697Z","content":"\#(wrapped)","reason":"absorbed_mid_turn"}"#)])
        XCTAssertNil(m.blocks.last?.pending)
    }

    /// A queue record this reader can't match must not leave a prompt "Queued" for good:
    /// once the agent is idle, what still waits is settled as sent.
    func testQueuedPromptsSettleOnceTheAgentIsIdle() {
        let m = SessionTranscript(tab: TabItem(name: "t"), provider: .claude, claudeFile: { nil }, codexThread: { nil })
        m.echo("first", queued: true)
        m.ingest([object(#"{"type":"queue-operation","operation":"enqueue","timestamp":"2026-11-13T19:46:54.110Z","content":"first"}"#)])
        m.echo("second, never confirmed", queued: true)
        XCTAssertTrue(m.hasQueuedEchoes)
        m.settleQueue()
        XCTAssertFalse(m.hasQueuedEchoes)
        XCTAssertEqual(m.blocks.filter { $0.kind == .user }.map(\.pending), [nil, nil])
        XCTAssertEqual(m.blocks.filter { $0.kind == .user }.map(\.text), ["first", "second, never confirmed"])
    }

    func testHistoryBatchMatchesQueuedPromptsOnceAndDiscardsOnlyExpiredOnes() {
        let model = SessionTranscript(tab: TabItem(name: "history"), provider: .claude, claudeFile: { nil }, codexThread: { nil })
        model.ingest([
            object(#"{"type":"queue-operation","operation":"enqueue","timestamp":"2026-11-13T19:20:00Z","content":"stale"}"#),
            object(#"{"type":"queue-operation","operation":"enqueue","timestamp":"2026-11-13T19:46:54Z","content":"same"}"#),
            object(#"{"type":"user","timestamp":"2026-11-13T19:46:55Z","message":{"role":"user","content":"same"}}"#),
            object(#"{"type":"user","timestamp":"2026-11-13T19:46:56Z","message":{"role":"user","content":"same"}}"#),
            object(#"{"type":"queue-operation","operation":"enqueue","timestamp":"2026-11-13T19:46:57Z","content":"last"}"#)
        ])
        let prompts = model.blocks.filter { $0.kind == .user }
        XCTAssertEqual(prompts.map(\.text), ["stale", "same", "same", "last"])
        XCTAssertEqual(prompts.map(\.pending), [.removed, nil, nil, .queued])
    }

    private func claude() -> SessionTranscript {
        SessionTranscript(tab: TabItem(name: "t"), provider: .claude, claudeFile: { nil }, codexThread: { nil })
    }

    private func queue(_ operation: String, _ content: String, reason: String? = nil) -> [String: Any] {
        var record: [String: Any] = ["type": "queue-operation", "operation": operation, "timestamp": "2026-11-13T19:46:54.110Z", "content": content]
        if let reason { record["reason"] = reason }
        return record
    }

    private func prompt(_ text: String) -> [String: Any] {
        ["type": "user", "timestamp": "2026-11-13T19:47:30.000Z", "message": ["role": "user", "content": text]]
    }

    // The queue's records, in the shapes Claude Code 2.1 writes them (surveyed over 2,400 of
    // them): enqueue and popAll carry only the text, remove a reason or none, dequeue nothing.

    /// A record's text is cut where it is long and spaced differently where an image path
    /// was taken out; the echo holds the text as typed. They are still the same prompt.
    func testAQueueRecordFindsItsEchoThroughLengthAndSpacing() {
        let m = claude()
        let long = String(repeating: "lorem ipsum dolor ", count: 7000)
        m.echo(long, queued: true)
        m.ingest([queue("enqueue", long)])
        XCTAssertEqual(m.blocks.filter(\.inQueue).count, 1)
        XCTAssertEqual(m.blocks.last?.pending, .queued)
        m.echo("look  at\nthis", queued: true)
        m.ingest([queue("enqueue", "look at this")])
        XCTAssertEqual(m.blocks.filter { $0.kind == .user }.count, 2, "each record is its echo, not a new prompt")
        XCTAssertEqual(m.blocks.filter(\.inQueue).map(\.pending), [.queued, .queued])
    }

    /// Delivered to the agent, under either reason Claude Code gives, a prompt stands as sent;
    /// removed with no reason, it was pulled back.
    func testRemovalReasonsTellDeliveredFromPulledBack() {
        for reason in ["absorbed_mid_turn", "delivered_to_agent"] {
            let m = claude()
            m.echo("carry on", queued: true)
            m.ingest([queue("enqueue", "carry on"), queue("remove", "carry on", reason: reason)])
            XCTAssertNil(m.blocks.last?.pending, reason)
            XCTAssertFalse(m.hasQueuedEchoes)
        }
        let m = claude()
        m.echo("never mind", queued: true)
        m.ingest([queue("enqueue", "never mind"), queue("remove", "never mind")])
        XCTAssertEqual(m.blocks.last?.pending, .removed)
    }

    /// Prompts waiting at the turn's end are taken together: one popAll each, then a single
    /// prompt record with them all. The first echo becomes it and the others fold away.
    func testPromptsTakenTogetherBecomeOneRecord() {
        let m = claude()
        m.echo("one", queued: true); m.echo("two", queued: true)
        m.ingest([queue("enqueue", "one"), queue("enqueue", "two"), queue("popAll", "one"), queue("popAll", "two"), prompt("one\ntwo")])
        let prompts = m.blocks.filter { $0.kind == .user }
        XCTAssertEqual(prompts.map(\.pending), [nil, .removed])
        XCTAssertEqual(prompts.first?.text, "one\ntwo")
        XCTAssertFalse(m.hasQueuedEchoes)
    }

    /// One prompt taken from the queue: a dequeue, then its record, which the oldest waiting
    /// echo becomes even if the text differs.
    func testADequeuedPromptBecomesItsRecord() {
        let m = claude()
        m.echo("first", queued: true); m.echo("second", queued: true)
        m.ingest([queue("enqueue", "first"), queue("enqueue", "second"), ["type": "queue-operation", "operation": "dequeue"], prompt("first")])
        XCTAssertEqual(m.blocks.filter { $0.kind == .user }.map(\.pending), [nil, .queued])
    }

    /// Task notifications and agent messages pass through the queue too. They are not prompts.
    func testInjectedQueueRecordsAreNotPrompts() {
        let m = claude()
        m.ingest([queue("enqueue", "<task-notification>\n<task-id>bab55qonx</task-id>\n</task-notification>"),
                  queue("remove", "<task-notification>\n<task-id>bab55qonx</task-id>\n</task-notification>", reason: "delivered_to_agent")])
        XCTAssertTrue(m.blocks.filter { $0.kind == .user }.isEmpty)
    }

    func testTurnsToolsAndResults() {
        let m = model()
        m.ingest([
            object(#"{"type":"user","timestamp":"2026-11-04T10:00:00.000Z","message":{"role":"user","content":"fix the build"}}"#),
            object(#"{"type":"assistant","timestamp":"2026-11-04T10:00:03.000Z","message":{"id":"m1","model":"claude-opus-5-5","usage":{"input_tokens":2,"cache_read_input_tokens":100,"output_tokens":40},"content":[{"type":"thinking","thinking":"look first"},{"type":"text","text":"Reading the file."},{"type":"tool_use","id":"t1","name":"Read","input":{"file_path":"/tmp/a.swift"}}]}}"#),
            object(#"{"type":"user","timestamp":"2026-11-04T10:00:04.000Z","message":{"role":"user","content":[{"type":"tool_result","tool_use_id":"t1","content":"let x = 1"}]}}"#),
            object(#"{"type":"assistant","timestamp":"2026-11-04T10:00:09.000Z","message":{"id":"m2","model":"claude-opus-5-5","usage":{"input_tokens":1,"output_tokens":10},"content":[{"type":"tool_use","id":"t2","name":"TodoWrite","input":{"todos":[{"content":"one","status":"completed"},{"content":"two","status":"pending"}]}}]}}"#),
            object(#"{"type":"user","timestamp":"2026-11-04T10:00:20.000Z","message":{"role":"user","content":"thanks"}}"#),
        ])
        let kinds = m.blocks.map(\.kind)
        XCTAssertEqual(kinds, [.user, .thinking, .assistant, .tools, .todos, .note, .user])
        XCTAssertEqual(m.blocks[3].tools.first?.result, "let x = 1")
        XCTAssertEqual(m.blocks[3].tools.first?.path, "/tmp/a.swift")
        XCTAssertEqual(m.blocks[4].todos.map(\.status), ["completed", "pending"])
        XCTAssertEqual(m.blocks[5].text, "Worked for 9s")
        XCTAssertEqual(m.blocks[2].model, "claude-opus-5-5")
        XCTAssertEqual(m.blocks[2].tokensIn, 102)
        XCTAssertEqual(m.totalOut, 50)
    }

    func testQueueRecordsFollowClaudeCodesQueue() {
        let m = model()
        m.ingest([object(#"{"type":"user","timestamp":"2026-11-04T10:00:00.000Z","message":{"role":"user","content":"start"}}"#)])
        // Sent from the compose box while the agent worked, then recorded by Claude Code.
        m.echo("polish settings", queued: true)
        XCTAssertEqual(m.blocks[1].pending, .queuing, "on its way until Claude Code records it")
        m.ingest([object(#"{"type":"queue-operation","operation":"enqueue","timestamp":"2026-11-04T10:00:05.000Z","content":"polish settings"}"#)])
        XCTAssertEqual(m.blocks.filter { $0.kind == .user }.count, 2, "the record matches the echo instead of adding a bubble")
        XCTAssertEqual(m.blocks[1].pending, .queued)
        // Typed straight into the terminal: no echo, so the record makes the bubble.
        m.ingest([object(#"{"type":"queue-operation","operation":"enqueue","timestamp":"2026-11-04T10:00:06.000Z","content":"and the icon"}"#)])
        XCTAssertEqual(m.blocks[2].text, "and the icon")
        XCTAssertEqual(m.blocks[2].pending, .queued)
        // Taken in the middle of the turn: a real prompt now, and no user record will follow.
        m.ingest([object(#"{"type":"queue-operation","operation":"remove","reason":"absorbed_mid_turn","timestamp":"2026-11-04T10:00:07.000Z","content":"polish settings"}"#)])
        XCTAssertNil(m.blocks[1].pending)
        XCTAssertEqual(m.promptCount, 2)
        // Taken together at the turn's end: one record stands for both.
        m.ingest([object(#"{"type":"queue-operation","operation":"enqueue","timestamp":"2026-11-04T10:00:08.000Z","content":"one more"}"#)])
        m.ingest([
            object(#"{"type":"queue-operation","operation":"popAll","content":"and the icon"}"#),
            object(#"{"type":"queue-operation","operation":"popAll","content":"one more"}"#),
            object(#"{"type":"user","timestamp":"2026-11-04T10:00:30.000Z","message":{"role":"user","content":"and the icon\none more"}}"#),
        ])
        XCTAssertEqual(m.blocks[2].text, "and the icon\none more")
        XCTAssertNil(m.blocks[2].pending)
        XCTAssertEqual(m.blocks[3].pending, .removed)
        XCTAssertEqual(m.blocks.filter { $0.kind == .user && $0.pending == nil }.count, 3)
        // Injected content passes through the queue too and never shows.
        m.ingest([object(#"{"type":"queue-operation","operation":"enqueue","content":"<task-notification>x</task-notification>"}"#)])
        XCTAssertEqual(m.blocks.count, 4)
        // Read back long after the fact: a prompt taken one at a time resolves to its record whatever its age.
        let old = model()
        old.ingest([
            object(#"{"type":"queue-operation","operation":"enqueue","timestamp":"2026-11-01T10:00:05.000Z","content":"later please"}"#),
            object(#"{"type":"queue-operation","operation":"dequeue","timestamp":"2026-11-01T10:02:00.000Z"}"#),
            object(#"{"type":"user","timestamp":"2026-11-01T10:02:00.500Z","message":{"role":"user","content":"later please"}}"#),
        ])
        XCTAssertEqual(old.blocks.filter { $0.kind == .user }.count, 1)
        XCTAssertNil(old.blocks.first?.pending)
    }

    func testPastedContentWrapperIsStripped() {
        let m = model()
        m.ingest([object(#"{"type":"user","message":{"role":"user","content":"look at this\n<pasted_content id=\"acec\">\nline one\nline two\n</pasted_content id=\"acec\">"}}"#)])
        XCTAssertEqual(m.blocks.first?.text, "look at this\nline one\nline two")
    }

    func testMCPHealthParsesTheCLIsList() {
        let output = """
        Checking MCP server health…

        claude.ai Google Drive: https://drivemcp.googleapis.com/mcp/v1 - ✔ Connected
        plugin:cloudflare:cloudflare: https://mcp.cloudflare.com/mcp (HTTP) - ! Needs authentication
        meta-ads: https://mcp.facebook.com/ads (HTTP) - ✘ Failed to connect — Server rejected the configured Authorization header (HTTP 401).
        xcode: xcrun mcpbridge - ✔ Connected
        """
        let health = AgentConfig.parseMCPHealth(output)
        XCTAssertEqual(health.count, 4)
        XCTAssertEqual(health["claude.ai Google Drive"]?.state, "on")
        XCTAssertEqual(health["plugin:cloudflare:cloudflare"], AgentConfig.Health(state: "ask", note: "Needs sign-in", target: "https://mcp.cloudflare.com/mcp"))
        XCTAssertEqual(health["meta-ads"]?.state, "off")
        XCTAssertEqual(health["meta-ads"]?.note, "Failed: Server rejected the configured Authorization header (HTTP 401).")
        XCTAssertEqual(health["xcode"]?.target, "xcrun mcpbridge")
        // Folded into the overview: servers the config doesn't list come from the CLI, with the right actions.
        let overview = AgentConfig.mcp(project: "/nonexistent/project", health: health)
        let cloudflare = overview.rows.first { $0.name == "plugin:cloudflare:cloudflare" }
        XCTAssertEqual(cloudflare?.actions, ["login"])
        XCTAssertEqual(cloudflare?.note, "plugin · Needs sign-in")
        XCTAssertEqual(overview.rows.first { $0.name == "meta-ads" }?.actions.first, "reconnect")
        XCTAssertEqual(overview.kind, "mcp")
    }

    private func pngFile() throws -> URL {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("omux-test-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let file = dir.appendingPathComponent("shot one.png")
        let image = NSImage(size: NSSize(width: 4, height: 4), flipped: false) { rect in NSColor.red.setFill(); rect.fill(); return true }
        let png = NSBitmapImageRep(data: image.tiffRepresentation!)!.representation(using: .png, properties: [:])!
        try png.write(to: file)
        return file
    }

    func testClaudeReadsTheReplyAfterALargeInlineImage() async throws {
        let path = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: path) }
        let data = String(repeating: "A", count: 3_288_856)
        let image = #"{"type":"image","source":{"type":"base64","media_type":"image/png","data":"\#(data)"}}"#
        let prompt = #"{"type":"user","message":{"role":"user","content":[\#(image),{"type":"text","text":"Describe this"}]}}"#
        let reply = #"{"type":"assistant","message":{"role":"assistant","content":[{"type":"text","text":"Ready"}]}}"#
        try "\(prompt)\n\(reply)\n".write(to: path, atomically: true, encoding: .utf8)
        let model = SessionTranscript(tabID: UUID(), provider: .claude, claudeFile: { path }, codexThread: { nil })
        model.resume()
        defer { model.pause() }
        for _ in 0..<200 where !model.loaded { try await Task.sleep(for: .milliseconds(10)) }
        XCTAssertEqual(model.blocks.map(\.text), ["Describe this", "Ready"])
    }

    func testImagePathsInPromptsBecomeThumbnails() throws {
        let file = try pngFile()
        let m = model()
        m.ingest([object(#"{"type":"user","message":{"role":"user","content":"why this? \"\#(file.path)\" /nonexistent/x.png and done"}}"#)])
        XCTAssertEqual(m.blocks.first?.text, "why this? /nonexistent/x.png and done")
        XCTAssertEqual(m.blocks.first?.images.count, 1)
        XCTAssertTrue(m.blocks.first?.images.first?.hasPrefix("data:image/jpeg;base64,") == true)
        // The echo matches the record: both are shown without the path.
        let e = model()
        e.echo("look \"\(file.path)\"", queued: false)
        XCTAssertEqual(e.blocks.first?.text, "look")
        e.ingest([object(#"{"type":"user","message":{"role":"user","content":"look \\\"\#(file.path)\\\""}}"#)])
        XCTAssertEqual(e.blocks.count, 1)
        XCTAssertNil(e.blocks.first?.pending)
    }

    /// Making a thumbnail held the main thread for a good part of a second per screenshot: the
    /// echo shows its text at once, and its images fill into the same bubble once they're made,
    /// after whatever arrived meanwhile.
    func testAnEchoShowsItsTextAtOnceAndItsImagesAfter() async throws {
        let file = try pngFile()
        let m = claude()
        m.echo("look \"\(file.path)\"", queued: false)
        XCTAssertEqual(m.blocks.first?.text, "look")
        XCTAssertEqual(m.blocks.first?.images, [])
        m.echo("and another", queued: true)
        for _ in 0..<300 where m.blocks[0].images.isEmpty { try await Task.sleep(nanoseconds: 10_000_000) }
        XCTAssertEqual(m.blocks.map(\.id), [0, 1])
        XCTAssertEqual(m.blocks[0].images.count, 1)
        XCTAssertTrue(m.blocks[0].images.first?.hasPrefix("data:image/jpeg;base64,") == true)
        XCTAssertEqual(m.blocks[1].images, [])
        // Once the agent's record has taken the echo, its images are the record's: the record
        // lands before the decode can, and the decode is awaited before looking.
        let r = claude()
        r.echo("look \"\(file.path)\"", queued: false)
        r.ingest([prompt("look")])
        await r.thumbnailWork?.value
        XCTAssertNil(r.blocks[0].pending)
        XCTAssertEqual(r.blocks[0].images, [])
        r.echo("again \"\(file.path)\"", queued: false)
        await r.thumbnailWork?.value
        XCTAssertEqual(r.blocks[1].images.count, 1)
    }

    /// A queued prompt handed to the agent mid-turn has no record coming: absorbed before its
    /// thumbnails are made, it still gets them.
    func testAnAbsorbedEchoKeepsItsImages() async throws {
        let file = try pngFile()
        let m = claude()
        m.echo("look \"\(file.path)\"", queued: true)
        m.ingest([queue("enqueue", "look"), queue("remove", "look", reason: "absorbed_mid_turn")])
        XCTAssertNil(m.blocks[0].pending)
        for _ in 0..<300 where m.blocks[0].images.isEmpty { try await Task.sleep(nanoseconds: 10_000_000) }
        XCTAssertEqual(m.blocks[0].images.count, 1)
    }

    func testClaudeStopBeforeOrAfterTheFirstReply() {
        var rt = TabRuntime(provider: .claude, statusState: .working)
        XCTAssertNil(rt.reportedKind(nil, for: .idle))
        rt.statusKind = "interrupting"
        XCTAssertEqual(rt.reportedKind(nil, for: .working), "interrupting")
        XCTAssertNil(rt.reportedKind(nil, for: .done))
        XCTAssertEqual(rt.reportedKind("permission", for: .blocked), "permission")
        rt.statusKind = rt.reportedKind(nil, for: .idle)
        rt.statusState = .idle
        XCTAssertEqual(rt.statusLine(), "Interrupted")
        XCTAssertEqual(rt.reportedKind(nil, for: .idle), "interrupted")
        XCTAssertNil(rt.reportedKind(nil, for: .working))

        let m = claude()
        m.ingest([
            object(#"{"type":"user","message":{"role":"user","content":"Check"}} "#),
            object(#"{"type":"assistant","message":{"role":"assistant","content":[{"type":"text","text":"Part of the reply"}]}}"#),
            object(#"{"type":"user","message":{"role":"user","content":[{"type":"text","text":"[Request interrupted by user]"}]}}"#)
        ])
        XCTAssertTrue(m.endsWithInterruption)
        XCTAssertEqual(m.blocks.map(\.text), ["Check", "Part of the reply", "Interrupted"])
        m.echo("Next", queued: false)
        XCTAssertFalse(m.endsWithInterruption)
    }

    /// A Codex thread whose items the test sets.
    private final class FakeCodex: CodexThreads {
        var items: [[String: Any]] = []
        var handler: ((CodexTranscriptEvent) -> Void)?
        /// How many times the transcript has read the thread.
        var reads = 0
        var connected = true
        func isConnected(_ tabID: UUID) -> Bool { connected }
        func listen(_ tabID: UUID, _ handler: ((CodexTranscriptEvent) -> Void)?) { self.handler = handler }
        func transcriptItems(threadID: String, tabID: UUID) async throws -> [[String: Any]] { reads += 1; return items }
    }

    private func codexItem(_ type: String, _ text: String) -> [String: Any] {
        type == "userMessage" ? ["type": type, "content": [["text": text]]] : ["type": type, "text": text]
    }

    /// Sends the thread's event to the transcript and waits for the read it starts.
    private func read(_ codex: FakeCodex, _ event: CodexTranscriptEvent = .turn(completed: false)) async throws {
        let reads = codex.reads
        codex.handler?(event)
        for _ in 0..<300 where codex.reads == reads { try await Task.sleep(nanoseconds: 10_000_000) }
    }

    /// The app-server lists the last 100 items. The sixth prompt displaces
    /// the first, and a long turn can push still more prompts out of view.
    func testCodexPromptIsAcknowledgedAsTheHistoryWindowSlides() async throws {
        let codex = FakeCodex()
        func item(_ i: Int, prompt: String? = nil) -> [String: Any] {
            var row = prompt.map { codexItem("userMessage", $0) } ?? ["type": "reasoning"]
            row["id"] = "item-\(i)"
            return row
        }
        codex.items = (0..<100).map { item($0, prompt: $0 % 20 == 0 ? "Continue" : nil) }
        let m = SessionTranscript(tabID: UUID(), provider: .codex, claudeFile: { nil }, codexThread: { "t" }, codex: codex)
        for _ in 0..<300 where !m.loaded { try await Task.sleep(for: .milliseconds(10)) }
        XCTAssertEqual(m.promptCount, 5)
        m.echo("Continue", queued: false)
        try await read(codex)
        XCTAssertEqual(m.blocks.last?.pending, .sent, "A previous identical prompt is not an acknowledgement")
        codex.items.removeFirst()
        codex.items.append(item(100, prompt: "Continue"))
        try await read(codex, .item(id: "item-100", type: "userMessage", completed: true))
        XCTAssertEqual(m.blocks.filter { $0.kind == .user }.count, 5)
        XCTAssertFalse(m.blocks.contains(where: \.isWaiting))
        codex.items.removeFirst(46)
        codex.items.append(contentsOf: (101...145).map { item($0) })
        codex.items.append(codexItem("agentMessage", "Partial reply"))
        try await read(codex, .turn(completed: true))
        m.pause()
        m.resume()
        try await read(codex)
        XCTAssertEqual(m.blocks.last?.text, "Partial reply")
        XCTAssertNil(m.takeUnsent(), "A confirmed prompt must never be put back in the composer")
    }

    func testCodexAcknowledgesImagePromptAfterAllPriorPromptsLeaveThePage() async throws {
        let file = try pngFile()
        defer { try? FileManager.default.removeItem(at: file.deletingLastPathComponent()) }
        let codex = FakeCodex()
        var previous = codexItem("userMessage", "Old prompt")
        previous["id"] = "old"
        codex.items = [previous]
        let m = SessionTranscript(tabID: UUID(), provider: .codex, claudeFile: { nil }, codexThread: { "t" }, codex: codex)
        for _ in 0..<300 where !m.loaded { try await Task.sleep(for: .milliseconds(10)) }
        let prompt = "Explain \"\(file.path)\""
        m.echo(prompt, queued: false)
        XCTAssertEqual(m.blocks.last?.text, "Explain")
        var next = codexItem("userMessage", prompt)
        next["id"] = "new"
        codex.items = [next, codexItem("agentMessage", "Partial reply")]
        try await read(codex, .turn(completed: true))
        XCTAssertEqual(m.blocks.map(\.text), [prompt, "Partial reply"])
        XCTAssertNil(m.takeUnsent())
    }

    func testCodexPageTurnAcknowledgesOnlyThePromptsThatArrived() async throws {
        let codex = FakeCodex()
        func prompt(_ id: String) -> [String: Any] {
            var item = codexItem("userMessage", "Again")
            item["id"] = id
            return item
        }
        codex.items = [prompt("a"), prompt("b"), prompt("c")]
        let m = SessionTranscript(tabID: UUID(), provider: .codex, claudeFile: { nil }, codexThread: { "t" }, codex: codex)
        for _ in 0..<300 where !m.loaded { try await Task.sleep(for: .milliseconds(10)) }
        m.echo("Again", queued: false)
        m.echo("Later", queued: true)
        codex.items = [prompt("c"), prompt("d")]
        try await read(codex)
        try await read(codex)
        XCTAssertEqual(m.blocks.map(\.text), ["Again", "Again", "Later"])
        XCTAssertEqual(m.blocks.filter(\.isWaiting).map(\.text), ["Later"])
        XCTAssertEqual(m.blocks.last?.pending, .queuing)
    }

    func testCodexChildRemainsWithTheOriginalPromptWithoutAddingMessages() async throws {
        let codex = FakeCodex()
        codex.items = [
            codexItem("userMessage", "Check the project"),
            ["type": "subAgentActivity", "agentThreadId": "worker", "kind": "started"],
            ["type": "collabAgentToolCall", "receiverThreadIds": ["worker", "reviewer"]],
            codexItem("agentMessage", "Checking"),
            codexItem("userMessage", "Continue"),
            ["type": "subAgentActivity", "agentThreadId": "worker", "kind": "completed"]
        ]
        let m = SessionTranscript(tabID: UUID(), provider: .codex, claudeFile: { nil }, codexThread: { "t" }, codex: codex)
        for _ in 0..<300 where !m.loaded { try await Task.sleep(nanoseconds: 10_000_000) }
        XCTAssertEqual(m.blocks.map(\.text), ["Check the project", "Checking", "Continue"])
        XCTAssertEqual(m.blocks.map(\.agentIDs), [["worker", "reviewer"], [], []])
    }

    func testCodexRefreshKeepsManagementCardsAndPendingDrafts() async throws {
        let codex = FakeCodex()
        let m = SessionTranscript(tabID: UUID(), provider: .codex, claudeFile: { nil }, codexThread: { "t" }, codex: codex)
        for _ in 0..<300 where !m.loaded { try await Task.sleep(nanoseconds: 10_000_000) }
        var overview = AgentConfig.Overview(title: "Skills", summary: "Local", rows: [], command: "/skills", kind: "skills")
        let id = m.show(overview)
        let settled = m.version
        try await read(codex)
        XCTAssertEqual(m.version, settled)
        XCTAssertEqual(m.blocks.first?.info, overview)
        m.echo("Review", queued: false)
        m.note("Settings updated")
        let another = m.show(overview)
        try await read(codex)
        XCTAssertEqual(m.blocks.map(\.kind), [.info, .user, .note, .info])
        XCTAssertTrue(m.blocks.contains(where: \.isWaiting))
        overview.summary = "Updated"
        m.update(info: id, with: overview)
        codex.items = [codexItem("userMessage", "Review"), codexItem("agentMessage", "Done")]
        try await read(codex, .turn(completed: true))
        XCTAssertEqual(m.blocks.map(\.kind), [.info, .user, .note, .info, .assistant])
        XCTAssertEqual(m.blocks.map(\.id), [0, 1, 2, 3, 4])
        XCTAssertEqual(m.blocks.first?.info?.summary, "Updated")
        XCTAssertEqual(m.blocks.last(where: { $0.kind == .info })?.id, another)
        XCTAssertFalse(m.blocks.contains(where: \.isWaiting))
    }

    /// A stopped Codex session shows its last conversation, and a prompt sent into it stays in
    /// view until the thread lists it: the earlier prompts in the first read aren't it.
    func testAStoppedCodexSessionShowsItsConversationAndKeepsTheNewPrompt() async throws {
        let codex = FakeCodex()
        codex.connected = false
        codex.items = [codexItem("userMessage", "one"), codexItem("agentMessage", "1"), codexItem("userMessage", "two"), codexItem("agentMessage", "2")]
        let m = SessionTranscript(tabID: UUID(), provider: .codex, claudeFile: { nil }, codexThread: { "t" }, codex: codex)
        m.echo("three", queued: false)
        for _ in 0..<300 where m.blocks.count < 5 { try await Task.sleep(nanoseconds: 10_000_000) }
        XCTAssertEqual(m.blocks.map(\.text), ["one", "1", "two", "2", "three"])
        XCTAssertNotNil(m.blocks.last?.pending)

        codex.connected = true
        codex.items.append(codexItem("userMessage", "three"))
        try await read(codex)
        for _ in 0..<300 where m.blocks.last?.pending != nil { try await Task.sleep(nanoseconds: 10_000_000) }
        XCTAssertEqual(m.blocks.map(\.text), ["one", "1", "two", "2", "three"])
    }

    /// The first read of a thread can already list the prompt just sent.
    func testAPromptInTheFirstCodexReadShowsOnce() async throws {
        let codex = FakeCodex()
        codex.items = [codexItem("userMessage", "one"), codexItem("agentMessage", "1"), codexItem("userMessage", "two")]
        let m = SessionTranscript(tabID: UUID(), provider: .codex, claudeFile: { nil }, codexThread: { "t" }, codex: codex)
        m.echo("two", queued: false)
        for _ in 0..<300 where m.blocks.count < 3 { try await Task.sleep(nanoseconds: 10_000_000) }
        XCTAssertEqual(m.blocks.map(\.text), ["one", "1", "two"])
    }

    /// A Codex read rebuilds every block from the thread's items, and a rebuilt block starts at
    /// revision 0. A block that had changed once kept its higher revision, so the rebuilt copy
    /// never compared equal to it again: every later read re-encoded the block and the page
    /// redrew it. Only the blocks whose items changed move now.
    func testACodexReadRedrawsOnlyTheBlocksWhoseItemsChanged() async throws {
        let codex = FakeCodex()
        var command: [String: Any] = ["type": "commandExecution", "id": "c1", "command": "swift test", "status": "inProgress"]
        codex.items = [codexItem("userMessage", "run the tests"), command]
        let m = SessionTranscript(tabID: UUID(), provider: .codex, claudeFile: { nil }, codexThread: { "t" }, codex: codex)
        for _ in 0..<300 where m.blocks.count < 2 { try await Task.sleep(nanoseconds: 10_000_000) }
        XCTAssertEqual(m.blocks.map(\.rev), [0, 0])

        // The command finishes: its block changes, once.
        command["status"] = "completed"
        command["exitCode"] = 0
        command["aggregatedOutput"] = "All tests passed"
        codex.items[1] = command
        try await read(codex, .item(id: "c1", type: "commandExecution", completed: true))
        XCTAssertEqual(m.blocks[1].tools.first?.result, "Done")
        XCTAssertEqual(m.blocks.map(\.rev), [0, 1])

        // Reads that bring nothing new change nothing.
        let settled = m.version
        for _ in 0..<3 { try await read(codex) }
        XCTAssertEqual(m.blocks.map(\.rev), [0, 1])
        XCTAssertEqual(m.version, settled)
        XCTAssertNil(m.delta(since: settled), "the page has nothing to redraw")

        // A new item is still picked up, and only it is sent.
        codex.items.append(codexItem("agentMessage", "All green."))
        try await read(codex, .turn(completed: true))
        XCTAssertEqual(m.blocks.map(\.rev), [0, 1, 0])
        let delta = try XCTUnwrap(m.delta(since: settled))
        XCTAssertTrue(delta.contains("All green."))
        XCTAssertFalse(delta.contains("swift test"), "the finished command isn't sent again")
    }

    /// The reply Codex is writing is drawn from its deltas, then replaced by the thread's record
    /// of it once the item completes. A record that says what the deltas said leaves the block
    /// as it is, and so do the reads after it.
    func testAStreamedCodexReplyIsNotRedrawnOnceItsRecordLands() async throws {
        let codex = FakeCodex()
        codex.items = [codexItem("userMessage", "hi")]
        let m = SessionTranscript(tabID: UUID(), provider: .codex, claudeFile: { nil }, codexThread: { "t" }, codex: codex)
        for _ in 0..<300 where m.blocks.isEmpty { try await Task.sleep(nanoseconds: 10_000_000) }
        codex.handler?(.delta(item: "m1", text: "Hello"))
        codex.handler?(.delta(item: "m1", text: ", world"))
        XCTAssertEqual(m.blocks.map(\.text), ["hi", "Hello, world"])
        let streamed = m.blocks.map(\.rev)

        var reply = codexItem("agentMessage", "Hello, world")
        reply["id"] = "m1"
        codex.items.append(reply)
        let settled = m.version
        try await read(codex, .item(id: "m1", type: "agentMessage", completed: true))
        for _ in 0..<3 { try await read(codex) }
        XCTAssertEqual(m.blocks.map(\.text), ["hi", "Hello, world"])
        XCTAssertEqual(m.blocks.map(\.rev), streamed)
        XCTAssertEqual(m.version, settled)
    }

    /// A Codex read rebuilds the list and moves the echoes it keeps to new places: thumbnails
    /// still being made follow their echo there, not the item that took its old place.
    func testCodexEchoThumbnailsFollowTheEchoWhenTheListIsRebuilt() async throws {
        let file = try pngFile()
        let codex = FakeCodex()
        codex.items = [codexItem("userMessage", "hi"), codexItem("agentMessage", "hello")]
        let m = SessionTranscript(tabID: UUID(), provider: .codex, claudeFile: { nil }, codexThread: { "t" }, codex: codex)
        for _ in 0..<300 where m.blocks.count < 2 { try await Task.sleep(nanoseconds: 10_000_000) }
        m.echo("plain", queued: false)
        m.echo("look \"\(file.path)\"", queued: true)
        // The thread takes the first echo and replies before the thumbnail is made.
        codex.items += [codexItem("userMessage", "plain"), codexItem("agentMessage", "ok")]
        codex.handler?(.turn(completed: false))
        await m.thumbnailWork?.value
        for _ in 0..<300 where m.blocks.count < 5 { try await Task.sleep(nanoseconds: 10_000_000) }
        XCTAssertEqual(m.blocks.map(\.text), ["hi", "hello", "plain", "ok", "look"])
        XCTAssertEqual(m.blocks[4].images.count, 1)
        XCTAssertEqual(m.blocks[..<4].map(\.images.count), [0, 0, 0, 0])
    }

    func testCompactionSummaryFoldsInsteadOfBeingAPrompt() {
        let m = model()
        m.ingest([
            object(#"{"type":"user","timestamp":"2026-11-04T10:00:00.000Z","message":{"role":"user","content":"start"}}"#),
            object(#"{"type":"system","subtype":"compact_boundary","timestamp":"2026-11-04T10:30:00.000Z"}"#),
            object(#"{"type":"user","isCompactSummary":true,"isVisibleInTranscriptOnly":true,"timestamp":"2026-11-04T10:30:01.000Z","message":{"role":"user","content":"This session is being continued from a previous conversation.\n\nSummary:\n1. Primary Request"}}"#),
        ])
        XCTAssertEqual(m.blocks.map(\.kind), [.user, .note, .summary])
        XCTAssertEqual(m.promptCount, 1)
        XCTAssertTrue(m.blocks[2].text.hasPrefix("This session is being continued"))
    }

    func testHandOverKeepsTurnsAndWritesTheHandoff() {
        let m = SessionTranscript(tab: TabItem(name: "t"), provider: .claude, claudeFile: { nil }, codexThread: { nil })
        m.ingest([
            object(#"{"type":"user","timestamp":"2026-11-04T10:00:00.000Z","message":{"role":"user","content":"fix the build"}}"#),
            object(#"{"type":"assistant","timestamp":"2026-11-04T10:00:03.000Z","message":{"id":"m1","model":"claude-opus-5-5","usage":{"output_tokens":4},"content":[{"type":"text","text":"Done, see a.swift."},{"type":"tool_use","id":"t1","name":"Edit","input":{"file_path":"/tmp/a.swift","old_string":"x","new_string":"y"}}]}}"#),
        ])
        let doc = m.handoff(from: "Claude Code")
        XCTAssertTrue(doc.contains("**User:** fix the build"))
        XCTAssertTrue(doc.contains("**Claude Code:** Done, see a.swift."))
        XCTAssertTrue(doc.contains("- /tmp/a.swift"))
        XCTAssertTrue(doc.contains("Edit a.swift"))
        m.switchTo(.codex)
        XCTAssertEqual(m.blocks.map(\.kind), [.user, .assistant, .tools, .note])
        XCTAssertEqual(m.blocks.last?.text, "Continued with Codex, handed the conversation so far")
        XCTAssertTrue(m.loaded)
    }

    func testHandoffBackCoversOnlyTheTurnsSinceTheSwitch() {
        let m = SessionTranscript(tab: TabItem(name: "t"), provider: .claude, claudeFile: { nil }, codexThread: { nil })
        m.ingest([object(#"{"type":"user","timestamp":"2026-11-04T10:00:00.000Z","message":{"role":"user","content":"fix the build"}}"#)])
        m.switchTo(.codex)
        XCTAssertFalse(m.hasTurnsSinceSwitch)
        m.codexDelta(item: "m1", text: "Looking at the build.")
        XCTAssertTrue(m.hasTurnsSinceSwitch)
        let back = m.handoff(from: "Codex", recent: true)
        XCTAssertTrue(back.contains("**Codex:** Looking at the build."))
        XCTAssertFalse(back.contains("fix the build"))
        XCTAssertTrue(back.contains("since your last turn"))
        XCTAssertTrue(m.handoff(from: "Codex").contains("fix the build"))
    }

    func testTheLastRequestSkipsHandoffPromptsSoTheyDontNest() {
        let m = SessionTranscript(tab: TabItem(name: "t"), provider: .claude, claudeFile: { nil }, codexThread: { nil })
        m.ingest([
            object(#"{"type":"user","timestamp":"2026-11-04T10:00:00.000Z","message":{"role":"user","content":"fix the build"}}"#),
            object(#"{"type":"user","timestamp":"2026-11-04T10:01:00.000Z","message":{"role":"user","content":"Continue my work from a conversation with Codex in this folder. Read /tmp/h.md first. Then carry on from the last request: fix the build"}}"#),
        ])
        XCTAssertEqual(m.lastRequest, "fix the build")
        XCTAssertTrue(SessionTranscript.isHandoffPrompt("I continued this work with Claude Code in this folder since your last turn."))
        XCTAssertFalse(SessionTranscript.isHandoffPrompt("Continue the build fix"))
    }

    func testCodexDeltasStreamIntoOneReply() {
        let m = SessionTranscript(tab: TabItem(name: "t"), provider: .codex, claudeFile: { nil }, codexThread: { nil })
        m.codexDelta(item: "m1", text: "Hello")
        m.codexDelta(item: "m1", text: ", world")
        XCTAssertEqual(m.blocks.map(\.kind), [.assistant])
        XCTAssertEqual(m.blocks.last?.text, "Hello, world")
        m.codexDelta(item: "m2", text: "Next")
        XCTAssertEqual(m.blocks.count, 2)
        XCTAssertEqual(m.blocks.map(\.id), [0, 1])
    }

    func testPromptsTheAgentNeverTookComeBackToTheBox() {
        let m = SessionTranscript(tab: TabItem(name: "t"), provider: .codex, claudeFile: { nil }, codexThread: { nil })
        XCTAssertNil(m.takeUnsent())
        m.echo("Reply with just the word pong.", queued: false)
        XCTAssertEqual(m.blocks.last?.pending, .sent)
        XCTAssertEqual(m.takeUnsent(), "Reply with just the word pong.")
        XCTAssertEqual(m.blocks.last?.pending, .removed)
        XCTAssertNil(m.takeUnsent())
    }

    func testUpArrowHistoryComesFromTheConversationToo() {
        let m = model()
        m.ingest([
            object(#"{"type":"user","timestamp":"2026-11-04T10:00:00.000Z","message":{"role":"user","content":"fix the build"}}"#),
            object(#"{"type":"user","timestamp":"2026-11-04T10:01:00.000Z","message":{"role":"user","content":"now the tests"}}"#),
        ])
        XCTAssertEqual(m.history, ["fix the build", "now the tests"])
        m.remember("/model opus")
        m.remember("now the tests")
        XCTAssertEqual(m.history, ["fix the build", "now the tests", "/model opus"])
        // A message sent after the command is the newest: ↑ brings it back first.
        m.ingest([object(#"{"type":"user","timestamp":"2026-11-04T10:02:00.000Z","message":{"role":"user","content":"ship it"}}"#)])
        XCTAssertEqual(m.history, ["fix the build", "now the tests", "/model opus", "ship it"])
        // What a chip sent is taken back out.
        m.remember("/effort high")
        m.forget("/effort high")
        XCTAssertEqual(m.history.last, "ship it")
    }

    func testARefusedRestartAsksOmuxToRestartOnlyWhenItJustHappened() {
        // A conversation file that exists: its first read is the history, and lands later.
        let file = FileManager.default.temporaryDirectory.appendingPathComponent("restart-\(UUID().uuidString).jsonl")
        FileManager.default.createFile(atPath: file.path, contents: Data())
        defer { try? FileManager.default.removeItem(at: file) }
        let m = SessionTranscript(tab: TabItem(name: "t"), provider: .claude, claudeFile: { file }, codexThread: { nil })
        XCTAssertFalse(m.loaded)
        let command = object(#"{"type":"user","timestamp":"2026-11-06T19:45:38.743Z","message":{"role":"user","content":"<command-name>/restart</command-name>\n            <command-message>restart</command-message>\n            <command-args></command-args>"}}"#)
        let refusal = object(#"{"type":"system","subtype":"local_command","timestamp":"2026-11-06T19:45:38.744Z","content":"<local-command-stdout>Can't restart while Remote Control is connected. To use the installed version, exit and start Claude Code again, then run /resume.</local-command-stdout>"}"#)
        // Read back from the file at load: history, nothing to do.
        m.ingest([command, refusal])
        XCTAssertEqual(m.restartAsked, 0)
        // The same refusal arriving live: omux restarts.
        m.ingest([command, refusal])
        XCTAssertEqual(m.restartAsked, 1)
        XCTAssertTrue(m.blocks.last?.text.contains("omux restarted it") == true)
    }

    func testRemoteControlStatusReplacesTheCommandNote() {
        let m = model()
        m.ingest([
            object(#"{"type":"user","timestamp":"2026-11-06T06:09:00.000Z","message":{"role":"user","content":"<command-message>remote-control</command-message>\n<command-name>/remote-control</command-name>"}}"#),
            object(#"{"type":"system","subtype":"bridge_status","timestamp":"2026-11-06T06:09:09.914Z","content":"/remote-control is active · Continue here, on your phone, or at https://claude.ai/code/session_1","url":"https://claude.ai/code/session_1"}"#),
        ])
        XCTAssertEqual(m.blocks.map(\.kind), [.note])
        XCTAssertEqual(m.blocks.last?.text, "/remote-control is active · Continue here, on your phone, or at https://claude.ai/code/session_1")
        // Without the command, the status still shows, once.
        let n = model()
        let status = object(#"{"type":"system","subtype":"bridge_status","timestamp":"2026-11-06T06:09:09.914Z","content":"/remote-control is active · at https://claude.ai/code/session_1"}"#)
        n.ingest([status, status])
        XCTAssertEqual(n.blocks.count, 1)
    }

    func testInjectedRecordsBecomeNotesOrVanish() {
        let m = model()
        m.ingest([
            object(#"{"type":"user","message":{"role":"user","content":"<task-notification><task-id>x</task-id><summary>Agent finished</summary></task-notification>"}}"#),
            object(#"{"type":"user","message":{"role":"user","content":"<local-command-stdout>ok</local-command-stdout>"}}"#),
            object(#"{"type":"user","message":{"role":"user","content":"<command-name>/clear</command-name><command-message>clear</command-message>"}}"#),
            object(#"{"type":"user","isMeta":true,"message":{"role":"user","content":"reminder"}}"#),
            object(#"{"type":"user","message":{"role":"user","content":[{"type":"text","text":"<system-reminder>ignore</system-reminder>real prompt"}]}}"#),
            object(#"{"type":"system","subtype":"compact_boundary"}"#),
        ])
        XCTAssertEqual(m.blocks.map(\.kind), [.note, .note, .user, .note])
        XCTAssertEqual(m.blocks[0].text, "Agent finished")
        XCTAssertEqual(m.blocks[1].text, "Conversation cleared")
        XCTAssertEqual(m.blocks[2].text, "real prompt")
        XCTAssertEqual(m.blocks[3].text, "Context compacted")
    }

    func testEditsCarryTheirDiffAndQuestionsTheirOptions() {
        let m = model()
        m.ingest([
            object(#"{"type":"assistant","message":{"id":"m","content":[{"type":"tool_use","id":"e","name":"Edit","input":{"file_path":"/tmp/b.ts","old_string":"a","new_string":"b"}},{"type":"tool_use","id":"q","name":"AskUserQuestion","input":{"questions":[{"question":"Which?","options":[{"label":"A"},{"label":"B"}],"multiSelect":false}]}}]}}"#),
        ])
        let rows = m.blocks[0].tools
        XCTAssertEqual(rows[0].old, "a"); XCTAssertEqual(rows[0].new, "b")
        XCTAssertEqual(rows[1].questions.first?.options, ["A", "B"])
        XCTAssertEqual(m.pendingTool?.id, "q")
    }

    func testSyntheticMessagesAreNotesAndCountNothing() {
        let m = model()
        m.ingest([
            object(#"{"type":"assistant","message":{"id":"s1","model":"<synthetic>","usage":{"input_tokens":0,"output_tokens":0},"content":[{"type":"text","text":"No response requested."}]}}"#),
            object(#"{"type":"assistant","message":{"id":"m1","model":"claude-opus-5-5","usage":{"input_tokens":5,"output_tokens":7},"content":[{"type":"text","text":"Hello."}]}}"#),
        ])
        XCTAssertEqual(m.blocks.map(\.kind), [.note, .assistant])
        XCTAssertEqual(m.blocks[0].text, "No response requested.")
        XCTAssertEqual(m.lastModel, "claude-opus-5-5")
        XCTAssertEqual(m.totalOut, 7)
    }

    func testSlashCommandsReadAsWhatTheyDid() {
        let m = model()
        m.ingest([
            object(#"{"type":"user","message":{"role":"user","content":"<command-name>/effort</command-name><command-message>effort</command-message><command-args>max</command-args>"}}"#),
            object(#"{"type":"user","message":{"role":"user","content":"<local-command-stdout>Set effort level to max (this session only): deepest reasoning</local-command-stdout>"}}"#),
            object(#"{"type":"user","message":{"role":"user","content":"<command-name>/model</command-name><command-args>claude-fable-5-1</command-args>"}}"#),
            object(#"{"type":"user","message":{"role":"user","content":"<command-name>/cost</command-name><command-args></command-args>"}}"#),
            object(#"{"type":"user","message":{"role":"user","content":"<local-command-stdout>Total cost: `$0.42`</local-command-stdout>"}}"#),
        ])
        XCTAssertEqual(m.blocks.map(\.text), ["Effort changed to max", "Model changed to claude-fable-5-1", "Total cost: $0.42"])
    }

    func testRevisionsMoveOnlyForBlocksThatChanged() {
        let m = model()
        m.ingest([
            object(#"{"type":"user","message":{"role":"user","content":"go"}}"#),
            object(#"{"type":"assistant","message":{"id":"m","content":[{"type":"tool_use","id":"t1","name":"Bash","input":{"command":"ls"}}]}}"#),
        ])
        XCTAssertEqual(m.blocks.map(\.rev), [0, 0])
        let before = m.version
        m.ingest([object(#"{"type":"user","message":{"role":"user","content":[{"type":"tool_result","tool_use_id":"t1","content":"a.txt"}]}}"#)])
        XCTAssertEqual(m.blocks.map(\.rev), [0, 1])
        XCTAssertEqual(m.blocks[1].tools[0].result, "a.txt")
        XCTAssertGreaterThan(m.version, before)
        XCTAssertNil(m.pendingTool)
        // A page at `before` gets just the block that changed; a page with nothing gets everything.
        let delta = m.delta(since: before)!
        XCTAssertTrue(delta.hasPrefix("{\"full\":false,\"total\":2,"))
        XCTAssertTrue(delta.contains("\"rev\":1"))
        XCTAssertFalse(delta.contains("\"kind\":\"user\""))
        XCTAssertTrue(m.delta(since: -1)!.hasPrefix("{\"full\":true,\"total\":2,"))
        XCTAssertNil(m.delta(since: m.version))
    }

    func testOldHeavyContentIsTrimmedUnderTheCap() {
        let m = model()
        // 60 KB tool outputs, three hundred of them: well past the 8 MB ceiling.
        let big = String(repeating: "x", count: 60_000)
        var records: [[String: Any]] = [object(#"{"type":"user","message":{"role":"user","content":"go"}}"#)]
        for i in 0..<300 {
            records.append(object(#"{"type":"assistant","message":{"id":"m\#(i)","content":[{"type":"tool_use","id":"t\#(i)","name":"Bash","input":{"command":"run \#(i)"}}]}}"#))
            records.append(object("{\"type\":\"user\",\"message\":{\"role\":\"user\",\"content\":[{\"type\":\"tool_result\",\"tool_use_id\":\"t\(i)\",\"content\":\"line one\\n\(big)\"}]}}"))
        }
        m.ingest(records)
        let rows = m.blocks.flatMap(\.tools)
        XCTAssertEqual(rows.count, 300)
        XCTAssertTrue(rows.first!.trimmed, "the oldest row loses its output")
        XCTAssertNil(rows.first!.output)
        XCTAssertEqual(rows.first!.result, "line one", "its first line stays")
        XCTAssertFalse(rows.last!.trimmed, "the newest keeps its output")
        XCTAssertNotNil(rows.last!.output)
        let kept = m.delta(since: -1)!.utf8.count
        XCTAssertLessThan(kept, 9 << 20, "the whole conversation stays under the ceiling")
    }

    func testDialogCommandsAreToldApart() {
        XCTAssertTrue(TranscriptPanel.opensDialog("/mcp", provider: .claude))
        XCTAssertTrue(TranscriptPanel.opensDialog("/model", provider: .claude))
        XCTAssertFalse(TranscriptPanel.opensDialog("/model opus", provider: .claude))
        XCTAssertFalse(TranscriptPanel.opensDialog("/compact", provider: .claude))
        XCTAssertFalse(TranscriptPanel.opensDialog("/my-skill", provider: .claude))
        XCTAssertTrue(TranscriptPanel.opensDialog("/anything", provider: .codex))
    }
}
