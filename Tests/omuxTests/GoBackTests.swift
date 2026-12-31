import XCTest
@testable import OmuxCore

/// Reading what an agent did since a message, and the shortened copy of the conversation.
final class GoBackTests: XCTestCase {
    private var folder: URL!
    private let old = "11111111-0000-4000-8000-000000000001", new = "22222222-0000-4000-8000-000000000002"

    override func setUpWithError() throws {
        folder = FileManager.default.temporaryDirectory.appendingPathComponent("omux-back-\(UUID().uuidString)/projects/-work")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    }
    override func tearDownWithError() throws { try? FileManager.default.removeItem(at: folder.deletingLastPathComponent().deletingLastPathComponent()) }

    /// A record as Claude Code writes it. `minute` tells when.
    private func record(_ type: String, _ id: String, after parent: String?, _ minute: Int, _ more: [String: Any] = [:]) -> [String: Any] {
        ["parentUuid": parent ?? NSNull(), "isSidechain": false, "type": type, "uuid": id, "sessionId": old, "timestamp": String(format: "2026-12-30T10:%02d:00.000Z", minute)].merging(more) { $1 }
    }
    private func said(_ text: String) -> [String: Any] { ["message": ["role": "user", "content": text]] }
    private func call(_ id: String, _ command: String) -> [String: Any] {
        ["message": ["role": "assistant", "content": [["type": "tool_use", "id": id, "name": "Bash", "input": ["command": command]]]]]
    }
    private func wrote(_ path: String, _ text: String) -> [String: Any] {
        ["message": ["role": "user", "content": [["type": "tool_result", "tool_use_id": "t", "content": "ok"]]],
         "toolUseResult": ["type": "create", "filePath": path, "content": text, "structuredPatch": [], "originalFile": NSNull()]]
    }
    private func write(_ records: [[String: Any]], to url: URL) throws {
        let lines = try records.map { String(decoding: try JSONSerialization.data(withJSONObject: $0, options: [.withoutEscapingSlashes]), as: UTF8.self) }
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try (lines.joined(separator: "\n") + "\n").write(to: url, atomically: true, encoding: .utf8)
    }
    private func read(_ url: URL) throws -> [[String: Any]] {
        try String(contentsOf: url, encoding: .utf8).split(separator: "\n").map { try JSONSerialization.jsonObject(with: Data($0.utf8)) as! [String: Any] }
    }
    private func path(_ edit: FileEdit) -> String { edit.path }

    private func conversation() throws -> URL {
        let file = folder.appendingPathComponent("\(old).jsonl")
        try write([
            ["type": "mode", "mode": "default", "sessionId": old],
            record("attachment", "hook", after: nil, 0),
            record("user", "one", after: "hook", 1, said("First")),
            record("user", "one-a", after: "one", 2, wrote("/work/a", "a\n")),
            record("assistant", "one-b", after: "one-a", 3, ["message": ["role": "assistant", "content": [["type": "text", "text": "Saved to /x/\(old)/tool-results/1.txt"]]]]),
            ["type": "last-prompt", "lastPrompt": "First", "leafUuid": "one-b", "sessionId": old],
            ["type": "queue-operation", "operation": "enqueue", "content": "Second", "timestamp": "2026-12-30T10:04:00.000Z", "sessionId": old],
            record("user", "two", after: "one-b", 5, said("Second")),
            record("assistant", "two-a", after: "two", 6, call("c1", "npm install clsx")),
            record("user", "two-b", after: "two-a", 7, ["message": ["content": [["type": "tool_result", "tool_use_id": "c1", "content": "added", "is_error": false]]]]),
            record("user", "two-c", after: "two-b", 10, wrote("/work/b", "b\n")),
            record("assistant", "two-d", after: "two-c", 11, call("c2", "git status && ls -la 2>/dev/null | head -5")),
            record("assistant", "two-e", after: "two-d", 12, call("c3", "rm -rf dist")),
            record("user", "two-f", after: "two-e", 13, ["message": ["content": [["type": "tool_result", "tool_use_id": "c3", "content": "The user doesn't want to proceed with this tool use.", "is_error": true]]]]),
        ], to: file)
        let agents = folder.appendingPathComponent("\(old)/subagents")
        try write([record("user", "s1", after: nil, 2, said("Look")), record("user", "s2", after: "s1", 3, wrote("/work/early", "e\n"))], to: agents.appendingPathComponent("agent-a.jsonl"))
        try write([record("user", "s3", after: nil, 8, said("Do")), record("user", "s4", after: "s3", 9, wrote("/work/c", "c\n"))], to: agents.appendingPathComponent("run/agent-b.jsonl"))
        try write([["agentType": "Explore"]], to: agents.appendingPathComponent("run/agent-b.meta.json"))
        try write([["x": 1]], to: folder.deletingLastPathComponent().deletingLastPathComponent().appendingPathComponent("file-history/\(old)/abc@v1"))
        return file
    }

