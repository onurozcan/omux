import XCTest
@testable import omux
@testable import OmuxCore

final class GitCommitTests: XCTestCase {
    private var root = ""

    override func setUpWithError() throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("omux-commit-" + UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        root = try XCTUnwrap(realpath(folder.path, nil).map { path in defer { free(path) }; return String(cString: path) })
        git("init", "-q", "-b", "main")
        git("config", "user.email", "test@example.com"); git("config", "user.name", "Test"); git("config", "commit.gpgsign", "false")
        try write("a.txt", "one\n"); try write("b.txt", "one\n")
        git("add", "-A"); git("commit", "-q", "-m", "First")
    }

    override func tearDown() { try? FileManager.default.removeItem(atPath: root) }

    @discardableResult private func git(_ args: String...) -> String { Git.run(args, in: root).out.trimmingCharacters(in: .whitespacesAndNewlines) }
    private func write(_ name: String, _ text: String) throws {
        let url = URL(fileURLWithPath: root).appendingPathComponent(name)
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try text.write(to: url, atomically: true, encoding: .utf8)
    }
    private func files(_ names: String...) throws -> [ChangedFile] {
        let all = try XCTUnwrap(Git.commitPlace(root)).files
        return try names.map { name in try XCTUnwrap(all.first { $0.path == name }, name) }
    }
    private var status: String { git("status", "--porcelain") }

    func testOnlyTheChosenFilesAreCommitted() throws {
        try write("a.txt", "two\n"); try write("b.txt", "two\n"); try write("src/new file.txt", "new\n"); try write("left.txt", "left\n")
        git("add", "b.txt")
        let made = Git.commit(try files("a.txt", "src/new file.txt"), in: root, title: "Change a", details: "And a new file.\n#1 stays")
        let commit = try XCTUnwrap(made.commit, made.problem)
        XCTAssertEqual(commit.branch, "main")
        XCTAssertNil(commit.from)
        XCTAssertEqual(git("log", "-1", "--format=%B"), "Change a\n\nAnd a new file.\n#1 stays")
        XCTAssertEqual(git("diff-tree", "--no-commit-id", "--name-only", "-r", "HEAD"), "a.txt\nsrc/new file.txt")
        XCTAssertEqual(status, "M  b.txt\n?? left.txt", "What was staged stays staged, what is new stays new")
    }

    func testUndoLeavesEveryFileAsItIs() throws {
        try write("a.txt", "two\n"); try write("new.txt", "new\n"); try FileManager.default.removeItem(atPath: root + "/b.txt")
        let before = status
        let made = Git.commit(try files("a.txt", "new.txt", "b.txt"), in: root, title: "All").commit
        XCTAssertEqual(status, "")
        try write("a.txt", "three\n")
        XCTAssertNil(Git.undo(try XCTUnwrap(made), in: root))
        XCTAssertEqual(status, before)
        XCTAssertEqual(try String(contentsOfFile: root + "/a.txt", encoding: .utf8), "three\n", "Written since: it is kept")
        XCTAssertEqual(git("log", "--format=%s"), "First")
    }

    func testNothingIsUndoneOnceSomethingFollowed() throws {
        try write("a.txt", "two\n")
        let made = try XCTUnwrap(Git.commit(try files("a.txt"), in: root, title: "Two").commit)
        try write("a.txt", "three\n"); git("commit", "-aqm", "Three")
        XCTAssertNotNil(Git.undo(made, in: root))
        XCTAssertEqual(git("log", "-1", "--format=%s"), "Three")
    }

    func testANewBranchTakesTheCommitAndUndoGoesBack() throws {
        try write("a.txt", "two\n"); try write("b.txt", "two\n")
        let made = Git.commit(try files("a.txt"), in: root, title: "Two", newBranch: "feature/two")
        let commit = try XCTUnwrap(made.commit, made.problem)
        XCTAssertEqual([commit.branch, commit.from], ["feature/two", "main"])
        XCTAssertEqual(git("branch", "--show-current"), "feature/two")
        XCTAssertEqual(git("log", "-1", "--format=%s", "main"), "First")
        XCTAssertNil(Git.undo(commit, in: root))
        XCTAssertEqual(git("branch", "--format=%(refname:short)"), "main")
        XCTAssertEqual(status, "M a.txt\n M b.txt")
        XCTAssertNil(Git.commit(try files("a.txt"), in: root, title: "x", newBranch: "main").commit, "There already")
        XCTAssertNil(Git.commit(try files("a.txt"), in: root, title: "x", newBranch: "-D").commit)
        XCTAssertNil(Git.commit(try files("a.txt"), in: root, title: "x", newBranch: "a..b").commit)
    }

