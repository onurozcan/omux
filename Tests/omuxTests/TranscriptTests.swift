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

    /// A record as Claude Code writes it, naming the one it follows ("null" for the first).
    private func placed(_ id: String, after parent: String, _ body: String) -> [String: Any] {
        object(#"{"uuid":"\#(id)","parentUuid":\#(parent == "null" ? parent : "\"\(parent)\""),"timestamp":"2026-11-04T10:00:00.000Z",\#(body)}"#)
    }

    private func prompt(_ id: String, after parent: String, _ text: String) -> [String: Any] {
        placed(id, after: parent, #""type":"user","message":{"role":"user","content":"\#(text)"}"#)
    }

    private func reply(_ id: String, after parent: String, _ text: String) -> [String: Any] {
        placed(id, after: parent, #""type":"assistant","message":{"id":"m-\#(id)","role":"assistant","content":[{"type":"text","text":"\#(text)"}]}"#)
    }

    /// After Esc before the first word, Claude Code takes the prompt back into its box and the next
    /// one follows the same record: the abandoned one stayed in the chat as if it had been sent.
    func testAPromptTakenBackLeavesTheChatWithTheNextOne() {
        let m = SessionTranscript(tab: TabItem(name: "t"), provider: .claude, claudeFile: { nil }, codexThread: { nil })
        m.ingest([prompt("p1", after: "null", "one"), reply("r1", after: "p1", "answer"), prompt("p2", after: "r1", "two")])
        m.echo("three", queued: false)
        XCTAssertEqual(m.blocks.map(\.text), ["one", "answer", "two", "three"])
        let revision = m.blocks[2].rev
        m.ingest([prompt("p3", after: "r1", "three")])
        XCTAssertEqual(m.blocks.map(\.text), ["one", "answer", "three"])
        XCTAssertNil(m.blocks[2].pending)
        XCTAssertEqual(m.promptCount, 2)
        XCTAssertGreaterThan(m.blocks[2].rev, revision, "the page draws a known block again only when its revision went up")
        m.ingest([reply("r3", after: "p3", "answer three")])
        XCTAssertGreaterThan(m.blocks[3].rev, 0, "it stands where the abandoned prompt's block stood")
    }

    /// /rewind goes back to an earlier message: every turn after it leaves.
    func testRewindTakesOutTheTurnsBehindIt() {
        let m = SessionTranscript(tab: TabItem(name: "t"), provider: .claude, claudeFile: { nil }, codexThread: { nil })
        m.ingest([prompt("p1", after: "null", "one"), reply("r1", after: "p1", "answer one"),
                  prompt("p2", after: "r1", "two"), reply("r2", after: "p2", "answer two"),
                  prompt("p3", after: "r2", "three"), reply("r3", after: "p3", "answer three"),
                  prompt("p4", after: "r1", "four"), reply("r4", after: "p4", "answer four")])
        XCTAssertEqual(m.blocks.map(\.text), ["one", "answer one", "four", "answer four"])
        XCTAssertEqual(m.promptCount, 2)
    }

    /// The first message of a conversation follows nothing, and so does the next one when it was
    /// taken back; one that was answered stays.
    func testTheFirstPromptTakenBackLeavesToo() {
        let m = SessionTranscript(tab: TabItem(name: "t"), provider: .claude, claudeFile: { nil }, codexThread: { nil })
        m.ingest([prompt("p1", after: "null", "one"), prompt("p2", after: "null", "two")])
        XCTAssertEqual(m.blocks.map(\.text), ["two"])
        let answered = SessionTranscript(tab: TabItem(name: "t"), provider: .claude, claudeFile: { nil }, codexThread: { nil })
        answered.ingest([prompt("p1", after: "null", "one"), reply("r1", after: "p1", "answer"), prompt("p2", after: "null", "two")])
        XCTAssertEqual(answered.blocks.map(\.text), ["one", "answer", "two"])
    }

    /// What only looks like a prompt left behind stays in the chat.
    func testPromptsStayUnlessTheRecordsShowTheyWereLeft() {
        let one = prompt("p1", after: "null", "one"), answer = reply("r1", after: "p1", "answer")
        func tool(_ id: String, after parent: String, call: String) -> [String: Any] {
            placed(id, after: parent, #""type":"assistant","message":{"id":"m-\#(id)","role":"assistant","content":[{"type":"tool_use","id":"\#(call)","name":"Read","input":{"file_path":"/a"}}]}"#)
        }
        func result(_ id: String, after parent: String, call: String) -> [String: Any] {
            placed(id, after: parent, #""type":"user","message":{"role":"user","content":[{"type":"tool_result","tool_use_id":"\#(call)","content":"x"}]}"#)
        }
        let cases: [(String, [[String: Any]])] = [
            ("parallel tool calls", [one, tool("a1", after: "p1", call: "x"), tool("a2", after: "a1", call: "y"), result("rx", after: "a1", call: "x"),
                                     result("ry", after: "a2", call: "y"), reply("a3", after: "ry", "answer"), prompt("p2", after: "a3", "two")]),
            ("queued behind the turn", [one, answer, object(#"{"type":"queue-operation","operation":"enqueue","timestamp":"2026-11-04T10:00:00.000Z","content":"two"}"#),
                                        placed("t1", after: "r1", #""type":"system","subtype":"turn_duration","durationMs":1"#),
                                        object(#"{"type":"queue-operation","operation":"dequeue"}"#), prompt("p2", after: "t1", "two")]),
            ("compaction", [one, answer, placed("b", after: "null", #""type":"system","subtype":"compact_boundary","logicalParentUuid":"r1""#),
                            placed("s", after: "b", #""type":"user","isCompactSummary":true,"message":{"role":"user","content":"What happened"}"#), prompt("p2", after: "s", "two")]),
            ("a subagent's records", [one, placed("s1", after: "null", #""type":"user","isSidechain":true,"message":{"role":"user","content":"Look"}"#), answer, prompt("p2", after: "r1", "two")]),
            ("a record that isn't in the file", [one, answer, prompt("p2", after: "gone", "two")]),
            ("records without a place", [one, answer, object(#"{"type":"user","uuid":"p2","message":{"role":"user","content":"two"}}"#)]),
        ]
        for (name, records) in cases {
            let m = SessionTranscript(tab: TabItem(name: "t"), provider: .claude, claudeFile: { nil }, codexThread: { nil })
            m.ingest(records)
            XCTAssertTrue(m.blocks.contains { $0.kind == .user && $0.text == "one" }, name)
            XCTAssertEqual(m.blocks.last?.text, "two", name)
        }
    }

    /// "Claude Code hasn't confirmed your message" stayed under the reply to that message.
    func testTheConversationKnowsWhichMessagesArrived() {
        func record(_ text: String, _ time: Date) -> [String: Any] {
            object(#"{"type":"user","timestamp":"\#(ISO8601DateFormatter().string(from: time))","message":{"role":"user","content":"\#(text)"}}"#)
        }
        let m = SessionTranscript(tab: TabItem(name: "t"), provider: .claude, claudeFile: { nil }, codexThread: { nil })
        let typed = Date()
        XCTAssertFalse(m.hasTaken("go on", typed: typed))
        m.ingest([record("go on", typed.addingTimeInterval(-900))])
        XCTAssertFalse(m.hasTaken("go on", typed: typed), "the same words long before")
        m.echo("go on", queued: false)
        XCTAssertFalse(m.hasTaken("go on", typed: typed), "on its way")
        m.ingest([record("go on", typed.addingTimeInterval(2))])
        XCTAssertTrue(m.hasTaken("go on", typed: typed))
        // The same words again, and these don't arrive.
        m.echo("go on", queued: true)
        XCTAssertFalse(m.hasTaken("go on", typed: typed.addingTimeInterval(20)))
        m.ingest([object(#"{"type":"queue-operation","operation":"enqueue","timestamp":"2026-11-13T19:46:54.110Z","content":"go on"}"#)])
        XCTAssertTrue(m.hasTaken("go on", typed: typed.addingTimeInterval(20)), "in Claude Code's own queue")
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

    /// Written again it is the whole of it, not the first one with the paths of its pictures.
    func testPromptsTakenTogetherAreReusedTogether() throws {
        let file = try pngFile(), m = claude()
        defer { try? FileManager.default.removeItem(at: file.deletingLastPathComponent()) }
        let first = "look \"\(file.path)\""
        m.echo(first, queued: true); m.echo("two", queued: true)
        XCTAssertEqual(m.sentText(m.blocks[0].id), first)
        m.ingest([queue("enqueue", first), queue("enqueue", "two"), queue("popAll", first), queue("popAll", "two"), prompt(first + "\ntwo")])
        XCTAssertEqual(m.blocks.map(\.pending), [nil, .removed])
        XCTAssertTrue(m.blocks[0].text.hasSuffix("two"))
        XCTAssertEqual(m.sentText(0), m.blocks[0].text)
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

    /// A command it left running ends ten minutes after the turn: it didn't work on it that long.
    func testTheRestUntilACommandWakesTheAgentIsNotWork() {
        let m = model()
        m.ingest([
            object(#"{"type":"user","timestamp":"2026-11-04T10:00:00.000Z","message":{"role":"user","content":"start it"}}"#),
            object(#"{"type":"assistant","timestamp":"2026-11-04T10:00:05.000Z","message":{"id":"m1","content":[{"type":"text","text":"Started."}]}}"#),
            object(#"{"type":"user","timestamp":"2026-11-04T10:10:05.000Z","message":{"role":"user","content":"<task-notification>\n<task-id>b1</task-id>\n<summary>Background command completed (exit code 0)</summary>\n</task-notification>"}}"#),
            object(#"{"type":"assistant","timestamp":"2026-11-04T10:10:09.000Z","message":{"id":"m2","content":[{"type":"text","text":"It ended."}]}}"#),
        ])
        XCTAssertEqual(m.worked, "9s")
        m.ingest([object(#"{"type":"user","timestamp":"2026-11-04T10:20:00.000Z","message":{"role":"user","content":"thanks"}}"#)])
        XCTAssertEqual(m.blocks.filter { $0.kind == .note }.map(\.text), ["Background command completed (exit code 0)", "Worked for 9s"])
        XCTAssertNil(m.worked)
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
        var local = true
        func isLocal(_ tabID: UUID) -> Bool { local }
        func listen(_ tabID: UUID, _ handler: ((CodexTranscriptEvent) -> Void)?) { self.handler = handler }
        /// The older pages asked for, by where they end.
        var olderPages: [Int] = []
        /// What happens between the server's look at the thread and its answer.
        var meanwhile: (() -> Void)?
        func transcriptPage(threadID: String, tabID: UUID, before older: String?) async throws -> CodexPage {
            if older == nil { reads += 1 } else { olderPages.append(Int(older!)!) }
            let end = older.flatMap(Int.init) ?? items.count, start = max(0, end - 100)
            defer { let happens = meanwhile; meanwhile = nil; happens?() }
            return CodexPage(items: Array(items[start..<end]), older: start > 0 ? String(start) : nil)
        }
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
        XCTAssertEqual(m.takeUnsent(), [], "A confirmed prompt must never be put back in the composer")
    }

    /// The app-server gives 100 items at a time. The pages before the newest are read once, and a
    /// change sends the page of the chat only what changed.
    func testALongCodexThreadIsReadWholeAndItsOlderPagesOnce() async throws {
        func item(_ i: Int) -> [String: Any] {
            codexItem(i % 10 == 0 ? "userMessage" : "agentMessage", "Number \(i)").merging(["id": "item-\(i)"]) { $1 }
        }
        let codex = FakeCodex()
        codex.items = (0..<250).map(item)
        let m = SessionTranscript(tabID: UUID(), provider: .codex, claudeFile: { nil }, codexThread: { "t" }, codex: codex)
        for _ in 0..<300 where !m.loaded { try await Task.sleep(for: .milliseconds(10)) }
        XCTAssertEqual(m.blocks.map(\.text), (0..<250).map { "Number \($0)" })
        XCTAssertEqual(codex.olderPages, [150, 50])
        XCTAssertFalse(m.truncated)

        let version = m.version
        codex.items.append(item(250))
        try await read(codex, .item(id: "item-250", type: "userMessage", completed: true))
        XCTAssertEqual(m.blocks.count, 251)
        XCTAssertEqual(codex.olderPages.count, 2, "The rest is known")
        XCTAssertEqual(object(try XCTUnwrap(m.delta(since: version)))["blocks"].map { ($0 as? [Any])?.count }, 1)

        // More than a page came while another session was shown.
        m.pause()
        codex.items += (251..<400).map(item)
        m.resume()
        for _ in 0..<300 where m.blocks.count != 400 { try await Task.sleep(for: .milliseconds(10)) }
        XCTAssertEqual(m.blocks.map(\.text), (0..<400).map { "Number \($0)" })
        XCTAssertEqual(codex.olderPages, [150, 50, 300])

        // Taken back to an earlier point, and on from there.
        codex.items = Array(codex.items[..<220]) + [item(900)]
        try await read(codex)
        for _ in 0..<300 where m.blocks.count != 221 { try await Task.sleep(for: .milliseconds(10)) }
        XCTAssertEqual(m.blocks.suffix(2).map(\.text), ["Number 219", "Number 900"])
        XCTAssertEqual(m.blocks.first?.text, "Number 0")
    }

    /// On a slow line Codex can finish a message before all pages are here. The read that follows
    /// needs only the newest one: else nothing would show until Codex rests.
    func testCodexPagesStayKnownWhenAMessageEndsMeanwhile() async throws {
        let codex = FakeCodex()
        codex.items = (0..<250).map { codexItem("agentMessage", "Number \($0)").merging(["id": "item-\($0)"]) { $1 } }
        let m = SessionTranscript(tabID: UUID(), provider: .codex, claudeFile: { nil }, codexThread: { "t" }, codex: codex)
        codex.meanwhile = {
            codex.items.append(self.codexItem("agentMessage", "Number 250").merging(["id": "item-250"]) { $1 })
            codex.handler?(.delta(item: "item-250", text: "Number 250"))
            codex.handler?(.item(id: "item-250", type: "agentMessage", completed: true))
        }
        for _ in 0..<300 where !m.loaded { try await Task.sleep(for: .milliseconds(10)) }
        XCTAssertEqual(m.blocks.map(\.text), (0...250).map { "Number \($0)" })
        XCTAssertEqual([codex.reads, codex.olderPages.count], [2, 2])
    }

    /// About a thousand items are read. The page says that there is more before them, and what is
    /// shown keeps its place as the conversation goes on.
    func testAVeryLongCodexThreadSaysThatItsStartIsMissing() async throws {
        let codex = FakeCodex()
        codex.items = (0..<1234).map { codexItem("agentMessage", "Number \($0)").merging(["id": "item-\($0)"]) { $1 } }
        let m = SessionTranscript(tabID: UUID(), provider: .codex, claudeFile: { nil }, codexThread: { "t" }, codex: codex)
        for _ in 0..<300 where !m.loaded { try await Task.sleep(for: .milliseconds(10)) }
        XCTAssertEqual(m.blocks.map(\.text), (234..<1234).map { "Number \($0)" })
        XCTAssertTrue(m.truncated)
        codex.items.append(codexItem("agentMessage", "New").merging(["id": "new"]) { $1 })
        try await read(codex)
        XCTAssertEqual(m.blocks.map(\.text), (234..<1234).map { "Number \($0)" } + ["New"])
        XCTAssertTrue(m.truncated)
        XCTAssertEqual(codex.olderPages.count, 9)
    }

    /// Past what a chat may weigh its oldest steps lose their output, and a read doesn't bring it back.
    func testAHeavyCodexThreadStaysTrimmed() async throws {
        func command(_ i: Int) -> [String: Any] {
            ["type": "commandExecution", "id": "c\(i)", "status": "completed", "exitCode": 0, "command": "run \(i)", "aggregatedOutput": String(repeating: "\u{1}", count: 6000)]
        }
        let codex = FakeCodex()
        codex.items = (0..<300).map(command)
        let m = SessionTranscript(tabID: UUID(), provider: .codex, claudeFile: { nil }, codexThread: { "t" }, codex: codex)
        for _ in 0..<300 where !m.loaded { try await Task.sleep(for: .milliseconds(10)) }
        XCTAssertTrue(m.blocks[0].tools[0].trimmed)
        XCTAssertNotNil(m.blocks.last?.tools.last?.output)
        XCTAssertLessThan(m.memoryBytes, 8 << 20)
        let version = m.version
        codex.items.append(command(300))
        try await read(codex)
        for _ in 0..<2 { try await read(codex) }
        XCTAssertEqual(m.blocks.last?.tools.last?.id, "c300")
        XCTAssertTrue(m.blocks[0].tools[0].trimmed)
        XCTAssertEqual(object(try XCTUnwrap(m.delta(since: version)))["blocks"].map { ($0 as? [Any])?.count }, 1)
    }

    /// What a running command prints, the task list and the context, as the app-server says them.
    func testCodexShowsLiveOutputPlanAndContext() async throws {
        let codex = FakeCodex()
        codex.items = [["type": "userMessage", "id": "p", "turnId": "turn-1", "content": [["text": "Build it"]]]]
        let m = SessionTranscript(tabID: UUID(), provider: .codex, claudeFile: { nil }, codexThread: { "t" }, codex: codex)
        for _ in 0..<300 where !m.loaded { try await Task.sleep(for: .milliseconds(10)) }
        XCTAssertEqual(m.blocks.first?.turnID, "turn-1")
        func row() -> ToolRow? { m.blocks.first { $0.kind == .tools }?.tools.first }
        // The thread lists a command once it's over; its events say it runs.
        codex.handler?(.activity(["type": "commandExecution", "id": "c", "command": "/bin/zsh -lc make", "status": "inProgress"]))
        try await read(codex, .item(id: "c", type: "commandExecution", completed: false))
        for _ in 0..<100 where row() == nil { try await Task.sleep(for: .milliseconds(10)) }
        XCTAssertEqual(row()?.detail, "make")
        codex.handler?(.output(item: "c", text: "one\n"))
        codex.handler?(.output(item: "c", text: "two\n"))
        for _ in 0..<100 where row()?.output == nil { try await Task.sleep(for: .milliseconds(10)) }
        XCTAssertEqual(row()?.output, "one\ntwo\n")
        XCTAssertEqual(row()?.running, true)
        // A read of the thread, which doesn't have the output yet, keeps it.
        try await read(codex, .plan([Todo(text: "Compile", status: "in_progress")]))
        for _ in 0..<100 where m.blocks.last?.kind != .todos { try await Task.sleep(for: .milliseconds(10)) }
        XCTAssertEqual(m.blocks.last?.todos.map(\.text), ["Compile"])
        XCTAssertEqual(row()?.output, "one\ntwo\n")
        codex.handler?(.usage(context: 1230, window: 258_400))
        XCTAssertEqual(m.lastContext, 1230)
        XCTAssertEqual(m.contextWindow, 258_400)
        codex.items.append(["type": "commandExecution", "id": "c", "command": "make", "status": "completed", "exitCode": 0, "aggregatedOutput": "one\ntwo\nthree"])
        try await read(codex, .item(id: "c", type: "commandExecution", completed: true))
        for _ in 0..<100 where row()?.running == true { try await Task.sleep(for: .milliseconds(10)) }
        XCTAssertEqual(row()?.output, "one\ntwo\nthree")
        XCTAssertEqual(m.blocks.filter { $0.kind == .tools }.flatMap(\.tools).count, 1, "Shown once, not once per source")
        // The next turn has a list of its own.
        try await read(codex, .turn(completed: false))
        for _ in 0..<100 where m.blocks.contains(where: { $0.kind == .todos }) { try await Task.sleep(for: .milliseconds(10)) }
        XCTAssertFalse(m.blocks.contains { $0.kind == .todos })
    }

    /// A review: Codex writes the prompt itself and says the result twice.
    func testCodexReviewShowsOncePerPart() async throws {
        let codex = FakeCodex()
        codex.items = [["type": "enteredReviewMode", "id": "r", "turnId": "turn-2", "review": "current changes"],
                       ["type": "userMessage", "id": "u", "content": [["text": "Review the current code changes (staged, unstaged, and untracked files)."]]],
                       ["type": "exitedReviewMode", "id": "x", "review": "One bug."],
                       ["type": "agentMessage", "id": "a", "text": "One bug."],
                       ["type": "contextCompaction", "id": "k"]]
        let m = SessionTranscript(tabID: UUID(), provider: .codex, claudeFile: { nil }, codexThread: { "t" }, codex: codex)
        for _ in 0..<300 where !m.loaded { try await Task.sleep(for: .milliseconds(10)) }
        try await read(codex)
        XCTAssertEqual(m.blocks.map(\.kind), [.user, .assistant, .tools])
        XCTAssertEqual(m.blocks.prefix(2).map(\.text), ["Review current changes", "One bug."])
        XCTAssertEqual(SessionTranscript.reviewTitle("look for races"), "Review: look for races")
        XCTAssertEqual(SessionTranscript.plainCommand("/bin/zsh -lc 'npm test'"), "npm test")
        XCTAssertEqual(SessionTranscript.plainCommand(#"/bin/bash -lc "echo \"hi\"""#), #"echo "hi""#)
        XCTAssertEqual(SessionTranscript.plainCommand("/bin/zsh -lc ls"), "ls")
        XCTAssertEqual(SessionTranscript.plainCommand("git status"), "git status")
        // Called like a shell, it can be anything.
        for odd in ["/tmp/a/bash -lc 'npm test'", "./bin/sh -c 'npm test'", "/bin/../tmp/zsh -lc ls"] { XCTAssertEqual(SessionTranscript.plainCommand(odd), odd) }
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
        XCTAssertEqual(m.blocks.map(\.text), ["Explain", "Partial reply"])
        XCTAssertEqual(m.takeUnsent(), [])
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

    /// A message that went over the app-server is recorded with the ID omux gave it: neither its
    /// place nor its text matters, nor what was typed into Codex's own screen meanwhile.
    func testACodexMessageFindsItsRecordByItsID() async throws {
        let codex = FakeCodex()
        func record(_ id: String, _ text: String, _ client: Any = NSNull()) -> [String: Any] {
            codexItem("userMessage", text).merging(["id": id, "clientId": client]) { $1 }
        }
        codex.items = [record("1", "Start"), codexItem("agentMessage", "On it")]
        let m = SessionTranscript(tabID: UUID(), provider: .codex, claudeFile: { nil }, codexThread: { "t" }, codex: codex)
        for _ in 0..<300 where !m.loaded { try await Task.sleep(for: .milliseconds(10)) }
        m.echo("Again", queued: true)
        m.nameEcho("Again", "omux-a")
        m.echo("Again", queued: true)
        m.nameEcho("Again", "omux-b")
        codex.items.append(record("2", "Typed in the terminal"))
        try await read(codex)
        XCTAssertEqual(m.blocks.filter(\.isWaiting).map(\.messageID), ["omux-a", "omux-b"])
        codex.items.append(record("3", "Again", "omux-b"))
        try await read(codex)
        XCTAssertEqual(m.blocks.map(\.text), ["Start", "On it", "Typed in the terminal", "Again", "Again"])
        XCTAssertEqual(m.blocks.filter(\.isWaiting).map(\.messageID), ["omux-a"])
        // One typed into the terminal has no ID: it takes neither the record of the other.
        m.echo("Later", queued: true)
        codex.items.append(record("4", "Again", "omux-a"))
        try await read(codex)
        XCTAssertEqual(m.blocks.filter(\.isWaiting).map(\.text), ["Later"])
        codex.items.append(record("5", "Later"))
        try await read(codex)
        XCTAssertFalse(m.blocks.contains(where: \.isWaiting))
        XCTAssertEqual(m.promptCount, 5)
    }

    /// Codex records a command written with a "!" as nothing but the command.
    func testAShellCommandDoesntStandInForTheNextMessage() async throws {
        let codex = FakeCodex()
        codex.items = [codexItem("userMessage", "Start").merging(["id": "1"]) { $1 }]
        let m = SessionTranscript(tabID: UUID(), provider: .codex, claudeFile: { nil }, codexThread: { "t" }, codex: codex)
        for _ in 0..<300 where !m.loaded { try await Task.sleep(for: .milliseconds(10)) }
        m.echo("!git status", queued: false)
        codex.items.append(["type": "commandExecution", "id": "2", "turnId": "t2", "source": "userShell", "command": "/bin/zsh -lc 'git status'",
                            "status": "completed", "exitCode": 0])
        try await read(codex)
        XCTAssertEqual(m.blocks.map(\.kind), [.user, .user, .tools])
        XCTAssertEqual(m.blocks[1].text, "!git status")
        XCTAssertFalse(m.blocks.contains(where: \.isWaiting))
        m.echo("What changed?", queued: false)
        codex.items.append(codexItem("userMessage", "What changed?").merging(["id": "3"]) { $1 })
        try await read(codex)
        XCTAssertEqual(m.blocks.map(\.text), ["Start", "!git status", "", "What changed?"])
        XCTAssertFalse(m.blocks.contains(where: \.isWaiting))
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

    /// A plan is written inside a message. It streams under it, and stays there once the thread,
    /// which saves the plan first, has both.
    func testACodexPlanStreamsAndStaysUnderItsMessage() async throws {
        func item(_ type: String, _ id: String, _ text: String) -> [String: Any] {
            codexItem(type, text).merging(["id": id, "startedAtMs": 5.0, "completedAtMs": 6.0]) { $1 }
        }
        let codex = FakeCodex()
        codex.items = [codexItem("userMessage", "plan it")]
        let m = SessionTranscript(tabID: UUID(), provider: .codex, claudeFile: { nil }, codexThread: { "t" }, codex: codex)
        for _ in 0..<300 where m.blocks.isEmpty { try await Task.sleep(nanoseconds: 10_000_000) }
        codex.handler?(.delta(item: "m1", text: "Here it is."))
        codex.handler?(.delta(item: "p1", text: "# Fix", plan: true))
        codex.handler?(.delta(item: "p1", text: " the header", plan: true))
        let shown = ["plan it", "Here it is.", "# Fix the header"]
        XCTAssertEqual(m.blocks.map(\.text), shown)
        XCTAssertEqual(m.blocks.map(\.plan), [false, false, true])
        let streamed = m.blocks.map(\.rev)

        codex.items.append(item("plan", "p1", "# Fix the header\n"))
        for _ in 0..<2 { try await read(codex, .item(id: "p1", type: "plan", completed: true)) }
        XCTAssertEqual(m.blocks.map(\.text), shown, "the message around it is still being written")
        codex.items.append(item("agentMessage", "m1", "Here it is."))
        for _ in 0..<2 { try await read(codex, .item(id: "m1", type: "agentMessage", completed: true)) }
        XCTAssertEqual(m.blocks.map(\.text), shown)
        XCTAssertEqual(m.blocks.map(\.plan), [false, false, true])
        XCTAssertEqual(m.blocks.map(\.rev), streamed, "the page has nothing to redraw")
        XCTAssertEqual(m.delta(since: -1)?.components(separatedBy: #""plan":true"#).count, 2)

        // Old conversations have no times to go by.
        codex.items = ["1", "2"].flatMap { [codexItem("userMessage", "ask " + $0), codexItem("plan", "plan " + $0), codexItem("agentMessage", "say " + $0)] }
        try await read(codex)
        for _ in 0..<300 where m.blocks.count != 6 { try await Task.sleep(for: .milliseconds(10)) }
        XCTAssertEqual(m.blocks.map(\.text), ["ask 1", "say 1", "plan 1", "ask 2", "say 2", "plan 2"])
    }

    /// Codex loses the model in the middle of a reply and starts it over. What it wrote before gives
    /// way, and what follows keeps its order.
    func testACodexReplyCutOffIsWrittenAnew() async throws {
        let codex = FakeCodex()
        codex.items = [codexItem("userMessage", "go")]
        let m = SessionTranscript(tabID: UUID(), provider: .codex, claudeFile: { nil }, codexThread: { "t" }, codex: codex)
        for _ in 0..<300 where m.blocks.isEmpty { try await Task.sleep(for: .milliseconds(10)) }
        codex.handler?(.delta(item: "m1", text: "Half of"))
        try await read(codex, .item(id: "m2", type: "agentMessage", completed: false))
        codex.handler?(.delta(item: "m2", text: "The whole"))
        for _ in 0..<300 where m.blocks.count != 2 { try await Task.sleep(for: .milliseconds(10)) }
        XCTAssertEqual(m.blocks.map(\.text), ["go", "The whole"])
        codex.items += [codexItem("agentMessage", "The whole").merging(["id": "m2"]) { $1 },
                        ["type": "commandExecution", "id": "c", "command": "ls", "status": "completed"]]
        for _ in 0..<2 { try await read(codex, .item(id: "m2", type: "agentMessage", completed: true)) }
        XCTAssertEqual(m.blocks.map(\.kind), [.user, .assistant, .tools])
    }

    /// A message makes Codex drop the reply it is writing, unfinished and unsaved. It doesn't slide
    /// below the message and what follows, to go only then.
    func testACodexReplyThatAMessageCutOffIsGone() async throws {
        let codex = FakeCodex()
        func said(_ id: String, _ text: String) -> [String: Any] { codexItem("userMessage", text).merging(["id": id]) { $1 } }
        codex.items = [said("u1", "Write a story")]
        let m = SessionTranscript(tabID: UUID(), provider: .codex, claudeFile: { nil }, codexThread: { "t" }, codex: codex)
        for _ in 0..<300 where m.blocks.isEmpty { try await Task.sleep(for: .milliseconds(10)) }
        codex.handler?(.delta(item: "m1", text: "Once upon a time"))
        XCTAssertEqual(m.blocks.map(\.text), ["Write a story", "Once upon a time"])
        // In the order the real server says it.
        codex.items.append(said("u2", "Look at notes.txt first"))
        try await read(codex, .item(id: "u2", type: "userMessage", completed: false))
        codex.handler?(.activity(["type": "commandExecution", "id": "c", "command": "cat notes.txt", "status": "inProgress"]))
        try await read(codex, .item(id: "c", type: "commandExecution", completed: false))
        for _ in 0..<300 where m.blocks.last?.kind != .tools { try await Task.sleep(for: .milliseconds(10)) }
        XCTAssertEqual(m.blocks.map(\.text), ["Write a story", "Look at notes.txt first", ""])
    }

    /// Codex lists a step when it is over. Until then and afterwards it stands where it began, also
    /// when that is long after its turn.
    func testACodexCommandKeepsItsPlaceUntilItEnds() async throws {
        func item(_ type: String, _ id: String, _ text: String, _ from: Double, _ to: Double?, turn: String = "a") -> [String: Any] {
            var item = codexItem(type, text).merging(["id": id, "turnId": turn, "startedAtMs": from * 1000]) { $1 }
            if let to { item["completedAtMs"] = to * 1000 }
            if type == "commandExecution" { item["command"] = text; item["status"] = to == nil ? "inProgress" : "completed" }
            return item
        }
        let codex = FakeCodex()
        codex.items = [item("userMessage", "u1", "Start the server", 1, 1)]
        let m = SessionTranscript(tabID: UUID(), provider: .codex, claudeFile: { nil }, codexThread: { "t" }, codex: codex)
        for _ in 0..<300 where m.blocks.isEmpty { try await Task.sleep(for: .milliseconds(10)) }
        func rows() -> [String] { m.blocks.map { $0.kind == .tools ? $0.tools.map { "\($0.detail) \($0.result ?? "runs")" }.joined(separator: ", ") : $0.text } }
        func see(_ expected: [String], line: UInt = #line) async throws {
            for _ in 0..<300 where rows() != expected { try await Task.sleep(for: .milliseconds(10)) }
            XCTAssertEqual(rows(), expected, line: line)
        }
        for (id, name, began) in [("c1", "npm start", 2), ("c2", "npm test", 2.1)] { codex.handler?(.activity(item("commandExecution", id, name, began, nil))) }
        codex.handler?(.item(id: "c2", type: "commandExecution", completed: false))
        try await see(["Start the server", "npm start runs, npm test runs"])
        // The second one is over first, and is listed.
        codex.items.append(item("commandExecution", "c2", "npm test", 2.1, 3))
        codex.handler?(.item(id: "c2", type: "commandExecution", completed: true))
        try await see(["Start the server", "npm start runs, npm test Done"])
        codex.handler?(.delta(item: "m1", text: "It runs."))
        try await see(["Start the server", "npm start runs, npm test Done", "It runs."])
        codex.items.append(item("agentMessage", "m1", "It runs.", 4, 5))
        codex.handler?(.item(id: "m1", type: "agentMessage", completed: true))
        codex.handler?(.turn(completed: true))
        try await see(["Start the server", "npm start runs, npm test Done", "It runs."])
        codex.items.append(item("userMessage", "u2", "Thanks", 50, 50, turn: "b"))
        codex.handler?(.turn(completed: false))
        try await see(["Start the server", "npm start runs, npm test Done", "It runs.", "Thanks"])
        codex.items.append(item("commandExecution", "c1", "npm start", 2, 60))
        codex.handler?(.item(id: "c1", type: "commandExecution", completed: true))
        try await see(["Start the server", "npm start Done, npm test Done", "It runs.", "Thanks"])
        XCTAssertEqual(m.blocks[0].worked, "4s", "the turn didn't take as long as the server")
        // What still ran is gone with the app-server.
        codex.handler?(.activity(item("commandExecution", "c3", "sleep 9", 61, nil, turn: "b")))
        codex.handler?(.item(id: "c3", type: "commandExecution", completed: false))
        try await see(["Start the server", "npm start Done, npm test Done", "It runs.", "Thanks", "sleep 9 runs"])
        codex.handler?(.ended)
        try await read(codex)
        try await see(["Start the server", "npm start Done, npm test Done", "It runs.", "Thanks"])
    }

    /// The steps of a Codex thread as its server lists them: what each did, and what became of it.
    func testCodexStepsSayWhatTheyDid() async throws {
        func step(_ type: String, _ id: String, _ more: [String: Any], _ status: String? = "completed") -> [String: Any] {
            var item = more
            item["type"] = type; item["id"] = id; item["status"] = status
            return item
        }
        func change(_ path: String, _ kind: [String: Any], _ diff: String) -> [String: Any] { ["path": path, "kind": kind, "diff": diff] }
        func text(_ text: String) -> [String: Any] { ["content": [["type": "text", "text": text]]] }
        let codex = FakeCodex()
        codex.items = [
            codexItem("userMessage", "go"),
            step("fileChange", "f", ["changes": [
                change("/p/gone.md", ["type": "delete"], "- a\n- b\n"),
                change("/p/old.txt", ["type": "update", "move_path": "/p/moved.txt"], "@@ -1,2 +1,2 @@\n one\n-two\n+zwei\n\n\nMoved to: /p/moved.txt"),
                change("/p/new.md", ["type": "add"], "- first\n\nsecond\n")]]),
            step("fileChange", "no", ["changes": [change("/p/never.md", ["type": "add"], "no\n")]], "declined"),
            step("commandExecution", "c", ["command": "/bin/zsh -lc 'touch x'"], "declined"),
            step("mcpToolCall", "m1", ["server": "demo", "tool": "create_issue", "arguments": ["query": "Fix it"], "result": text("Created issue 12\nhttps://example.com/12")]),
            step("mcpToolCall", "m2", ["server": "demo", "tool": "break_it", "result": text("No such project")], "failed"),
            step("mcpToolCall", "m3", ["server": "demo", "tool": "throw_it", "error":
                ["message": "tool call error: tool call failed for `demo/throw_it`\n\nCaused by:\n    Mcp error: -32000: The server fell over"]], "failed"),
            step("webSearch", "w1", ["query": "swift regex", "action": ["type": "search", "query": "swift regex"]], nil),
            step("webSearch", "w2", ["query": "", "action": ["type": "open_page", "url": "https://example.com"]], nil),
            step("webSearch", "w3", ["query": "", "action": ["type": "find_in_page", "url": "https://example.com", "pattern": "regex"]], nil),
            step("imageView", "v", ["path": "/p/shot.png"], nil),
            step("imageGeneration", "i", ["revisedPrompt": "A fox", "savedPath": "/p/fox.png"]),
            step("commandExecution", "r", ["command": "/bin/zsh -lc 'touch y'", "refusal": "It writes outside the project."], "declined")
        ]
        let m = SessionTranscript(tabID: UUID(), provider: .codex, claudeFile: { nil }, codexThread: { "t" }, codex: codex)
        for _ in 0..<300 where !m.loaded { try await Task.sleep(for: .milliseconds(10)) }
        let rows = m.blocks.flatMap(\.tools)
        XCTAssertEqual(rows.map { "\($0.name): \($0.title ?? $0.detail) > \($0.result ?? "running")\($0.trouble.map { ", " + $0 } ?? "")" }, [
            "Edit: Delete gone.md > Done", "Edit: Move old.txt to moved.txt > Done", "Write: new.md > Done", "Write: never.md > Declined", "Bash: touch x > Declined",
            "mcp__demo__create_issue: Fix it > 2 lines", "mcp__demo__break_it:  > Failed, No such project", "mcp__demo__throw_it:  > Failed, The server fell over",
            "WebSearch: swift regex > Done", "WebFetch: https://example.com > Done", "Search: “regex” in https://example.com > Done",
            "Read: shot.png > Done", "Create image: A fox > Done", "Bash: touch y > Refused: It writes outside the project."
        ])
        XCTAssertEqual(rows.map(\.isError), [false, false, false, true, true, false, true, true, false, false, false, false, false, true])
        XCTAssertEqual(rows.last?.output, "It writes outside the project.", "opened, the row has all of it")
        XCTAssertEqual(rows.prefix(4).map(\.unified), ["-- a\n-- b", "@@ -1,2 +1,2 @@\n one\n-two\n+zwei", "+- first\n+\n+second", "+no"])
        XCTAssertEqual(Set(rows.map(\.id)).count, rows.count)
        XCTAssertEqual(rows[5].output, "Created issue 12\nhttps://example.com/12")
        XCTAssertEqual(m.filesTouched, ["/p/gone.md", "/p/moved.txt", "/p/new.md"], "not the one that was turned down")
        let review = try XCTUnwrap(TurnReview(tabID: m.tabID, startingAt: 0, blocks: m.blocks))
        XCTAssertEqual(review.files.map { "\($0.name) +\($0.added) -\($0.removed)" }, ["gone.md +0 -2", "moved.txt +1 -1", "new.md +3 -0"])

        // They run before the thread lists them.
        codex.handler?(.activity(step("webSearch", "w4", ["query": ""], "inProgress")))
        codex.handler?(.activity(step("fileChange", "f2", ["changes": [change("/p/next.md", ["type": "add"], "x\n")]], "inProgress")))
        try await read(codex, .item(id: "f2", type: "fileChange", completed: false))
        for _ in 0..<300 where m.blocks.last?.tools.last?.id != "f2#0" { try await Task.sleep(for: .milliseconds(10)) }
        XCTAssertEqual(m.blocks.flatMap(\.tools).suffix(2).map(\.running), [true, true])
        XCTAssertFalse(m.filesTouched.contains("/p/next.md"))
        codex.items.append(step("webSearch", "w4", ["query": "found"], nil))
        try await read(codex, .item(id: "w4", type: "webSearch", completed: true))
        for _ in 0..<300 where m.blocks.flatMap(\.tools).first(where: { $0.id == "w4" })?.running == true { try await Task.sleep(for: .milliseconds(10)) }
        XCTAssertEqual(m.blocks.flatMap(\.tools).first { $0.id == "w4" }?.detail, "found")
    }

    /// A message has the time Codex read it, and says how long the work on it took once the next
    /// one is there. That moves nothing.
    func testCodexTurnsHaveTheirTimes() async throws {
        func item(_ type: String, _ id: String, _ text: String, _ from: Double, _ to: Double, turn: String) -> [String: Any] {
            codexItem(type, text).merging(["id": id, "turnId": turn, "startedAtMs": from * 1000, "completedAtMs": to * 1000]) { $1 }
        }
        let codex = FakeCodex()
        codex.items = [
            item("userMessage", "u1", "One", 100, 100, turn: "a"), item("agentMessage", "a1", "First", 101, 109, turn: "a"),
            item("contextCompaction", "c", "", 500, 501, turn: "b"),
            item("userMessage", "u2", "Two", 600, 600, turn: "c"), item("agentMessage", "a2", "Second", 601, 605, turn: "c")
        ]
        let m = SessionTranscript(tabID: UUID(), provider: .codex, claudeFile: { nil }, codexThread: { "t" }, codex: codex)
        for _ in 0..<300 where !m.loaded { try await Task.sleep(for: .milliseconds(10)) }
        func prompts() -> [ChatBlock] { m.blocks.filter { $0.kind == .user } }
        XCTAssertEqual(prompts().map { $0.time?.timeIntervalSince1970 }, [100, 600])
        XCTAssertEqual(prompts().map(\.worked), ["9s", nil], "the last turn's time is with its state")
        XCTAssertEqual([m.lastPrompt, m.lastWrite, m.firstPrompt].map { $0?.timeIntervalSince1970 }, [600, 605, 100])

        m.echo("Three", queued: false)
        XCTAssertEqual(prompts().map(\.worked), ["9s", "5s", nil])
        XCTAssertEqual(m.blocks.last?.id, 5, "nothing stands between")
        try await read(codex)
        for _ in 0..<5 { await Task.yield() }
        XCTAssertEqual(prompts().map(\.worked), ["9s", "5s", nil])
        XCTAssertNil(m.lastPrompt)
        codex.items.append(item("userMessage", "u3", "Three", 700, 700, turn: "d"))
        try await read(codex)
        for _ in 0..<300 where m.blocks.contains(where: \.isWaiting) { try await Task.sleep(for: .milliseconds(10)) }
        XCTAssertEqual(prompts().map(\.worked), ["9s", "5s", nil])
        XCTAssertEqual(prompts().map(\.id), [0, 3, 5])
        XCTAssertEqual(m.lastPrompt?.timeIntervalSince1970, 700)
    }

    /// The pictures of a message stay as Codex records it, and the ones Codex looks at or gets
    /// show under its steps. Their paths are kept for sending the message again.
    func testCodexPicturesShow() async throws {
        let file = try pngFile()
        defer { try? FileManager.default.removeItem(at: file.deletingLastPathComponent()) }
        let codex = FakeCodex(), prompt = "Explain \"\(file.path)\"", id = SessionTranscript.newMessageID()
        let m = SessionTranscript(tabID: UUID(), provider: .codex, claudeFile: { nil }, codexThread: { "t" }, codex: codex)
        m.echo(prompt, queued: false)
        m.nameEcho(prompt, id)
        await m.thumbnailWork?.value
        let shown = try XCTUnwrap(m.blocks.last?.images)
        XCTAssertEqual(shown.count, 1)
        codex.items = [["type": "userMessage", "id": "u", "clientId": id, "content": [["type": "text", "text": prompt], ["type": "localImage", "path": file.path]]]]
        try await read(codex)
        for _ in 0..<300 where m.blocks.contains(where: \.isWaiting) { try await Task.sleep(for: .milliseconds(10)) }
        XCTAssertEqual(m.blocks.map(\.text), ["Explain"])
        XCTAssertEqual(m.blocks[0].images, shown, "the same picture, at once")
        XCTAssertEqual(m.sentText(0), prompt)
        XCTAssertEqual(m.history, [prompt])

        // Pasted in the terminal, looked at, sent back by a tool.
        let data = try Data(contentsOf: file).base64EncodedString()
        codex.items += [
            ["type": "userMessage", "id": "u2", "content": [["type": "text", "text": "[Image #1] and this"], ["type": "localImage", "path": file.path]]],
            ["type": "imageView", "id": "v", "path": file.path],
            ["type": "mcpToolCall", "id": "m", "status": "completed", "server": "demo", "tool": "shot", "result": ["content": [["type": "image", "data": data, "mimeType": "image/png"]]]]
        ]
        try await read(codex)
        for _ in 0..<300 where m.blocks.last?.tools.last?.images.isEmpty != false { try await Task.sleep(for: .milliseconds(10)) }
        XCTAssertEqual(m.blocks.map(\.images.count), [1, 1, 0])
        XCTAssertEqual(m.blocks.last?.tools.map { "\($0.name) \($0.images.count) \($0.result ?? "")" }, ["Read 1 Done", "mcp__demo__shot 1 1 image"])

        // Opened later the pictures are made again; on another machine a path is no file of this Mac.
        for local in [true, false] {
            codex.local = local
            let later = SessionTranscript(tabID: UUID(), provider: .codex, claudeFile: { nil }, codexThread: { "t" }, codex: codex)
            for _ in 0..<300 where later.blocks.last?.tools.last?.images.isEmpty != false { try await Task.sleep(for: .milliseconds(10)) }
            XCTAssertEqual(later.blocks.map(\.text), [local ? "Explain" : prompt, "[Image #1] and this", ""])
            XCTAssertEqual(later.blocks.map(\.images.count), local ? [1, 1, 0] : [0, 0, 0])
            XCTAssertEqual(later.blocks.last?.tools.map(\.images.count), [local ? 1 : 0, 1])
        }
    }

    /// The chat shows a message's pictures in place of their paths. The next agent gets the paths,
    /// also when it isn't the first to take over.
    func testCodexPicturesAreInTheHandoff() async throws {
        let file = try pngFile()
        defer { try? FileManager.default.removeItem(at: file.deletingLastPathComponent()) }
        let codex = FakeCodex(), prompt = "Build it like this: \"\(file.path)\"", only = "\"\(file.path)\""
        func said(_ id: String, _ type: String, _ text: String) -> [String: Any] { codexItem(type, text).merging(["id": id]) { $1 } }
        codex.items = [said("u1", "userMessage", prompt), said("m1", "agentMessage", "A page.")]
        let m = SessionTranscript(tabID: UUID(), provider: .codex, claudeFile: { nil }, codexThread: { "t" }, codex: codex)
        for _ in 0..<300 where m.blocks.isEmpty { try await Task.sleep(for: .milliseconds(10)) }
        XCTAssertEqual(m.blocks.map(\.text), ["Build it like this:", "A page."])
        XCTAssertEqual(m.lastRequest, prompt)
        XCTAssertTrue(m.handoff(from: "Codex").contains("**User:** " + prompt + "\n"))
        XCTAssertEqual(SessionToolbox.messages(m.blocks, limit: 9, text: m.fullText).first?["text"] as? String, prompt)

        codex.items.append(said("u2", "userMessage", only))
        try await read(codex)
        for _ in 0..<300 where m.blocks.count < 3 { try await Task.sleep(for: .milliseconds(10)) }
        XCTAssertEqual(m.lastRequest, only)
        XCTAssertTrue(m.handoff(from: "Codex").contains("**User:** " + only + "\n"))

        m.switchTo(.claude)
        m.ingest([object(#"{"type":"user","message":{"role":"user","content":"and in blue"}}"#)])
        m.switchTo(.codex)
        codex.items.append(said("u3", "userMessage", "now this: " + only))
        try await read(codex)
        for _ in 0..<300 where m.blocks.last?.kind != .user { try await Task.sleep(for: .milliseconds(10)) }
        let asked = m.blocks.filter { $0.kind == .user }
        XCTAssertEqual(asked.map(\.text), ["Build it like this:", "", "and in blue", "now this:"])
        XCTAssertEqual(asked.map { m.sentText($0.id) }, [prompt, only, "and in blue", "now this: " + only])
        XCTAssertEqual(asked.map { m.handoff(from: "Codex").contains("**User:** " + m.fullText($0) + "\n") }, [true, true, true, true])
    }

    /// The end of a reply that came while another session was on screen isn't missed.
    func testACodexReplyFinishedOffScreenIsWhole() async throws {
        let codex = FakeCodex()
        codex.items = [codexItem("userMessage", "hi")]
        let m = SessionTranscript(tabID: UUID(), provider: .codex, claudeFile: { nil }, codexThread: { "t" }, codex: codex)
        for _ in 0..<300 where m.blocks.isEmpty { try await Task.sleep(nanoseconds: 10_000_000) }
        codex.handler?(.delta(item: "m1", text: "Hello"))
        m.pause()
        codex.handler?(.delta(item: "m1", text: ", wor"))
        XCTAssertEqual(m.blocks.map(\.text), ["hi", "Hello"], "nothing is drawn meanwhile")
        m.resume()
        codex.handler?(.delta(item: "m1", text: "ld"))
        XCTAssertEqual(m.blocks.map(\.text), ["hi", "Hello, world"], "and nothing is missing")
        m.pause()
        codex.items.append(codexItem("agentMessage", "Hello, world.").merging(["id": "m1"]) { $1 })
        codex.handler?(.item(id: "m1", type: "agentMessage", completed: true))
        m.resume()
        for _ in 0..<2 { try await read(codex, .item(id: "c", type: "commandExecution", completed: true)) }
        XCTAssertEqual(m.blocks.map(\.text), ["hi", "Hello, world."])
    }

    /// The reply is over while an answer from before that is on its way: it stays where it is.
    func testACodexReplyDoesNotGoWhileItsRecordIsRead() async throws {
        let codex = FakeCodex()
        codex.items = [codexItem("userMessage", "hi")]
        let m = SessionTranscript(tabID: UUID(), provider: .codex, claudeFile: { nil }, codexThread: { "t" }, codex: codex)
        for _ in 0..<300 where m.blocks.isEmpty { try await Task.sleep(for: .milliseconds(10)) }
        codex.handler?(.delta(item: "m1", text: "Hello"))
        let version = m.version, reads = codex.reads
        codex.meanwhile = {
            codex.items.append(self.codexItem("agentMessage", "Hello").merging(["id": "m1"]) { $1 })
            codex.handler?(.item(id: "m1", type: "agentMessage", completed: true))
        }
        for _ in 0..<2 { try await read(codex, .item(id: "c", type: "reasoning", completed: true)) }
        for _ in 0..<300 where codex.reads < reads + 3 { try await Task.sleep(for: .milliseconds(10)) }
        XCTAssertEqual(m.blocks.map(\.text), ["hi", "Hello"])
        XCTAssertEqual(m.version, version, "the page had nothing to redraw")
    }

    /// A conversation from before Codex 0.151, read by whole turns: its items get other IDs when a
    /// turn ends, and a review's prompt is there twice, after the result.
    func testAnOldCodexConversationReadsTheSameOnceATurnIsOver() async throws {
        let codex = FakeCodex()
        func turn(_ id: String, _ items: [[String: Any]], root: Any = NSNull()) -> [String: Any] { ["id": id, "rootTurnId": root, "items": items] }
        func numbered(_ type: String, _ text: String, _ number: Int) -> [String: Any] { codexItem(type, text).merging(["id": "item-\(number)"]) { $1 } }
        let review = [turn("a", [["type": "enteredReviewMode", "id": "r", "review": "look"], ["type": "exitedReviewMode", "id": "x", "review": "One bug."]]),
                      turn("b", [numbered("userMessage", "look", 1), numbered("userMessage", "look", 2), numbered("agentMessage", "One bug.", 3)], root: "a")]
        let live = turn("c", [codexItem("userMessage", "fix it").merging(["id": "8f57"]) { $1 }, codexItem("agentMessage", "Fixed").merging(["id": "msg"]) { $1 }], root: "c")
        codex.items = CodexPage(turns: [live] + review.reversed(), older: nil).items
        let m = SessionTranscript(tabID: UUID(), provider: .codex, claudeFile: { nil }, codexThread: { "t" }, codex: codex)
        for _ in 0..<300 where m.blocks.isEmpty { try await Task.sleep(for: .milliseconds(10)) }
        XCTAssertEqual(m.blocks.map(\.text), ["Review: look", "One bug.", "fix it", "Fixed"])
        let version = m.version
        let over = turn("c", [numbered("userMessage", "fix it", 4), numbered("agentMessage", "Fixed", 5)], root: "c")
        codex.items = CodexPage(turns: [over] + review.reversed(), older: nil).items
        for _ in 0..<2 { try await read(codex, .turn(completed: true)) }
        XCTAssertEqual(m.blocks.map(\.text), ["Review: look", "One bug.", "fix it", "Fixed"])
        XCTAssertEqual(m.version, version, "the page had nothing to redraw")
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
        XCTAssertEqual(m.blocks.last?.text, "Continued with Codex after Claude Code")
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

    /// Written while the agent worked, the message stood above what came after it, and pushed in
    /// there when it was taken: "Interrupted" ended up under the next request.
    func testAPromptThatWaitedStandsWhereItWasTaken() {
        func shown(_ m: SessionTranscript) -> [String] { m.blocks.filter { $0.pending != .removed }.map(\.text) }
        func said(_ text: String, _ role: String = "assistant", at second: Int = 0) -> [String: Any] {
            object(#"{"type":"\#(role)","timestamp":"2026-11-04T10:00:0\#(second).000Z","message":{"role":"\#(role)","id":"\#(text)","content":[{"type":"text","text":"\#(text)"}]}}"#)
        }
        // Typed once the turn was stopped: it starts the next one.
        let stopped = claude()
        stopped.ingest([said("first", "user"), said("on it")])
        stopped.echo("second", queued: true)
        stopped.ingest([said("[Request interrupted by user]", "user")])
        XCTAssertEqual(stopped.blocks.last?.kind, .note)
        XCTAssertTrue(stopped.hasQueuedEchoes)
        stopped.sendEcho("second")
        XCTAssertFalse(stopped.hasQueuedEchoes)
        XCTAssertEqual(shown(stopped), ["first", "on it", "Interrupted", "second"])
        stopped.ingest([said("second", "user", at: 1)])
        XCTAssertEqual(shown(stopped), ["first", "on it", "Interrupted", "second"], "its record is the same bubble")
        XCTAssertNil(stopped.blocks.last?.pending)
        // Read between two steps: what was there before it stays where it is.
        let read = claude()
        read.ingest([said("first", "user"), said("step one")])
        read.echo("also this", queued: true)
        read.ingest([said("step two")])
        read.ingest([said("also this", "user", at: 1), said("both done")])
        XCTAssertEqual(shown(read), ["first", "step one", "step two", "also this", "both done"])
        // With nothing after it, it keeps its place.
        let next = claude()
        next.ingest([said("first", "user"), said("done")])
        next.echo("second", queued: true)
        next.ingest([said("second", "user", at: 1)])
        XCTAssertEqual(next.blocks.map(\.text), ["first", "done", "second"])
        // A question had it: it waits again.
        let lost = claude()
        lost.echo("again", queued: false)
        lost.holdEcho("again")
        XCTAssertTrue(lost.hasQueuedEchoes)
    }

    /// As Claude Code 2.1.358 writes them.
    func testACallKnowsTheAgentItStartedOrSentOn() {
        let m = claude()
        func call(_ id: String, _ name: String, _ result: String) {
            m.ingest([object(#"{"type":"assistant","message":{"role":"assistant","id":"\#(id)","content":[{"type":"tool_use","id":"\#(id)","name":"\#(name)","input":{"description":"Films"}}]}}"#),
                      object(#"{"type":"user","message":{"role":"user","content":[{"type":"tool_result","tool_use_id":"\#(id)","content":"ok"}]},"toolUseResult":\#(result)}"#)])
        }
        call("1", "Agent", #"{"isAsync":true,"status":"async_launched","agentId":"a1"}"#)
        call("2", "SendMessage", #"{"success":true,"resumedAgentId":"a1","pin":{"id":"a1","name":"films"}}"#)
        call("3", "SendMessage", #"{"success":true,"message":"Queued","pin":{"id":"b2","name":"b2"}}"#)
        call("4", "Read", #"{"agentId":"a1"}"#)
        call("5", "SendMessage", #""Error: no such agent""#)
        call("6", "Workflow", #"{"status":"async_launched","taskId":"wvjphlq4w","workflowName":"look-around","runId":"wf_2ec10bbf-76d"}"#)
        XCTAssertEqual(m.blocks.flatMap(\.tools).map(\.agent), ["a1", "a1", "b2", nil, nil, "wf_2ec10bbf-76d"])
        XCTAssertEqual(m.blocks.flatMap(\.tools).compactMap(\.result).count, 6)
    }

    /// Claude Code writes a file it knows anew: the lines that stayed are no change.
    func testAFileWrittenAnewShowsWhatChangedInIt() {
        let m = claude()
        var list = SessionGlance.Builder()
        func write(_ id: String, _ result: String) {
            let records = [object(#"{"type":"assistant","message":{"role":"assistant","id":"\#(id)","content":[{"type":"tool_use","id":"\#(id)","name":"Write","input":{"file_path":"/p/a.ts","content":"one\ntwo\nthree"}}]}}"#),
                           object(#"{"type":"user","message":{"role":"user","content":[{"type":"tool_result","tool_use_id":"\#(id)","content":"ok"}]},"toolUseResult":\#(result)}"#)]
            m.ingest(records)
            records.forEach { list.take($0) }
        }
        write("1", #"{"type":"create","filePath":"/p/a.ts","content":"one\ntwo\nthree","structuredPatch":[],"originalFile":null}"#)
        write("2", #"{"type":"update","filePath":"/p/a.ts","content":"one\ntwo\nthree","originalFile":"one\n2","structuredPatch":[{"oldStart":1,"oldLines":2,"newStart":1,"newLines":3,"lines":[" one","-2","+two","+three","\\ No newline at end of file"]}]}"#)
        let rows = m.blocks.flatMap(\.tools)
        XCTAssertEqual(rows.map(\.unified), [nil, "@@ -1,2 +1,3 @@\n one\n-2\n+two\n+three"])
        XCTAssertEqual(rows.map(\.new), ["one\ntwo\nthree", nil])
        XCTAssertEqual(rows.compactMap(SessionGlance.edit).map { [$0.added, $0.removed] }, [[3, 0], [2, 1]])
        XCTAssertEqual([list.glance.added, list.glance.removed, list.glance.files], [5, 1, 1], "the session list says the same")
    }

    /// Back on a session that was left while its agent worked, the chat followed its file only
    /// every ten seconds: the file was no longer watched.
    func testComingBackToASessionFollowsItsFileAgain() async throws {
        let file = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".jsonl")
        defer { try? FileManager.default.removeItem(at: file) }
        func line(_ text: String) -> Data { Data((#"{"type":"assistant","timestamp":"2026-11-04T10:00:00.000Z","message":{"role":"assistant","id":"\#(text)","content":[{"type":"text","text":"\#(text)"}]}}"# + "\n").utf8) }
        try line("one").write(to: file)
        let m = SessionTranscript(tab: TabItem(name: "t"), provider: .claude, claudeFile: { file }, codexThread: { nil })
        func shows(_ text: String) async -> Bool {
            for _ in 0..<30 { if m.blocks.contains(where: { $0.text == text }) { return true }; try? await Task.sleep(for: .milliseconds(100)) }
            return false
        }
        func write(_ text: String) throws { let h = try FileHandle(forWritingTo: file); try h.seekToEnd(); try h.write(contentsOf: line(text)); try h.close() }
        m.resume()
        var seen = await shows("one"); XCTAssertTrue(seen)
        try write("two")
        seen = await shows("two"); XCTAssertTrue(seen)
        m.pause()
        m.resume()
        try await Task.sleep(for: .milliseconds(300))
        try write("three")
        seen = await shows("three"); XCTAssertTrue(seen, "the file is watched after a return")
        m.pause()
        // What came meanwhile is there at once, not a frame later.
        try write("four")
        m.resume()
        XCTAssertEqual(m.blocks.map(\.text), ["one", "two", "three", "four"])
        try await Task.sleep(for: .milliseconds(300))
        XCTAssertEqual(m.blocks.map(\.text), ["one", "two", "three", "four"], "and read once")
        m.pause()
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
        XCTAssertEqual(m.takeUnsent(), [])
        m.echo("Reply with just the word pong.", queued: false)
        XCTAssertEqual(m.blocks.last?.pending, .sent)
        XCTAssertEqual(m.takeUnsent(), ["Reply with just the word pong."])
        XCTAssertEqual(m.blocks.last?.pending, .removed)
        XCTAssertEqual(m.takeUnsent(), [])
        // Pictures come back too. What went to the app-server doesn't: it says what became of it.
        m.echo("look \"/tmp/shot.png\"", queued: true)
        XCTAssertEqual(m.takeUnsent(), ["look \"/tmp/shot.png\""])
        m.echo("with an ID", queued: true)
        m.nameEcho("with an ID", "omux-1")
        XCTAssertEqual(m.takeUnsent(), [])
        m.settleQueue()
        XCTAssertTrue(m.hasQueuedEchoes)
        m.dismissEchoes(["omux-1"])
        XCTAssertFalse(m.hasQueuedEchoes)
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

    /// What was set long ago isn't this session's choice, and neither is what a conversation gone back to has in it.
    func testAModelSetInClaudeCodeIsPassedOnWhenItJustHappened() {
        let file = FileManager.default.temporaryDirectory.appendingPathComponent("model-\(UUID().uuidString).jsonl")
        FileManager.default.createFile(atPath: file.path, contents: Data())
        defer { try? FileManager.default.removeItem(at: file) }
        let m = SessionTranscript(tab: TabItem(name: "t"), provider: .claude, claudeFile: { file }, codexThread: { nil })
        var heard: [[String]] = []
        m.onSetting = { heard.append([$0, $1, $2]) }
        func said(_ command: String, _ args: String, _ output: String) -> [[String: Any]] {
            ["<command-name>/\(command)</command-name>\n<command-args>\(args)</command-args>", "<local-command-stdout>\(output)</local-command-stdout>"]
                .map { ["type": "user", "message": ["role": "user", "content": $0]] }
        }
        let set = said("model", "sonnet", "Set model to `Sonnet 5.6` and saved as your default for new sessions")
        m.ingest(set)
        XCTAssertEqual(heard, [])
        m.ingest(set + said("effort", "", "Set effort level to high (saved as your default for new sessions): Thorough")
                 + said("model", "opus", "Kept model as Sonnet 5.6") + said("effort", "auto", "Effort level set to auto"))
        XCTAssertEqual(heard, [["model", "sonnet", "Set model to `Sonnet 5.6` and saved as your default for new sessions"],
                               ["effort", "", "Set effort level to high (saved as your default for new sessions): Thorough"],
                               ["effort", "auto", "Effort level set to auto"]])
    }

    /// The terminal shown for a dialog goes away with the next news from Claude Code. One closed
    /// without a choice leaves only Claude Code's words, and nothing to draw.
    func testADialogClosedWithoutAChoiceIsNews() {
        let m = model()
        m.ingest([object(#"{"type":"user","uuid":"a","parentUuid":null,"message":{"role":"user","content":"hi"}}"#)])
        let before = m.version
        m.ingest([object(#"{"type":"system","subtype":"turn_duration","uuid":"b","parentUuid":"a","durationMs":1200}"#)])
        XCTAssertEqual(m.version, before, "a record that says nothing")
        m.ingest([object(#"{"type":"system","subtype":"local_command","uuid":"c","parentUuid":"b","content":"<local-command-stdout>Kept model as `Opus 5.6`</local-command-stdout>"}"#)])
        XCTAssertGreaterThan(m.version, before)
        XCTAssertEqual(m.blocks.count, 1)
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

    /// An error of the API is often longer than a line, and the chat said no word about it.
    func testALongErrorIsSaidInTheChat() {
        let m = model()
        func said(_ text: String) -> [String: Any] {
            object(#"{"type":"assistant","message":{"id":"s","model":"<synthetic>","content":[{"type":"text","text":"\#(text)"}]}}"#)
        }
        let error = "API Error: Repeated 529 Overloaded errors. The API is at capacity, which is usually temporary. Try again in a moment. If it goes on, check the status page of the service for news."
        m.ingest([said(error), said(String(repeating: "x", count: 5000))])
        XCTAssertEqual(m.blocks.map(\.kind), [.note, .note])
        XCTAssertEqual(m.blocks[0].text, error)
        XCTAssertEqual(m.blocks[1].text.count, 601)
    }

    /// "!git status" runs without Claude. What it printed stood in the user's bubble, tags and all,
    /// in place of the command.
    func testAShellCommandKeepsItsWordsAndShowsItsOutputAsAStep() throws {
        let m = SessionTranscript(tab: TabItem(name: "t"), provider: .claude, claudeFile: { nil }, codexThread: { nil })
        m.echo("!git status", queued: false)
        m.ingest([prompt("c1", after: "null", "<bash-input>git status</bash-input>"),
                  prompt("o1", after: "c1", #"<bash-stdout>On branch main\n&lt;a&gt; &amp;amp; b</bash-stdout><bash-stderr>warning: slow</bash-stderr>"#),
                  reply("r1", after: "o1", "A clean tree.")])
        XCTAssertEqual(m.blocks.map(\.kind), [.user, .tools, .assistant])
        XCTAssertEqual(m.blocks[0].text, "!git status")
        XCTAssertNil(m.blocks[0].pending)
        let row = try XCTUnwrap(m.blocks[1].tools.first)
        XCTAssertEqual([row.name, row.command, row.output], ["Bash", "git status", "On branch main\n<a> &amp; b\nwarning: slow"])
        XCTAssertFalse(row.running)
        XCTAssertNil(m.pendingTool)
        XCTAssertEqual(m.promptCount, 1)
        // One that prints nothing.
        m.ingest([prompt("c2", after: "r1", "<bash-input>true</bash-input>"), prompt("o2", after: "c2", "<bash-stdout></bash-stdout><bash-stderr></bash-stderr>")])
        XCTAssertEqual(m.blocks.last?.tools.first?.result, "Done")
    }

    /// Claude Code's queue names it without the "!": the chat showed it twice, one of them for good.
    func testAQueuedShellCommandIsShownOnce() {
        let m = SessionTranscript(tab: TabItem(name: "t"), provider: .claude, claudeFile: { nil }, codexThread: { nil })
        func queue(_ operation: String, _ text: String) -> [String: Any] { ["type": "queue-operation", "operation": operation, "content": text] }
        m.echo("! npm test", queued: true)
        m.ingest([queue("enqueue", "npm test")])
        XCTAssertEqual(m.blocks.map(\.text), ["! npm test"])
        XCTAssertEqual(m.blocks.map(\.pending), [.queued])
        m.ingest([["type": "queue-operation", "operation": "dequeue"], prompt("c1", after: "null", "<bash-input>npm test</bash-input>")])
        XCTAssertEqual(m.blocks.map(\.kind), [.user, .tools])
        XCTAssertNil(m.blocks[0].pending)
    }

    /// /compact makes room at once; the header said "full" until the next reply.
    func testACompactionSetsTheContextItLeaves() {
        let m = model()
        let answer = object(#"{"type":"assistant","message":{"id":"m1","model":"claude-opus-5-6","usage":{"input_tokens":950000,"output_tokens":7},"content":[{"type":"text","text":"Hello."}]}}"#)
        m.ingest([answer, object(#"{"type":"system","subtype":"compact_boundary","compactMetadata":{"preTokens":950000,"postTokens":31000}}"#)])
        XCTAssertEqual(m.lastContext, 31_000)
        XCTAssertEqual(m.blocks.last?.text, "Context compacted")
        // An older Claude Code doesn't say how much is left: better nothing than the old number.
        m.ingest([answer, object(#"{"type":"system","subtype":"compact_boundary"}"#)])
        XCTAssertNil(m.lastContext)
    }

    /// The window is a guess until Claude Code says it: 160k of a million isn't nearly full.
    func testTheContextWindowOfAModel() {
        func window(_ model: String, used: Int = 160_000) -> Int? { TranscriptPanel.contextWindow(model: model, provider: .claude, used: used) }
        for model in ["claude-opus-5-6", "claude-opus-4-7", "claude-opus-4-8-20260401", "claude-sonnet-5", "claude-haiku-5-5", "claude-fable-5-2", "claude-sonnet-4-6[1m]", "us.anthropic.claude-opus-5-6-v1:0"] {
            XCTAssertEqual(window(model), 1_000_000, model)
        }
        for model in ["claude-opus-4-6", "claude-opus-4-20250514", "claude-opus-4-1-20250805", "claude-sonnet-4-6", "claude-haiku-4-5-20251001", "claude-3-7-sonnet-20250219", "claude-opus-4-5@20251101"] {
            XCTAssertEqual(window(model), 200_000, model)
        }
        XCTAssertEqual(window("claude-sonnet-4-6", used: 210_000), 1_000_000)
        XCTAssertEqual(TranscriptPanel.contextWindow(model: "claude-opus-5-6", provider: .claude, used: 10, reported: 200_000), 200_000)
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
        XCTAssertEqual(rows.first!.result, "2 lines", "what came of it stays")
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
        // The answer to a side question is on the terminal only. /doctor is a skill now.
        XCTAssertTrue(TranscriptPanel.opensDialog("/btw which file was it", provider: .claude))
        XCTAssertFalse(TranscriptPanel.opensDialog("/doctor", provider: .claude))
        XCTAssertTrue(TranscriptPanel.opensDialog("/anything", provider: .codex))
    }
}