    func testWhatHappenedSinceAMessage() throws {
        let file = try conversation()
        let second = try XCTUnwrap(ClaudeGoBack.since("two", in: file))
        XCTAssertEqual(second.edits.map(path), ["/work/c", "/work/b"], "In the order it happened, a subagent's too")
        XCTAssertEqual(second.commands, ["npm install clsx"], "Neither what only looks nor what was turned down")
        XCTAssertEqual(second.before, "one-b")
        let first = try XCTUnwrap(ClaudeGoBack.since("one", in: file))
        XCTAssertEqual(first.edits.map(path), ["/work/a", "/work/early", "/work/c", "/work/b"])
        XCTAssertNil(try ClaudeGoBack.since("nowhere", in: file))
    }

    /// A conversation can be hundreds of megabytes long, and what is gone back to is near its end.
    func testLinesAreFoundFromTheEnd() throws {
        let file = folder.appendingPathComponent("lines")
        let lines = ["zero", "one key and more", "two", "three key", "four, which is much longer than a piece of the file", ""]
        try lines.joined(separator: "\n").write(to: file, atomically: true, encoding: .utf8)
        func start(_ index: Int) -> UInt64 { UInt64(lines[..<index].reduce(0) { $0 + $1.utf8.count + 1 }) }
        // However the pieces lie, also with the text or its line across two of them.
        for piece in UInt64(1)...90 {
            XCTAssertEqual(try ClaudeGoBack.lineStart(of: Array("key".utf8), in: file, piece: piece), start(3), "piece \(piece)")
            XCTAssertEqual(try ClaudeGoBack.lineStart(of: Array("key and".utf8), in: file, piece: piece), start(1), "piece \(piece)")
            XCTAssertEqual(try ClaudeGoBack.lineStart(of: Array("zer".utf8), in: file, piece: piece), 0, "piece \(piece)")
            XCTAssertEqual(try ClaudeGoBack.lineStart(of: Array("piece of".utf8), in: file, piece: piece), start(4), "piece \(piece)")
            XCTAssertNil(try ClaudeGoBack.lineStart(of: Array("nowhere".utf8), in: file, piece: piece))
        }
        try Data().write(to: file)
        XCTAssertNil(try ClaudeGoBack.lineStart(of: Array("key".utf8), in: file))
    }

    /// A later record can hold the message with its ID inside: that isn't the message.
    func testAQuotedMessageIsNotTheMessage() throws {
        let file = try conversation(), handle = try FileHandle(forWritingTo: file)
        try handle.seekToEnd()
        let quote = try JSONSerialization.data(withJSONObject: ["type": "progress", "data": ["message": ["uuid": "two", "type": "user"]]])
        XCTAssertTrue(String(decoding: quote, as: UTF8.self).contains("\"uuid\":\"two\""))
        try handle.write(contentsOf: quote + Data("\n".utf8))
        try handle.close()
        let second = try XCTUnwrap(ClaudeGoBack.since("two", in: file))
        XCTAssertEqual(second.before, "one-b")
        XCTAssertEqual(second.edits.map(path), ["/work/c", "/work/b"])
    }

    /// Claude Code records a path as the agent wrote it: from its folder, or from home.
    func testFilesNamedFromTheAgentsFolder() {
        func path(_ name: String) -> String? { FileEdit.claude(wrote(name, "x").merging(["cwd": "/work/app"]) { $1 })?.path }
        XCTAssertEqual(path("src/a.ts"), "/work/app/src/a.ts")
        XCTAssertEqual(path("./src/../a.ts"), "/work/app/a.ts")
        XCTAssertEqual(path("../b.ts"), "/work/b.ts")
        XCTAssertEqual(path("/work/c.ts"), "/work/c.ts")
        XCTAssertEqual(path("~/d.ts"), NSHomeDirectory() + "/d.ts")
    }

    func testTheCopyEndsBeforeTheMessage() throws {
        let file = try conversation(), before = try Data(contentsOf: file)
        let second = try XCTUnwrap(ClaudeGoBack.since("two", in: file))
        let copy = try XCTUnwrap(ClaudeGoBack.copy(file, through: second.before, before: second.time, as: new))
        XCTAssertEqual(copy.lastPathComponent, "\(new).jsonl")
        let records = try read(copy)
        XCTAssertEqual(records.compactMap { $0["uuid"] as? String }, ["hook", "one", "one-a", "one-b"])
        XCTAssertEqual(records.last?["uuid"] as? String, "one-b", "Nothing of what was queued after it")
        let text = try String(contentsOf: copy, encoding: .utf8)
        XCTAssertFalse(text.contains(old))
        XCTAssertTrue(text.contains("/x/\(new)/tool-results/1.txt"))
        let own = folder.appendingPathComponent(new)
        XCTAssertTrue(FileManager.default.fileExists(atPath: own.appendingPathComponent("subagents/agent-a.jsonl").path))
        XCTAssertFalse(FileManager.default.fileExists(atPath: own.appendingPathComponent("subagents/run/agent-b.jsonl").path), "It started later")
        XCTAssertTrue(FileManager.default.fileExists(atPath: folder.deletingLastPathComponent().deletingLastPathComponent().appendingPathComponent("file-history/\(new)/abc@v1").path))
        XCTAssertEqual(try Data(contentsOf: file), before, "The conversation itself stays as it is")
    }

