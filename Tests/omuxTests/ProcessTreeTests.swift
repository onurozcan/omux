import XCTest
@testable import omux
@testable import OmuxCore

/// The processes under a session's shell, and the conversation found through them.
final class ProcessTreeTests: XCTestCase {
    func testTheFolderAProcessWorksIn() throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("omux folder ü \(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let child = Process()
        child.executableURL = URL(fileURLWithPath: "/bin/sleep")
        child.arguments = ["20"]
        child.currentDirectoryURL = folder
        try child.run()
        defer { child.terminate() }
        let found = try XCTUnwrap(ProcessTree.folder(of: child.processIdentifier))
        XCTAssertEqual((found as NSString).resolvingSymlinksInPath, (folder.path as NSString).resolvingSymlinksInPath)
        XCTAssertNil(ProcessTree.folder(of: 0))
    }

    func testFindsEveryProcessUnderAShell() async throws {
        let shell = Process()
        shell.executableURL = URL(fileURLWithPath: "/bin/bash")
        // A child with a child of its own.
        shell.arguments = ["-c", "/bin/bash -c '/bin/sleep 20; true' & wait"]
        try shell.run()
        let pid = shell.processIdentifier
        var under: [pid_t] = []
        defer { for pid in under { kill(pid, SIGTERM) }; shell.terminate() }
        for _ in 0..<100 where !under.contains(where: { ProcessTree.name(of: $0) == "sleep" }) {
            try await Task.sleep(for: .milliseconds(50))
            under = ProcessTree.descendants(of: pid)
        }
        XCTAssertEqual(under.compactMap(ProcessTree.name(of:)), ["bash", "sleep"], "parents come before their children")
        XCTAssertEqual(ProcessTree.children(of: pid), [under[0]])
        XCTAssertTrue(ProcessTree.hasChild(pid))
        XCTAssertFalse(ProcessTree.hasChild(under[1]))
        XCTAssertFalse(ProcessTree.runsAgent(under: pid))
        XCTAssertNotNil(ProcessTree.startTime(of: pid))
        let looked = await ProcessTree.look { ProcessTree.descendants(of: pid) }
        XCTAssertEqual(looked, under)
    }

    func testAShellThatHasNotStartedHasNothingUnderIt() {
        for pid: pid_t in [0, -1] {
            XCTAssertTrue(ProcessTree.children(of: pid).isEmpty)
            XCTAssertFalse(ProcessTree.hasChild(pid))
            XCTAssertTrue(ClaudeProcesses.shared.sessions(under: pid).isEmpty)
        }
    }

    /// /clear and /resume put the session on another file; the look for it is made off the main actor.
    @MainActor func testTheTranscriptFollowsAConversationFoundInTheBackground() async throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("omux-follow-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        func record(_ text: String) throws -> URL {
            let url = folder.appendingPathComponent(UUID().uuidString + ".jsonl")
            try Data(#"{"type":"user","uuid":"\#(UUID().uuidString)","timestamp":"2026-12-24T10:00:00.000Z","message":{"role":"user","content":"\#(text)"}}"#.utf8 + [10]).write(to: url)
            return url
        }
        let first = try record("the first conversation"), second = try record("the second conversation")
        var now = first
        let model = SessionTranscript(tabID: UUID(), provider: .claude, claudeFile: { first }, findClaudeFile: { now }, codexThread: { nil })
        defer { model.pause() }
        func shows(_ text: String) async -> Bool {
            for _ in 0..<100 {
                if model.blocks.contains(where: { $0.text == text }) { return true }
                try? await Task.sleep(for: .milliseconds(30))
            }
            return false
        }
        let opened = await shows("the first conversation")
        XCTAssertTrue(opened)
        now = second
        model.refreshClaudeDialog()
        let followed = await shows("the second conversation")
        XCTAssertTrue(followed)
    }

    func testRowsLoseTheSpacesThatFillThem() {
        XCTAssertEqual(TermView.trimmingEnd("  ❯ npm test   "), "  ❯ npm test")
        XCTAssertEqual(TermView.trimmingEnd("é 👩‍💻  "), "é 👩‍💻")
        XCTAssertEqual(TermView.trimmingEnd("full"), "full")
        XCTAssertEqual(TermView.trimmingEnd("     "), "")
        XCTAssertEqual(TermView.trimmingEnd(""), "")
        XCTAssertEqual(TermView.trimmingEnd("a\u{a0} "), "a\u{a0}", "only the terminal's own fill goes")
    }

    /// In a project new to Claude Code there is no folder to watch: the conversation is looked
    /// for while the agent works, and read as soon as it is there.
    @MainActor
    func testTheFirstConversationOfAProjectIsFoundWhileTheAgentWorks() async throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("omux-first-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: folder) }
        let file = folder.appendingPathComponent("a.jsonl")
        let there = { FileManager.default.fileExists(atPath: file.path) ? file : nil }
        let model = SessionTranscript(tabID: UUID(), provider: .claude, claudeFile: there, findClaudeFile: { there() }, codexThread: { nil })
        model.resume()
        await model.findFirstRecord()
        XCTAssertTrue(model.blocks.isEmpty)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try Data((#"{"type":"user","message":{"role":"user","content":"Hello"},"timestamp":"2026-12-28T10:00:00.000Z"}"# + "\n").utf8).write(to: file)
        await model.findFirstRecord()
        for _ in 0..<100 where model.blocks.isEmpty { try await Task.sleep(for: .milliseconds(20)) }
        XCTAssertEqual(model.blocks.first?.text, "Hello")
        model.pause()
    }
}
