import XCTest
@testable import omux
@testable import OmuxCore

/// Going back to a message: the chat that lets go of what followed, the files, and the words of the card.
@MainActor
final class GoBackCardTests: XCTestCase {
    private var folder: URL!
    private var trash: [String] = []

    override func setUp() async throws {
        folder = FileManager.default.temporaryDirectory.appendingPathComponent("omux-back-card-" + UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        // The tests' files stay out of the user's Trash.
        GoBackFiles.remove = { [weak self] url in
            try FileManager.default.removeItem(at: url)
            MainActor.assumeIsolated { self?.trash.append(url.lastPathComponent) }
        }
    }
    override func tearDown() async throws { try? FileManager.default.removeItem(at: folder) }

    // MARK: The chat

    private func record(_ id: String, after parent: String?, _ role: String, _ text: String, second: Int) -> String {
        let content = role == "user" ? "\"\(text)\"" : "[{\"type\":\"text\",\"text\":\"\(text)\"}]"
        return "{\"uuid\":\"\(id)\",\"parentUuid\":\(parent.map { "\"\($0)\"" } ?? "null"),\"type\":\"\(role)\",\"timestamp\":\"2026-12-30T10:00:0\(second).000Z\",\"message\":{\"id\":\"m-\(id)\",\"role\":\"\(role)\",\"content\":\(content)}}"
    }
    private func file(_ name: String, _ lines: [String]) throws -> URL {
        let url = folder.appendingPathComponent(name + ".jsonl")
        try (lines.joined(separator: "\n") + "\n").write(to: url, atomically: true, encoding: .utf8)
        return url
    }
    private func until(_ what: String, _ done: () -> Bool) async throws {
        for _ in 0..<300 where !done() { try await Task.sleep(for: .milliseconds(20)) }
        XCTAssertTrue(done(), what)
    }

    /// The session goes on in a copy that ends before the message. Undone, all of it is there again.
    func testTheChatLetsGoOfAMessageAndTakesItBack() async throws {
        let start = [record("p1", after: nil, "user", "one", second: 1), record("r1", after: "p1", "assistant", "answer one", second: 2)]
        let rest = [record("p2", after: "r1", "user", "two", second: 3), record("r2", after: "p2", "assistant", "answer two", second: 4),
                    record("p3", after: "r2", "user", "three", second: 5), record("r3", after: "p3", "assistant", "answer three", second: 6)]
        let old = try file("old", start + rest), copy = try file("copy", start)
        var current: URL? = old
        let model = SessionTranscript(tab: TabItem(name: "t"), provider: .claude, claudeFile: { current }, codexThread: { nil })
        model.resume()
        defer { model.pause() }
        try await until("read") { model.blocks.count == 6 }
        let everything = model.blocks.map(\.text)
        XCTAssertEqual([0, 2, 4].map(model.record(of:)), ["p1", "p2", "p3"])
        XCTAssertEqual(model.firstMessage, 0)
        XCTAssertEqual(model.promptCount, 3)

        current = copy
        model.leave(from: 2, goingOnIn: copy)
        XCTAssertEqual(model.blocks.map(\.text), ["one", "answer one"])
        XCTAssertEqual(model.promptCount, 1)
        // What is said now is said in the copy.
        let handle = try FileHandle(forWritingTo: copy)
        try handle.seekToEnd()
        try handle.write(contentsOf: Data((record("p4", after: "r1", "user", "another", second: 7) + "\n").utf8))
        try handle.close()
        try await until("goes on in the copy") { model.blocks.map(\.text) == ["one", "answer one", "another"] }
        XCTAssertEqual(model.record(of: 2), "p4")

        // Without that message: back to the whole conversation.
        model.leave(from: 2, goingOnIn: copy)
        current = old
        model.comeBack(to: old)
        try await until("everything is back") { model.blocks.map(\.text) == everything }
        XCTAssertEqual(model.promptCount, 3)
        XCTAssertEqual([0, 2, 4].map(model.record(of:)), ["p1", "p2", "p3"])
    }

    /// A message taken back out of Claude Code's queue is on record as waiting, and then as taken
    /// back. Read again, it waits for nobody.
    func testWhatWaitedOnceDoesNotWaitAgain() async throws {
        func queue(_ operation: String, second: Int) -> String {
            "{\"type\":\"queue-operation\",\"operation\":\"\(operation)\",\"content\":\"later\",\"timestamp\":\"2026-12-30T10:00:0\(second).000Z\"}"
        }
        let start = [record("p1", after: nil, "user", "one", second: 1), record("r1", after: "p1", "assistant", "answer one", second: 2)]
        let old = try file("old", start + [record("p2", after: "r1", "user", "two", second: 3), queue("enqueue", second: 4), queue("popAll", second: 5)])
        let copy = try file("copy", start)
        var current: URL? = old
        let model = SessionTranscript(tab: TabItem(name: "t"), provider: .claude, claudeFile: { current }, codexThread: { nil })
        model.resume()
        defer { model.pause() }
        try await until("read") { model.blocks.contains { $0.text == "two" } }
        current = copy
        model.leave(from: 2, goingOnIn: copy)
        current = old
        model.comeBack(to: old)
        try await until("everything is back") { model.blocks.contains { $0.text == "two" } }
        XCTAssertFalse(model.hasUnsent)
        XCTAssertEqual(model.blocks.filter { $0.kind == .user && $0.pending != .removed }.map(\.text), ["one", "two"])
    }

    /// Before the first message there is nothing to go on from: the conversation begins anew.
    func testBeforeTheFirstMessageTheConversationIsNew() async throws {
        let old = try file("old", [record("p1", after: nil, "user", "one", second: 1), record("r1", after: "p1", "assistant", "answer", second: 2)])
        var current: URL? = old
        let model = SessionTranscript(tab: TabItem(name: "t"), provider: .claude, claudeFile: { current }, claudeFolder: { [folder] in folder }, codexThread: { nil })
        model.resume()
        defer { model.pause() }
        try await until("read") { model.blocks.count == 2 }
        current = nil
        model.leave(from: 0)
        XCTAssertTrue(model.blocks.isEmpty)
        XCTAssertNil(model.firstMessage)
        XCTAssertNotNil(model.notice)
        current = try file("new", [record("p9", after: nil, "user", "fresh", second: 3)])
        try await until("the new conversation shows") { model.blocks.map(\.text) == ["fresh"] }
        model.leave(from: 0)
        current = old
        model.comeBack(to: old)
        try await until("the old one is back") { model.blocks.map(\.text) == ["one", "answer"] }
    }

    /// What was said before /clear, or to another agent, isn't part of the conversation that goes on.
    func testOnlyMessagesOfThisConversationCanBeGoneBackTo() {
        let codex = SessionTranscript(tab: TabItem(name: "t"), provider: .claude, claudeFile: { nil }, codexThread: { nil })
        func object(_ line: String) -> [String: Any] { try! JSONSerialization.jsonObject(with: Data(line.utf8)) as! [String: Any] }
        codex.ingest([object(record("p1", after: nil, "user", "one", second: 1)), object(record("r1", after: "p1", "assistant", "answer", second: 2))])
        XCTAssertEqual(codex.firstMessage, 0)
        codex.switchTo(.codex)
        XCTAssertNil(codex.firstMessage, "Codex has nothing yet, and Claude’s messages aren’t Codex’s")
    }

    /// The card goes away with the next message: when it is written, and not when the agent gets to it.
    func testWhatWaitsCountsAsWritten() {
        let model = SessionTranscript(tab: TabItem(name: "t"), provider: .claude, claudeFile: { nil }, codexThread: { nil })
        func object(_ line: String) -> [String: Any] { try! JSONSerialization.jsonObject(with: Data(line.utf8)) as! [String: Any] }
        model.ingest([object(record("p1", after: nil, "user", "one", second: 1)), object(record("r1", after: "p1", "assistant", "answer", second: 2))])
        XCTAssertEqual(model.written, 1)
        model.echo("two", queued: true)
        XCTAssertEqual(model.written, 2)
        XCTAssertEqual(model.unsent, ["two"])
        XCTAssertEqual(model.promptCount, 1)
        model.takeUnsent(["two"])
        XCTAssertEqual(model.written, 1)
        XCTAssertEqual(model.unsent, [])
    }

    /// An agent that is stopped goes straight on with what waits for it, and that would go with the
    /// chat: it comes back to the box instead, once.
    func testWhatWaitsComesBackToTheBox() async throws {
        let tab = TabItem(name: "t"), store = Store(testing: [TabGroup(name: "p", tabs: [tab])]), delivery = PromptDelivery.shared
        defer { ComposeDrafts.forget(tab.id); delivery.say(nil, tab.id) }
        ComposeDrafts.text[tab.id] = "a draft"
        delivery.hold(.init(text: "first"), for: tab.id, in: store)
        delivery.hold(.init(text: "second"), for: tab.id, in: store)
        XCTAssertTrue(delivery.isWaiting(tab.id))
        await delivery.takeWaiting(tab.id, in: store)
        XCTAssertFalse(delivery.isWaiting(tab.id))
        XCTAssertNil(delivery.notice(tab.id))
        XCTAssertEqual(ComposeDrafts.text[tab.id], "first\n\nsecond\n\na draft")
        // Nor is it sent, or given back, a second time by what was about to send it.
        try await Task.sleep(for: .milliseconds(2200))
        XCTAssertEqual(ComposeDrafts.text[tab.id], "first\n\nsecond\n\na draft")
    }

    /// Undone, the message is in the chat again and not in the box as well. What was added stays.
    func testUndoTakesItsWordsOutOfTheBox() {
        XCTAssertEqual(GoBack.box("Rename it", without: "Rename it"), "")
        XCTAssertEqual(GoBack.box("Rename it\n\nThis waited", without: "Rename it"), "This waited")
        XCTAssertNil(GoBack.box("Rename it, please", without: "Rename it"), "changed by hand")
        XCTAssertNil(GoBack.box("Something else", without: "Rename it"))
    }

    // MARK: The files

    private func change(_ name: String, now: String?, then: String?) -> FileReturn {
        FileReturn(path: folder.appendingPathComponent(name).path, now: now.map { Data($0.utf8) }, then: then.map { Data($0.utf8) }, stays: 0, added: 1, removed: 1)
    }
    private func text(_ name: String) -> String? { try? String(contentsOf: folder.appendingPathComponent(name), encoding: .utf8) }

    func testFilesGoBackAndComeAgain() throws {
        try "changed".write(to: folder.appendingPathComponent("a.sh"), atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: folder.appendingPathComponent("a.sh").path)
        try "new".write(to: folder.appendingPathComponent("b.txt"), atomically: true, encoding: .utf8)
        try FileManager.default.createSymbolicLink(at: folder.appendingPathComponent("link"), withDestinationURL: folder.appendingPathComponent("target"))
        try "linked".write(to: folder.appendingPathComponent("target"), atomically: true, encoding: .utf8)
        let files = [change("a.sh", now: "changed", then: "before"), change("b.txt", now: "new", then: nil),
                     change("gone/c.txt", now: nil, then: "deleted by the agent"), change("link", now: "linked", then: "was linked")]
        let copies = GoBackFiles.folder.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: copies) }
        try GoBackFiles.write(files, copies: copies)
        XCTAssertEqual([text("a.sh"), text("b.txt"), text("gone/c.txt"), text("target")], ["before", nil, "deleted by the agent", "was linked"])
        XCTAssertEqual(trash, ["b.txt"])
        XCTAssertEqual(try FileManager.default.attributesOfItem(atPath: files[0].path)[.posixPermissions] as? Int, 0o755)
        XCTAssertEqual(try FileManager.default.attributesOfItem(atPath: files[3].path)[.type] as? FileAttributeType, .typeSymbolicLink)
        // Every file that was there is kept as it was.
        XCTAssertEqual(try Set(FileManager.default.contentsOfDirectory(atPath: copies.path)), ["1-a.sh", "2-b.txt", "4-link", "files.txt"])
        XCTAssertEqual(try String(contentsOf: copies.appendingPathComponent("1-a.sh"), encoding: .utf8), "changed")

        // One of them was changed by hand since: undoing leaves that one alone.
        try "by hand".write(to: folder.appendingPathComponent("target"), atomically: false, encoding: .utf8)
        XCTAssertEqual(GoBackFiles.undo(files).map(\.name), ["link"])
        XCTAssertEqual([text("a.sh"), text("b.txt"), text("gone/c.txt"), text("target")], ["changed", "new", nil, "by hand"])
    }

    /// One file that can't go back leaves all of them as they were.
    func testAllFilesOrNone() throws {
        for name in ["a", "b"] { try "now".write(to: folder.appendingPathComponent(name), atomically: true, encoding: .utf8) }
        let copies = GoBackFiles.folder.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: copies) }
        XCTAssertThrowsError(try GoBackFiles.write([change("a", now: "now", then: "then"), change("b", now: "another text", then: "then")], copies: copies)) {
            XCTAssertEqual($0.localizedDescription, "b was changed just now. Look at it, then try again.")
        }
        XCTAssertEqual([text("a"), text("b")], ["now", "now"])
    }

    /// Gemini's conversation stays, but the files its steps wrote go back.
    func testWhatGeminiDid() throws {
        func row(_ id: String, _ name: String, _ detail: String, old: String? = nil, new: String? = nil, path: String? = nil, failed: Bool = false) -> ToolRow {
            .init(id: id, name: name, detail: detail, result: failed ? "Failed" : "Done", isError: failed, old: old, new: new, path: path)
        }
        let blocks: [ChatBlock] = [
            .init(id: 0, kind: .user, text: "Do it"),
            .init(id: 1, kind: .tools, text: "", tools: [row("a", "edit", "a.ts", old: "one\n", new: "two\n", path: "/w/a.ts")]),
            .init(id: 2, kind: .tools, text: "", tools: [row("b", "edit", "b.ts", old: "", new: "new\n", path: "/w/b.ts")]),
            .init(id: 3, kind: .tools, text: "", tools: [row("c", "edit", "c.ts", path: "/w/c.ts"), row("d", "edit", "d.ts", old: "x", new: "y", path: "/w/d.ts", failed: true)]),
            .init(id: 4, kind: .tools, text: "", tools: [row("e", "execute", "npm install clsx"), row("f", "execute", "ls -la"), row("g", "read", "a.ts")]),
        ]
        let since = GoBack.gemini(blocks[...])
        XCTAssertEqual(since.edits.map(\.path), ["/w/a.ts", "/w/b.ts", "/w/c.ts"], "not the one that failed")
        XCTAssertEqual(since.commands, ["npm install clsx"])
        let now = ["/w/a.ts": "two\n", "/w/b.ts": "new\n", "/w/c.ts": "text\n"].mapValues { Data($0.utf8) }
        let plan = FileReturn.plan(since.edits) { now[$0] }
        XCTAssertEqual(plan.filter(\.changes).map { "\($0.name) \($0.then.map { String(decoding: $0, as: UTF8.self) } ?? "gone")" }, ["a.ts one\n", "b.ts gone"])
        XCTAssertEqual(GoBack.staying(plan), "c.ts stays as it is: the changes in it can’t be taken out again.", "its text is no longer kept")
    }

    // MARK: Words

    func testTheCardSaysWhatStays() {
        func file(_ name: String, stays: Int, changes: Bool = true) -> FileReturn {
            FileReturn(path: "/w/\(name)", now: Data("a".utf8), then: Data((changes ? "b" : "a").utf8), stays: stays, added: 0, removed: 0)
        }
        XCTAssertNil(GoBack.staying([file("a.ts", stays: 0)]))
        XCTAssertEqual(GoBack.staying([file("a.ts", stays: 1)]), "a.ts keeps one change that can’t be taken out again.")
        XCTAssertEqual(GoBack.staying([file("a.ts", stays: 2, changes: false)]), "a.ts stays as it is: the changes in it can’t be taken out again.")
        XCTAssertEqual(GoBack.staying([file("a.ts", stays: 2), file("b.ts", stays: 1)]), "2 files keep changes that can’t be taken out again.")
        XCTAssertNil(GoBack.ran([]))
        XCTAssertEqual(GoBack.ran(["npm install clsx"])?.command, "npm install clsx")
        XCTAssertEqual(GoBack.ran(["rm -rf dist", "npm run\n  build"]).map { $0.command + $0.more }, "npm run build and 1 more")
        let notice = GoBack.notice([file("a.ts", stays: 0), file("b.ts", stays: 0)], before: "10:15")
        XCTAssertEqual(notice.label, "2 files taken back")
        XCTAssertTrue(notice.body.contains("- /w/a.ts\n- /w/b.ts"))
    }

    func testOwnMessagesByDay() {
        let now = ISO8601DateFormatter().date(from: "2026-12-30T12:00:00Z")!, tab = UUID()
        func edit(_ id: Int, _ old: String, _ new: String) -> ChatBlock {
            .init(id: id, kind: .tools, text: "", tools: [.init(id: "t\(id)", name: "Edit", detail: "a", result: "OK", old: old, new: new, path: "/w/a.ts")])
        }
        var blocks: [ChatBlock] = [.init(id: 0, kind: .user, text: "Plan\nthe work", time: now.addingTimeInterval(-90_000)), .init(id: 1, kind: .assistant, text: "Plan"),
                                   .init(id: 2, kind: .user, text: "Do it", time: now.addingTimeInterval(-3600)), edit(3, "a", "b\nc"), .init(id: 4, kind: .assistant, text: "Done"),
                                   .init(id: 5, kind: .user, text: "", time: now, images: ["data:x"])]
        let messages = OwnMessage.all(in: blocks, of: tab)
        XCTAssertEqual(messages.map(\.text), ["Plan the work", "Do it", "Picture"])
        XCTAssertEqual(messages.map { [$0.added, $0.removed] }, [[0, 0], [2, 1], [0, 0]])
        let days = OwnMessage.days(messages, now: now)
        XCTAssertEqual(days.map(\.name), ["Yesterday", "Today"])
        XCTAssertEqual(days.map(\.messages.count), [1, 2])
        // Older steps lose their text in time; what was counted once stays.
        blocks[3] = .init(id: 3, kind: .tools, text: "", tools: [.init(id: "t3", name: "Edit", detail: "a", result: "OK", path: "/w/a.ts")])
        XCTAssertEqual(OwnMessage.all(in: blocks, of: tab, known: messages).map(\.added), [0, 2, 0])
    }
}
