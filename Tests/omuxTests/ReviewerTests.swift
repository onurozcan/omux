import XCTest
import OmuxCore
@testable import omux

final class ReviewerTests: XCTestCase {
    func testAReviewerCanOnlyRead() {
        XCTAssertEqual(Reviewer.arguments(for: .claude), ["claude", "-p", "--tools", "Read,Grep,Glob", "--permission-mode", "dontAsk"])
        XCTAssertEqual(Reviewer.arguments(for: .codex), ["codex", "exec", "--sandbox", "read-only", "-"])
    }

    func testFailureLeadsWithItsReason() {
        // What Codex prints when it is out of usage: the prompt echoed, start-up logs, the reason last.
        let printed = "Finish with OMUX SUMMARY followed by a short summary of results.\n2026-12-18T09:41:29Z ERROR rmcp::transport::worker: worker quit\nhook: SessionStart\nERROR: You've hit your usage limit.\nERROR: You've hit your usage limit.\n\n"
        let text = Reviewer.failure(status: 1, error: printed, out: "")
        XCTAssertTrue(text.hasPrefix("Exit 1: ERROR: You've hit your usage limit.\n\n"), text)
        XCTAssertTrue(text.contains("rmcp::transport"))
        // No line that names an error: the result's last line, else the last thing said.
        XCTAssertTrue(Reviewer.failure(status: 1, error: "warning: slow start\n", out: "Credit balance is too low\n").hasPrefix("Exit 1: Credit balance is too low\n\n"))
        XCTAssertTrue(Reviewer.failure(status: 7, error: "test-error\n", out: "").hasPrefix("Exit 7: test-error\n\n"))
        XCTAssertTrue(Reviewer.failure(status: 2, error: "", out: "").hasPrefix("Exit 2\n\n"))
        XCTAssertTrue(Reviewer.failure(status: 0, error: "", out: " \n").hasPrefix("Exit 0: the command printed no result\n\n"))
    }

    /// The prompt goes in through the pipe and is never read as a command.
    func testThePromptIsHandedOverAndAFailureSaysWhy() throws {
        let fm = FileManager.default
        let folder = fm.temporaryDirectory.appendingPathComponent("reviewer-" + UUID().uuidString)
        try fm.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: folder) }
        for (name, script) in ["codex": "/bin/cat", "claude": "echo test-error >&2; exit 7"] {
            let file = folder.appendingPathComponent(name)
            try ("#!/bin/sh\n" + script + "\n").write(to: file, atomically: true, encoding: .utf8)
            try fm.setAttributes([.posixPermissions: 0o700], ofItemAtPath: file.path)
        }
        let prompt = "Reference $(exit 99)\n" + String(repeating: "line\n", count: 20_000)
        let read = Reviewer.run(prompt, with: .codex, in: folder.path, searchPath: folder.path, timeout: 20)
        XCTAssertTrue(read.ok, read.text)
        XCTAssertEqual(read.text, String(prompt.suffix(80_000)))
        let failed = Reviewer.run("Look", with: .claude, in: folder.path, searchPath: folder.path, timeout: 20)
        XCTAssertFalse(failed.ok)
        XCTAssertTrue(failed.text.hasPrefix("Exit 7: test-error\n\n"), failed.text)
        XCTAssertFalse(Reviewer.run(String(repeating: "a", count: 120_000), with: .codex, in: folder.path, searchPath: folder.path).ok)
        XCTAssertFalse(Reviewer.run("a\0b", with: .codex, in: folder.path, searchPath: folder.path).ok)
    }
}
