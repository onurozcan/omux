import XCTest
@testable import omux
@testable import OmuxCore

/// The card that commits what a session did.
@MainActor
final class CommitDraftTests: XCTestCase {
    private var root = ""

    override func setUp() async throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("omux-draft-" + UUID().uuidString)
        try FileManager.default.createDirectory(at: folder.appendingPathComponent("src"), withIntermediateDirectories: true)
        root = folder.path
        for args in [["init", "-q", "-b", "main"], ["config", "user.email", "test@example.com"], ["config", "user.name", "Test"], ["config", "commit.gpgsign", "false"]] { Git.run(args, in: root) }
        try write("src/a.ts", "one\n"); try write("todo.md", "one\n")
        Git.run(["add", "-A"], in: root); Git.run(["commit", "-q", "-m", "First"], in: root)
    }

    override func tearDown() async throws { try? FileManager.default.removeItem(atPath: root) }

    private func write(_ name: String, _ text: String, at date: Date? = nil) throws {
        let path = root + "/" + name
        try text.write(toFile: path, atomically: true, encoding: .utf8)
        if let date { try FileManager.default.setAttributes([.modificationDate: date], ofItemAtPath: path) }
    }

    private func until(_ done: () -> Bool) async throws {
        for _ in 0..<300 where !done() { try await Task.sleep(for: .milliseconds(20)) }
        XCTAssertTrue(done())
    }

    private func draft(_ session: CommitDraft.Session) -> CommitDraft { CommitDraft(tabID: UUID(), folder: root, session: session) }

    func testTheSessionsOwnFilesAreTicked() async throws {
        let now = Date(), earlier = now.addingTimeInterval(-3600)
        try write("src/a.ts", "two\n", at: earlier); try write("todo.md", "two\n", at: earlier); try write("lock", "x\n", at: now)
        let draft = draft(.init(known: true, edited: [root + "/src/a.ts"], spans: [now.addingTimeInterval(-60)...now.addingTimeInterval(5)], titles: ["First", "Keep people signed in"]))
        await draft.look()
        XCTAssertEqual(draft.chosen.map(\.path), ["lock", "src/a.ts"])
        XCTAssertEqual(draft.strangers, ["todo.md": "changed outside this session"])
        XCTAssertEqual(draft.title, "Keep people signed in", "A title that was used already isn't offered again")
        XCTAssertTrue(draft.ready)

        // Looking again keeps what was ticked by hand, and takes in what the session does next.
        draft.toggle(draft.files.first { $0.path == "lock" }!); draft.title = "Mine"
        try write("src/b.ts", "new\n")
        draft.goesOn(.init(known: true, edited: [root + "/src/a.ts", "src/b.ts"], spans: [now.addingTimeInterval(-60)...now.addingTimeInterval(5)]))
        await draft.look()
        XCTAssertEqual(draft.chosen.map(\.path), ["src/a.ts", "src/b.ts"])
        XCTAssertEqual(draft.title, "Mine")
    }

    func testAShellSaysNothingOfWhatIsWhose() async throws {
        try write("todo.md", "two\n")
        let draft = draft(.init())
        await draft.look()
        XCTAssertEqual(draft.chosen.map(\.path), ["todo.md"])
        XCTAssertEqual(draft.strangers, [:])
        XCTAssertFalse(draft.ready, "Without a message")
        draft.toggleAll()
        XCTAssertEqual(draft.chosen, [])
    }

    func testCommitAndUndo() async throws {
        try write("src/a.ts", "two\n"); try write("todo.md", "two\n")
        let draft = draft(.init(known: true, edited: [root + "/src/a.ts"], titles: ["Two"]))
        await draft.look()
        draft.branching = true
        XCTAssertEqual(draft.branch, "two")
        draft.commit()
        XCTAssertEqual(draft.step, .committing)
        try await until { draft.step.commit != nil }
        XCTAssertEqual(draft.step.commit?.branch, "two")
        XCTAssertEqual(Git.run(["show", "--name-only", "--format=%s"], in: root).out, "Two\n\nsrc/a.ts\n")
        draft.undo()
        try await until { draft.step == .writing && draft.files.count == 2 }
        XCTAssertEqual(draft.chosen.map(\.path), ["src/a.ts"], "The card is as it was")
        XCTAssertEqual(draft.title, "Two")
        XCTAssertEqual(Git.currentBranch(root), "main")
    }

    /// The folder is looked at whenever something in it changes: also while a commit is taken back.
    func testAnEarlierLookDoesNotUntickAnything() async throws {
        try write("src/a.ts", "two\n"); try write("todo.md", "two\n")
        let draft = draft(.init(known: true, edited: [root + "/src/a.ts"], titles: ["Two"]))
        await draft.look()
        try write("src/a.ts", "one\n")
        await draft.look()
        XCTAssertEqual(draft.chosen, [], "It is as it was committed")
        XCTAssertFalse(draft.ready)
        try write("src/a.ts", "three\n")
        async let first: Void = draft.look()
        async let second: Void = draft.look()
        _ = await (first, second)
        XCTAssertEqual(draft.chosen.map(\.path), ["src/a.ts"])
        XCTAssertTrue(draft.ready)
    }

    func testWhatGitSaysIsShown() async throws {
        Git.run(["branch", "taken"], in: root)
        try write("src/a.ts", "two\n")
        let draft = draft(.init())
        await draft.look()
        draft.title = "Two"; draft.branching = true; draft.branchName = "taken"
        draft.commit()
        try await until { draft.step == .writing }
        XCTAssertEqual(draft.problem, "There is a branch “taken” already.")
        XCTAssertEqual(Git.currentBranch(root), "main")
    }

    func testTheMessageCanBeWritten() async throws {
        try write("src/a.ts", "two\n"); try write("todo.md", "secret\n")
        let draft = draft(.init(known: true, edited: [root + "/src/a.ts"], titles: ["x"], request: "make it two"))
        await draft.look()
        nonisolated(unsafe) var asked = ""
        draft.suggest { prompt, writer, _ in
            asked = prompt + writer.rawValue
            return .init(ok: true, text: "Here it is:\n{\"title\": \"Count to  two\", \"details\": \"One was not enough.\\n\"}")
        }
        try await until { !draft.suggesting }
        XCTAssertEqual([draft.title, draft.details], ["Count to two", "One was not enough."])
        XCTAssertTrue(asked.contains("=== src/a.ts") && asked.contains("+two") && asked.contains("make it two") && asked.contains("First") && asked.hasSuffix("claude"))
        XCTAssertFalse(asked.contains("secret"), "Only what is ticked goes out")
        draft.suggest { _, _, _ in .init(ok: false, text: "Exit 1: You've hit your limit\n\nmore") }
        try await until { !draft.suggesting }
        XCTAssertEqual(draft.problem, "Claude Code couldn't write a message: Exit 1: You've hit your limit")
        XCTAssertEqual(draft.title, "Count to two")
        XCTAssertNil(CommitDraft.message(in: "no idea"))
    }

    func testWhenTheSessionWasAtWork() {
        let start = Date(timeIntervalSince1970: 1_000)
        func block(_ id: Int, _ kind: ChatBlock.Kind, _ at: Double) -> ChatBlock { ChatBlock(id: id, kind: kind, text: "x", time: start.addingTimeInterval(at)) }
        let blocks = [block(0, .user, 0), block(1, .tools, 10), block(2, .assistant, 40), block(3, .user, 100), block(4, .tools, 110)]
        let spans = CommitDraft.spans(of: blocks, working: false)
        XCTAssertEqual(spans.map { $0.lowerBound.timeIntervalSince(start) }, [0, 100])
        XCTAssertEqual(spans.map { $0.upperBound.timeIntervalSince(start) }, [45, 115])
        XCTAssertEqual(CommitDraft.spans(of: blocks, working: true, now: start.addingTimeInterval(500)).last?.upperBound, start.addingTimeInterval(500))
    }

    func testATitleComesFromWhatWasAskedFor() {
        func change(_ id: Int, failed: Bool = false) -> ChatBlock {
            ChatBlock(id: id, kind: .tools, text: "", tools: [ToolRow(id: "t\(id)", name: "Edit", detail: "a", isError: failed, new: "b", path: "a")])
        }
        let blocks = [ChatBlock(id: 0, kind: .user, text: "make the lamp blue"), change(1), change(2),
                      ChatBlock(id: 3, kind: .user, text: "Great. Which files did you touch?"), ChatBlock(id: 4, kind: .assistant, text: "One."),
                      ChatBlock(id: 5, kind: .user, text: "and the shade"), change(6, failed: true)]
        XCTAssertEqual(CommitDraft.requests(in: blocks), ["make the lamp blue"])
    }

    func testAHooksWordsKeepTheirLines() {
        XCTAssertEqual(CommitDraft.said("\n\u{1B}[31meslint\u{1B}[0m: 2 problems\r\n  4:5\terror\u{202E}\n"), "eslint: 2 problems\n  4:5\terror")
    }

    func testPathsAsGitListsThem() {
        func path(_ path: String) -> String? { CommitDraft.path(path, in: root, from: root + "/src") }
        XCTAssertEqual(path(root + "/src/a.ts"), "src/a.ts")
        XCTAssertEqual(path("a.ts"), "src/a.ts", "Codex names it from its folder")
        XCTAssertEqual(path("../gone.md"), "gone.md")
        XCTAssertEqual(CommitDraft.path("/private" + root + "/todo.md", in: root, from: root), "todo.md")
        XCTAssertNil(path("/etc/hosts"))
    }
}
