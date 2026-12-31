import XCTest
import OmuxCore
@testable import omux

final class SessionReviewTests: XCTestCase {
    private let answer = #"""
    I looked at {the code}. Here it is:
    ```json
    {"summary": "Works, with one\nbug.", "findings": [
      {"file": "./a.txt", "line": 2, "severity": "low", "title": "Typo", "detail": "Says {hi}."},
      {"file": "b.swift", "line": "14", "severity": "P1", "title": "Crash\u001b[31m on empty", "detail": "Index out of range.\nCheck first."},
      {"title": "", "detail": ""},
      {"severity": "odd", "title": "No place", "line": 0}
    ]}
    ```
    That is all {really}.
    """#

    func testFindingsAreReadFromWhereverTheyStand() throws {
        let result = try XCTUnwrap(ReviewReport.parse(answer))
        XCTAssertEqual(result.summary, "Works, with one bug.")
        XCTAssertEqual(result.findings.map(\.title), ["Crash[31m on empty", "No place", "Typo"])
        XCTAssertEqual(result.findings.map(\.severity), [.high, .medium, .low])
        XCTAssertEqual(result.findings.map(\.place), ["b.swift:14", nil, "a.txt:2"])
        XCTAssertEqual(result.findings[0].detail, "Index out of range. Check first.")
        XCTAssertEqual(ReviewReport.parse(#"{"summary":"Fine","findings":[]}"#)?.findings, [])
        XCTAssertNil(ReviewReport.parse("Looks good to me."))
        XCTAssertNil(ReviewReport.parse(#"The "findings" are {many}"#))
        XCTAssertNil(ReviewReport.parse(#"{"findings": "none"}"#))
    }

    func testALongAnswerFullOfBracesIsReadQuickly() {
        let text = String(repeating: "{ a: { b } }\n", count: 6000)
        let start = Date()
        XCTAssertNil(ReviewReport.parse(text + #""findings""# + text))
        XCTAssertEqual(ReviewReport.parse(text + #"{"findings":[{"title":"One"}]}"#)?.findings.count, 1)
        XCTAssertLessThan(Date().timeIntervalSince(start), 3)
    }

    func testTheMessageSaysToCheckFirst() throws {
        let findings = try XCTUnwrap(ReviewReport.parse(answer)).findings
        let message = ReviewReport.message(Array(findings.prefix(2)), from: "Codex")
        XCTAssertTrue(message.hasPrefix("Codex reviewed your changes and found these 2 points. Check each one"))
        XCTAssertTrue(message.contains("1. [high] b.swift:14: Crash[31m on empty\n   Index out of range. Check first."))
        XCTAssertTrue(message.hasSuffix("2. [medium] No place"))
        XCTAssertEqual(ReviewReport.reviewer(for: .codex), .claude)
        XCTAssertEqual(ReviewReport.reviewer(for: .claude), .codex)
        XCTAssertEqual(ReviewReport.reviewer(for: .gemini), .codex)
    }

    private func repository() throws -> String {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("review-" + UUID().uuidString).resolvingSymlinksInPath().path
        try FileManager.default.createDirectory(atPath: folder, withIntermediateDirectories: true)
        addTeardownBlock { try? FileManager.default.removeItem(atPath: folder) }
        try "one\n".write(toFile: folder + "/a.txt", atomically: true, encoding: .utf8)
        for arguments in [["init", "-q", "-b", "main"], ["add", "."], ["-c", "user.name=t", "-c", "user.email=t@t", "commit", "-qm", "first"]] {
            XCTAssertTrue(Git.run(arguments, in: folder).ok)
        }
        return folder
    }

    @MainActor
    private func wait(_ reviews: SessionReviews, _ id: UUID) async throws {
        for _ in 0..<200 where reviews.reviews[id]?.state == .running { try await Task.sleep(for: .milliseconds(20)) }
    }

    @MainActor
    func testAReviewGoesToTheOtherAgentAndItsFindingsToTheSession() async throws {
        let folder = try repository(), id = UUID(), reviews = SessionReviews()
        try "one\ntwo\n".write(toFile: folder + "/a.txt", atomically: true, encoding: .utf8)
        try "new\n".write(toFile: folder + "/b.txt", atomically: true, encoding: .utf8)
        let asked = Asked()
        let reply = answer
        reviews.run = { reviewer, prompt, folder, _ in
            asked.set(reviewer, prompt, folder)
            return Reviewer.Reply(ok: true, text: reply)
        }
        reviews.start(id, folder: folder, worktree: nil, provider: .claude, task: "Add a line")
        XCTAssertEqual(reviews.reviews[id]?.state, .running)
        try await wait(reviews, id)
        let (reviewer, prompt, place) = asked.value
        XCTAssertEqual(reviewer, .codex)
        XCTAssertEqual(place, folder)
        XCTAssertTrue(prompt.contains("+two"))
        XCTAssertTrue(prompt.contains("<new-files-not-in-the-patch>\nb.txt"))
        XCTAssertTrue(prompt.contains("Add a line"))
        XCTAssertEqual(reviews.reviews[id]?.findings.count, 3)
        XCTAssertEqual(Changes.shared.reviewFindings[id]?["b.swift:14"], "Crash[31m on empty. Index out of range. Check first.")

        let typo = try XCTUnwrap(reviews.reviews[id]?.findings.last)
        reviews.toggle(typo, of: id)
        let deliver = Changes.shared.deliver
        defer { Changes.shared.deliver = deliver }
        var sent = "", takes = false
        Changes.shared.deliver = { text, tab, done in XCTAssertEqual(tab, id); sent = text; done(takes) }
        reviews.send(id)
        XCTAssertNotNil(reviews.reviews[id], "kept when the agent didn't take it")
        takes = true
        reviews.send(id)
        XCTAssertFalse(sent.contains("Typo"))
        XCTAssertTrue(sent.contains("Crash"))
        XCTAssertNil(reviews.reviews[id])
        XCTAssertNil(Changes.shared.reviewFindings[id])
    }

    @MainActor
    func testAReviewThatFailsOrIsStoppedSaysSo() async throws {
        let folder = try repository(), id = UUID(), reviews = SessionReviews()
        reviews.run = { _, _, _, _ in XCTFail("nothing to review"); return Reviewer.Reply(ok: false, text: "") }
        reviews.start(id, folder: folder, worktree: nil, provider: .codex, task: "")
        try await wait(reviews, id)
        XCTAssertEqual(reviews.reviews[id]?.state, .failed("There are no changes to review."))

        try "two\n".write(toFile: folder + "/a.txt", atomically: true, encoding: .utf8)
        reviews.run = { _, _, _, _ in Reviewer.Reply(ok: false, text: "Exit 127: env: claude: No such file or directory\n\nmore") }
        reviews.start(id, folder: folder, worktree: nil, provider: .codex, task: "")
        try await wait(reviews, id)
        XCTAssertEqual(reviews.reviews[id]?.state, .failed("Claude Code isn't installed on this Mac."))

        let stopped = expectation(description: "the reviewer is ended")
        reviews.run = { _, _, _, began in
            let process = Process()
            process.executableURL = URL(fileURLWithPath: "/bin/sleep")
            process.arguments = ["30"]
            began(process)
            let result = ChildProcess.run(process, timeout: 30)
            XCTAssertNotEqual(result.status, 0)
            stopped.fulfill()
            return Reviewer.Reply(ok: false, text: "ended")
        }
        reviews.start(id, folder: folder, worktree: nil, provider: .codex, task: "")
        try await Task.sleep(for: .milliseconds(300))
        reviews.dismiss(id)
        await fulfillment(of: [stopped], timeout: 5)
        XCTAssertNil(reviews.reviews[id])
    }

    func testBothAgentsGetTheirOwnBranch() {
        XCTAssertEqual(CompareAgents.title(of: "\n  Fix the login page\nand more"), "Fix the login page")
        XCTAssertEqual(CompareAgents.title(of: "Make the settings window remember where it was last time"), "Make the settings window remember where")
        XCTAssertEqual(CompareAgents.branches(for: "Fix the login/page!", taken: []), ["fix-the-login-page-claude", "fix-the-login-page-codex"])
        XCTAssertEqual(CompareAgents.branches(for: "Fix", taken: ["fix-codex"]), ["fix-2-claude", "fix-2-codex"])
        XCTAssertEqual(CompareAgents.branches(for: "???", taken: []), ["compare-claude", "compare-codex"])
    }

    func testTheLinkBetweenComparedSessionsIsKept() throws {
        var tab = TabItem(name: "One")
        XCTAssertNil(tab.comparison)
        tab.comparison = UUID()
        XCTAssertEqual(try JSONDecoder().decode(TabItem.self, from: JSONEncoder().encode(tab)).comparison, tab.comparison)
    }
}

private final class Asked: @unchecked Sendable {
    private let lock = NSLock()
    private var stored: (SessionProvider, String, String) = (.shell, "", "")
    func set(_ a: SessionProvider, _ b: String, _ c: String) { lock.withLock { stored = (a, b, c) } }
    var value: (SessionProvider, String, String) { lock.withLock { stored } }
}
