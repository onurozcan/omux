import XCTest
import OmuxCore
@testable import omux

final class ProjectGitActivityTests: XCTestCase {
    private let epoch = 1_700_000_000

    private func fixture() throws -> URL {
        let root = FileManager.default.temporaryDirectory.resolvingSymlinksInPath()
            .appendingPathComponent("project activity \(UUID())", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: root) }
        try git(root, ["init", "--quiet", "--template=", "-b", "main"])
        return root
    }

    private func git(_ root: URL, _ args: [String], at timestamp: Int? = nil) throws {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/git")
        process.currentDirectoryURL = root
        process.arguments = ["-c", "core.hooksPath=/dev/null", "-c", "user.name=Fixture", "-c", "user.email=fixture@example.invalid"] + args
        process.standardInput = FileHandle.nullDevice
        process.environment = [
            "PATH": "/usr/bin:/bin", "GIT_CONFIG_NOSYSTEM": "1", "GIT_CONFIG_GLOBAL": "/dev/null",
            "GIT_AUTHOR_DATE": "@\(epoch) +0000", "GIT_COMMITTER_DATE": "@\(timestamp ?? epoch) +0000"
        ]
        let result = ChildProcess.run(process, timeout: 10)
        guard result.status == 0 else {
            XCTFail(String(decoding: result.err, as: UTF8.self))
            throw CocoaError(.fileWriteUnknown)
        }
    }

    private func day(_ time: Int) -> Date {
        Calendar.current.startOfDay(for: Date(timeIntervalSince1970: TimeInterval(time)))
    }

    func testUnbornBranchIsEmptyAndNestedFolderDoesNotUseParentHistory() async throws {
        let root = try fixture()
        let empty = try await ProjectGitActivity.load(in: root.path)
        XCTAssertEqual(empty, [])
        try git(root, ["commit", "--allow-empty", "-qm", "initial"])
        let child = root.appendingPathComponent("not a repository", isDirectory: true)
        try FileManager.default.createDirectory(at: child, withIntermediateDirectories: false)
        let nested = try await ProjectGitActivity.load(in: child.path)
        XCTAssertNil(nested)
        try "invalid marker".write(to: child.appendingPathComponent(".git"), atomically: true, encoding: .utf8)
        let invalid = try await ProjectGitActivity.load(in: child.path)
        XCTAssertNil(invalid)
    }

    func testCancelledScanDoesNotReportAnEmptyRepository() async throws {
        let root = try fixture()
        let task = Task {
            withUnsafeCurrentTask { $0?.cancel() }
            return try await ProjectGitActivity.load(in: root.path)
        }
        do {
            _ = try await task.value
            XCTFail("Cancelled scans must not be cached as an empty day list.")
        } catch is CancellationError {}
    }

    func testAllLocalBranchesMergeAndChangesGroupByLocalCommitterDay() async throws {
        let root = try fixture(), later = epoch + 3 * 86_400
        let file = root.appendingPathComponent("file.txt")
        try "one\ntwo\n".write(to: file, atomically: true, encoding: .utf8)
        try git(root, ["add", "file.txt"])
        try git(root, ["commit", "-qm", "initial"])
        try git(root, ["checkout", "-qb", "topic"])
        try "side\n".write(to: root.appendingPathComponent("side.txt"), atomically: true, encoding: .utf8)
        try git(root, ["add", "side.txt"])
        try git(root, ["commit", "-qm", "side"])
        try git(root, ["checkout", "-q", "main"])
        try "three\ntwo\n".write(to: file, atomically: true, encoding: .utf8)
        try git(root, ["commit", "-qam", "replace"], at: later)
        let before = try await ProjectGitActivity.load(in: root.path)
        let first = ProjectGitDay(date: day(epoch), commits: 2, added: 3, deleted: 0)
        XCTAssertEqual(before, [first, ProjectGitDay(date: day(later), commits: 1, added: 1, deleted: 1)])
        try git(root, ["merge", "--no-ff", "-qm", "join", "topic"], at: later)
        try git(root, ["commit", "--allow-empty", "-qm", "no changes"], at: later)
        try "uncommitted\n".write(to: file, atomically: true, encoding: .utf8)
        let after = try await ProjectGitActivity.load(in: root.path)
        XCTAssertEqual(after, [first, ProjectGitDay(date: day(later), commits: 3, added: 1, deleted: 1)])
    }

    func testLinkedWorktreeIncludesDetachedHeadAndSkipsBinaryAndRenameChurn() async throws {
        let root = try fixture(), linked = root.appendingPathComponent("linked")
        try "hello\n".write(to: root.appendingPathComponent("text"), atomically: true, encoding: .utf8)
        try Data([0, 1, 2, 3]).write(to: root.appendingPathComponent("binary"))
        try git(root, ["add", "text", "binary"])
        try git(root, ["commit", "-qm", "initial"])
        try git(root, ["worktree", "add", "--detach", "-q", linked.path, "HEAD"])
        try git(linked, ["mv", "text", "new"])
        try git(linked, ["commit", "-qm", "rename"])
        try git(linked, ["config", "diff.external", "/usr/bin/false"])
        let detached = try await ProjectGitActivity.load(in: linked.path)
        XCTAssertEqual(detached, [ProjectGitDay(date: day(epoch), commits: 2, added: 1, deleted: 0)])
    }
}