    func testARefusedCommitLeavesNothingBehind() throws {
        let hook = root + "/.git/hooks/pre-commit"
        try FileManager.default.createDirectory(atPath: root + "/.git/hooks", withIntermediateDirectories: true)
        try "#!/bin/sh\necho 'lint: a.txt is wrong' >&2\nexit 1\n".write(toFile: hook, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: hook)
        try write("a.txt", "two\n"); try write("new.txt", "new\n")
        let before = status
        let made = Git.commit(try files("a.txt", "new.txt"), in: root, title: "Two", newBranch: "two")
        XCTAssertNil(made.commit)
        XCTAssertEqual(made.problem, "lint: a.txt is wrong")
        XCTAssertEqual(status, before)
        XCTAssertEqual(git("branch", "--format=%(refname:short)"), "main")
    }

    func testTheFirstCommitOfARepository() throws {
        git("update-ref", "-d", "HEAD"); git("rm", "-rq", "--cached", ".")
        let place = try XCTUnwrap(Git.commitPlace(root))
        XCTAssertTrue(place.first)
        XCTAssertEqual(place.files.map(\.path), ["a.txt", "b.txt"])
        let commit = try XCTUnwrap(Git.commit(try files("a.txt"), in: root, title: "Begin").commit)
        XCTAssertEqual(status, "?? b.txt")
        XCTAssertNil(Git.undo(commit, in: root))
        XCTAssertEqual(status, "?? a.txt\n?? b.txt")
    }

    func testNamesAreTakenAsTheyAre() throws {
        try write("*.txt", "star\n"); try write(":x", "colon\n"); try write("-v", "dash\n"); try write("a.txt", "two\n")
        XCTAssertNotNil(Git.commit(try files("*.txt", ":x", "-v"), in: root, title: "Odd").commit)
        XCTAssertEqual(status, "M a.txt")
    }

    func testWhereACommitGoes() throws {
        XCTAssertEqual(Git.commitPlace(root), Git.CommitPlace(root: root, branch: "main", files: [], titles: ["First"]))
        XCTAssertNil(Git.commitPlace(NSTemporaryDirectory()))
        git("remote", "add", "fork", "git@github.com:me/thing.git")
        XCTAssertEqual(Git.commitPlace(root)?.remote, "fork", "The only one")
        git("remote", "add", "origin", "https://github.com/team/thing.git")
        XCTAssertEqual(Git.commitPlace(root)?.remote, "origin")
        git("config", "branch.main.remote", "fork")
        XCTAssertEqual(Git.commitPlace(root)?.remote, "fork", "The one the branch follows")
        let commit = Git.Commit(id: "x", branch: "two", files: [], from: "main")
        XCTAssertEqual(Git.pullRequestPage(commit, remote: "origin", in: root)?.absoluteString, "https://github.com/team/thing/compare/main...two?expand=1")
        // A folder inside shows the whole repository.
        try write("deep/er/c.txt", "c\n")
        XCTAssertEqual(Git.commitPlace(root + "/deep/er")?.files.map(\.path), ["deep/er/c.txt"])
        try git("rev-parse", "HEAD").write(toFile: root + "/.git/MERGE_HEAD", atomically: true, encoding: .utf8)
        XCTAssertEqual(Git.commitPlace(root)?.underway, "merge")
    }

    func testPushAndThenNoUndo() throws {
        let remote = root + "-remote"
        defer { try? FileManager.default.removeItem(atPath: remote) }
        Git.run(["init", "-q", "--bare", remote], in: root)
        git("remote", "add", "origin", remote)
        try write("a.txt", "two\n")
        let commit = try XCTUnwrap(Git.commit(try files("a.txt"), in: root, title: "Two", newBranch: "two").commit)
        let pushed = Git.push(commit, to: "origin", in: root)
        XCTAssertTrue(pushed.ok, pushed.message)
        XCTAssertEqual(Git.run(["--git-dir=" + remote, "log", "-1", "--format=%s", "two"], in: root).out, "Two\n")
        XCTAssertEqual(Git.undo(commit, in: root), "It was pushed already.")
        // A second one goes where the first went.
        try write("a.txt", "three\n")
        let next = try XCTUnwrap(Git.commit(try files("a.txt"), in: root, title: "Three").commit)
        XCTAssertTrue(Git.push(next, to: "origin", in: root).ok)
    }

    func testWhichFilesAreTheSessionsOwn() {
        let files = ["edited", "lock", "old", "gone"].map { ChangedFile(path: $0, added: 1, removed: 0, status: .modified) }
        let now = Date(), spans = [now.addingTimeInterval(-60)...now]
        let times = ["edited": now.addingTimeInterval(-500), "lock": now.addingTimeInterval(-10), "old": now.addingTimeInterval(-500)]
        XCTAssertEqual(Git.own(files, edited: ["edited"], spans: spans, alone: true) { times[$0] }, ["edited", "lock"])
        XCTAssertEqual(Git.own(files, edited: ["edited"], spans: spans, alone: false) { times[$0] }, ["edited"], "Two agents in one folder")
    }
}
