import XCTest
@testable import omux
@testable import OmuxCore

/// The transcript and subagent readers follow their files through vnode events, with timers
/// only as a ten-second safety net; these tests would take that long if the watchers failed.
final class WatchTests: XCTestCase {
    private func folder() throws -> URL {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("omux-watch-" + UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }

    private func record(_ text: String) -> String {
        #"{"type":"user","timestamp":"2026-11-09T10:00:00.000Z","message":{"role":"user","content":"\#(text)"}}"# + "\n"
    }

    @MainActor
    private func until(_ deadline: Duration = .seconds(3), _ holds: () -> Bool) async throws {
        let end = ContinuousClock.now + deadline
        while !holds(), ContinuousClock.now < end { try await Task.sleep(for: .milliseconds(20)) }
    }

    /// A new session has no transcript until its first prompt: the model waits on the project
    /// folder and reads the file the moment it appears.
    @MainActor
    func testATranscriptThatAppearsLaterIsReadAtOnce() async throws {
        let dir = try folder()
        defer { try? FileManager.default.removeItem(at: dir) }
        let file = dir.appendingPathComponent("session.jsonl")
        let model = SessionTranscript(tab: TabItem(name: "t"), provider: .claude,
                                      claudeFile: { FileManager.default.fileExists(atPath: file.path) ? file : nil },
                                      claudeFolder: { dir }, codexThread: { nil })
        try await until { model.loaded }
        XCTAssertEqual(model.notice, "No conversation yet. Send the first message below.")
        XCTAssertTrue(model.blocks.isEmpty)

        try record("first prompt").write(to: file, atomically: true, encoding: .utf8)
        try await until { model.blocks.contains { $0.text == "first prompt" } }
        XCTAssertEqual(model.blocks.map(\.text), ["first prompt"])
        XCTAssertNil(model.notice)

        // Appends to the file itself follow too.
        let handle = try FileHandle(forWritingTo: file)
        try handle.seekToEnd(); try handle.write(contentsOf: Data(record("second").utf8)); try handle.close()
        try await until { model.blocks.count == 2 }
        XCTAssertEqual(model.blocks.last?.text, "second")
    }

    /// /clear makes Claude Code write a new file: the model follows it when the folder changes.
    @MainActor
    func testANewConversationFileIsFollowed() async throws {
        let dir = try folder()
        defer { try? FileManager.default.removeItem(at: dir) }
        let first = dir.appendingPathComponent("one.jsonl")
        let second = dir.appendingPathComponent("two.jsonl")
        try record("old").write(to: first, atomically: true, encoding: .utf8)
        var current = first
        let model = SessionTranscript(tab: TabItem(name: "t"), provider: .claude, claudeFile: { current }, claudeFolder: { dir }, codexThread: { nil })
        try await until { model.blocks.count == 1 }
        XCTAssertEqual(model.blocks.first?.text, "old")

        current = second
        try record("fresh").write(to: second, atomically: true, encoding: .utf8)
        try await until { model.blocks.contains { $0.text == "fresh" } }
        XCTAssertTrue(model.blocks.contains { $0.kind == .note && $0.text == "New conversation" })
        XCTAssertEqual(model.blocks.last?.text, "fresh")
    }

    /// After /clear the new file is followed live too: appends to it show at once, not on the
    /// ten-second safety tick.
    @MainActor
    func testAppendsToTheNewConversationFileAfterClearFollowLive() async throws {
        let dir = try folder()
        defer { try? FileManager.default.removeItem(at: dir) }
        let first = dir.appendingPathComponent("one.jsonl")
        let second = dir.appendingPathComponent("two.jsonl")
        try record("old").write(to: first, atomically: true, encoding: .utf8)
        var current = first
        let model = SessionTranscript(tab: TabItem(name: "t"), provider: .claude, claudeFile: { current }, claudeFolder: { dir }, codexThread: { nil })
        try await until { model.blocks.count == 1 }
        XCTAssertEqual(model.blocks.first?.text, "old")

        current = second
        try record("fresh").write(to: second, atomically: true, encoding: .utf8)
        try await until { model.blocks.contains { $0.text == "fresh" } }
        XCTAssertEqual(model.blocks.last?.text, "fresh")

        let handle = try FileHandle(forWritingTo: second)
        try handle.seekToEnd(); try handle.write(contentsOf: Data(record("after clear").utf8)); try handle.close()
        try await until { model.blocks.contains { $0.text == "after clear" } }
        XCTAssertEqual(model.blocks.last?.text, "after clear", "an append to the new conversation file should show within 3 s")
    }

    /// A chat nothing showed while the session moved on switches when it comes on screen.
    @MainActor
    func testAChatThatWasAwaySwitchesWhenItIsShown() async throws {
        let dir = try folder()
        defer { try? FileManager.default.removeItem(at: dir) }
        let first = dir.appendingPathComponent("one.jsonl")
        let second = dir.appendingPathComponent("two.jsonl")
        try record("old").write(to: first, atomically: true, encoding: .utf8)
        var current = first, followed: [String] = []
        let model = SessionTranscript(tab: TabItem(name: "t"), provider: .claude, claudeFile: { current }, claudeFolder: { dir }, codexThread: { nil })
        model.onFollow = { followed.append($0) }
        try await until { model.blocks.count == 1 }
        model.pause()
        current = second
        try record("fresh").write(to: second, atomically: true, encoding: .utf8)
        model.resume()
        try await until { model.blocks.contains { $0.text == "fresh" } }
        XCTAssertEqual(model.blocks.last?.text, "fresh")
        XCTAssertEqual(followed, ["two"])
        model.pause()
    }

    /// Records as Claude Code writes them, each naming the one it follows. A copy, as /branch makes
    /// one, names the conversation it came from.
    private func record(_ id: String, after parent: String?, _ text: String, reply: Bool = false, copyOf: String? = nil) -> String {
        let place = #""uuid":"\#(id)","parentUuid":\#(parent.map { "\"\($0)\"" } ?? "null"),"timestamp":"2026-11-09T10:00:00.000Z""#
        let copy = copyOf.map { #","forkedFrom":{"sessionId":"\#($0)","messageUuid":"\#(id)"}"# } ?? ""
        let message = reply ? #""type":"assistant","message":{"id":"m-\#(id)","role":"assistant","content":[{"type":"text","text":"\#(text)"}]}"#
            : #""type":"user","message":{"role":"user","content":"\#(text)"}"#
        return "{\(place)\(copy),\(message)}\n"
    }

    /// A model on `one`, which holds a prompt and its answer.
    @MainActor
    private func conversation(in dir: URL, current: @escaping () -> URL) async throws -> SessionTranscript {
        try (record("p1", after: nil, "old") + record("r1", after: "p1", "answer", reply: true))
            .write(to: dir.appendingPathComponent("one.jsonl"), atomically: true, encoding: .utf8)
        let model = SessionTranscript(tab: TabItem(name: "t"), provider: .claude, claudeFile: { current() }, claudeFolder: { dir }, codexThread: { nil })
        try await until { model.blocks.count == 2 }
        return model
    }

    /// /branch copies the whole conversation into a new file: it's in view already, and only what
    /// comes after the copy is new.
    @MainActor
    func testABranchIsNotDrawnTwice() async throws {
        let dir = try folder()
        defer { try? FileManager.default.removeItem(at: dir) }
        var current = dir.appendingPathComponent("one.jsonl")
        let model = try await conversation(in: dir) { current }
        defer { model.pause() }

        current = dir.appendingPathComponent("two.jsonl")
        try (record("p1", after: nil, "old", copyOf: "one") + record("r1", after: "p1", "answer", reply: true, copyOf: "one")
             + #"{"type":"mode","mode":"normal"}"# + "\n" + record("p2", after: "r1", "new"))
            .write(to: current, atomically: true, encoding: .utf8)
        try await until { model.blocks.contains { $0.text == "new" } }
        XCTAssertEqual(model.blocks.map(\.text), ["old", "answer", "Branched from here", "new"])
    }

    /// Going back to an earlier conversation shows it below, though its records were read before.
    @MainActor
    func testAnEarlierConversationIsShownAgain() async throws {
        let dir = try folder()
        defer { try? FileManager.default.removeItem(at: dir) }
        let first = dir.appendingPathComponent("one.jsonl")
        var current = first
        let model = try await conversation(in: dir) { current }
        defer { model.pause() }
        model.ingest([["type": "attachment", "attachment": ["type": "goal_status", "met": false, "sentinel": true, "condition": "tests pass"]],
                      ["type": "assistant", "message": ["id": "u", "model": "claude-opus-5-6", "usage": ["input_tokens": 9000], "content": []]]])
        XCTAssertEqual([model.goal?.text, model.lastContext.map(String.init)], ["tests pass", "9000"])
        current = dir.appendingPathComponent("two.jsonl")
        try record("p2", after: nil, "elsewhere").write(to: current, atomically: true, encoding: .utf8)
        try await until { model.blocks.contains { $0.text == "elsewhere" } }
        XCTAssertNil(model.goal, "another conversation doesn't work towards it")
        XCTAssertNil(model.lastContext)

        current = first
        let handle = try FileHandle(forWritingTo: first)
        try handle.seekToEnd(); try handle.write(contentsOf: Data(record("p3", after: "r1", "back").utf8)); try handle.close()
        model.refreshClaudeDialog()
        try await until { model.blocks.contains { $0.text == "back" } }
        XCTAssertEqual(model.blocks.map(\.text), ["old", "answer", "New conversation", "elsewhere", "New conversation", "old", "answer", "back"])
    }

    /// Of a conversation of many megabytes only the end is read, and the chat says so.
    @MainActor
    func testALongConversationGoneBackToSaysThatItsStartIsMissing() async throws {
        let dir = try folder()
        defer { try? FileManager.default.removeItem(at: dir) }
        var current = dir.appendingPathComponent("one.jsonl")
        let model = try await conversation(in: dir) { current }
        defer { model.pause() }
        current = dir.appendingPathComponent("two.jsonl")
        let filler = #"{"type":"mode","mode":""# + String(repeating: "x", count: 100_000) + "\"}\n"
        try (record("p2", after: nil, "long ago") + String(repeating: filler, count: 50) + record("p3", after: "p2", "lately"))
            .write(to: current, atomically: true, encoding: .utf8)
        try await until { model.blocks.contains { $0.text == "lately" } }
        XCTAssertEqual(model.blocks.map(\.text), ["old", "answer", "New conversation. Its start isn’t shown", "lately"])
    }

    /// Claude Code takes a record out of the file by writing the rest of it again: what is in view
    /// isn't drawn a second time.
    @MainActor
    func testAFileWrittenAgainIsNotDrawnTwice() async throws {
        let dir = try folder()
        defer { try? FileManager.default.removeItem(at: dir) }
        let file = dir.appendingPathComponent("one.jsonl")
        let model = try await conversation(in: dir) { file }
        defer { model.pause() }
        // The answer goes: the file is shorter than what was read of it.
        let handle = try FileHandle(forWritingTo: file)
        try handle.truncate(atOffset: 0); try handle.write(contentsOf: Data(record("p1", after: nil, "old").utf8))
        try await Task.sleep(for: .milliseconds(200))
        try handle.write(contentsOf: Data(record("r2", after: "p1", "again", reply: true).utf8)); try handle.close()
        try await until { model.blocks.count > 2 }
        XCTAssertEqual(model.blocks.map(\.text), ["old", "answer", "again"])
    }

    /// A subagent's own transcript view follows its file.
    @MainActor
    func testASubagentTranscriptFollowsItsFile() async throws {
        let dir = try folder()
        defer { try? FileManager.default.removeItem(at: dir) }
        let file = dir.appendingPathComponent("agent.jsonl")
        try record("Audit the parser").write(to: file, atomically: true, encoding: .utf8)
        let transcript = AgentTranscript(url: file)
        try await until { transcript.entries.count == 1 }
        let handle = try FileHandle(forWritingTo: file)
        try handle.seekToEnd()
        try handle.write(contentsOf: Data((#"{"type":"assistant","message":{"content":[{"type":"text","text":"Looking."}]}}"# + "\n").utf8))
        try handle.close()
        try await until { transcript.entries.count == 2 }
        XCTAssertEqual(transcript.entries.last?.title, "Looking.")
    }
}