    func testTheFirstMessageStartsANewConversation() throws {
        let file = try conversation()
        let first = try XCTUnwrap(ClaudeGoBack.since("one", in: file))
        XCTAssertNil(try ClaudeGoBack.copy(file, through: first.before, before: first.time, as: new), "Only a hook spoke before it")
        XCTAssertNil(try ClaudeGoBack.copy(file, through: nil, before: "", as: new))
        XCTAssertThrowsError(try ClaudeGoBack.copy(file, through: "nowhere", before: "", as: new))
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: folder.path).sorted(), [old, "\(old).jsonl"], "And nothing is left behind")
    }

    func testLongLinesAndLongFiles() throws {
        let file = folder.appendingPathComponent("\(old).jsonl"), long = String(repeating: "x \(old) ", count: 60_000)
        try write([record("user", "one", after: nil, 1, said(long)), record("assistant", "one-a", after: "one", 2, ["message": ["content": long]]),
                   record("user", "two", after: "one-a", 3, said("Second"))], to: file)
        let second = try XCTUnwrap(ClaudeGoBack.since("two", in: file))
        let copy = try XCTUnwrap(ClaudeGoBack.copy(file, through: second.before, before: second.time, as: new))
        XCTAssertEqual((try read(copy).last?["message"] as? [String: Any])?["content"] as? String, long.replacingOccurrences(of: old, with: new))
    }

    func testCommandsThatOnlyLook() {
        for command in ["ls -la", "cd src && rg foo | head -20", "git diff --stat; git log -3", "FOO=1 npm test -- --run", "npm run build 2>&1 | tail -5", "sed -n 1,20p a.ts", "find . -name '*.ts'",
                        "swift build", "npx tsc --noEmit", "cat a > /dev/null"] {
            XCTAssertTrue(SinceMessage.onlyLooks(command), command)
        }
        for command in ["npm install clsx", "echo hi > a.txt", "rm -rf dist", "sed -i '' s/a/b/ a.ts", "find . -name '*.o' -delete", "git checkout -- a", "ls && mv a b", "npm run migrate", "python3 fix.py",
                        "perl -pi -e s/a/b/ x"] {
            XCTAssertFalse(SinceMessage.onlyLooks(command), command)
        }
    }

    func testCodexTurns() throws {
        func change(_ path: String) -> [String: Any] { ["path": path, "kind": ["type": "add"], "diff": "x\n"] }
        let items: [[String: Any]] = [
            ["id": "1", "type": "userMessage", "turnId": "t1", "startedAtMs": 1.0],
            ["id": "2", "type": "fileChange", "turnId": "t1", "status": "completed", "changes": [change("/a")], "completedAtMs": 2.0],
            ["id": "3", "type": "userMessage", "turnId": "t2", "startedAtMs": 10.0],
            ["id": "4", "type": "commandExecution", "turnId": "t2", "status": "completed", "command": "/bin/zsh -lc 'npm install clsx'", "commandActions": [["type": "unknown"]], "completedAtMs": 11.0],
            ["id": "5", "type": "commandExecution", "turnId": "t2", "status": "completed", "command": "/bin/zsh -lc 'cat a'", "commandActions": [["type": "read"]], "completedAtMs": 12.0],
            ["id": "6", "type": "subAgentActivity", "turnId": "t2", "kind": "started", "agentThreadId": "child", "startedAtMs": 12.0],
            ["id": "7", "type": "fileChange", "turnId": "t2", "status": "declined", "changes": [change("/no")], "completedAtMs": 13.0],
            ["id": "8", "type": "fileChange", "turnId": "t2", "status": "completed", "changes": [change("/b")], "completedAtMs": 20.0],
        ]
        let child: [[String: Any]] = [["id": "c", "type": "fileChange", "turnId": "x", "status": "completed", "changes": [change("/child")], "completedAtMs": 15.0]]
        XCTAssertEqual(CodexGoBack.agents(in: items), ["child"])
        let second = try XCTUnwrap(CodexGoBack.since("t2", items: items, agents: [child]))
        XCTAssertEqual(second.edits.map(path), ["/child", "/b"])
        XCTAssertEqual(second.commands, ["npm install clsx"])
        XCTAssertEqual(second.before, "t1")
        XCTAssertNil(try XCTUnwrap(CodexGoBack.since("t1", items: items)).before)
        XCTAssertNil(CodexGoBack.since("t3", items: items))
    }
}
