import XCTest
@testable import OmuxCore

/// Opening a folder must not run what its own repository names. Every trap here leaves a
/// marker file when it runs, and is first shown to work with plain git.
final class GitUntrustedTests: XCTestCase {
    private var root = "", repo = "", marker = ""

    override func setUpWithError() throws {
        root = FileManager.default.temporaryDirectory.appendingPathComponent("omux-untrusted-\(UUID().uuidString)").path
        repo = root + "/repo"
        marker = root + "/ran"
        try FileManager.default.createDirectory(atPath: repo, withIntermediateDirectories: true)
        try write("one\n", "a.txt")
        sh("git init -q . && git add a.txt && git commit -qm first")
        try write("two\n", "a.txt")
    }

    override func tearDown() { try? FileManager.default.removeItem(atPath: root) }

    private func write(_ text: String, _ path: String) throws {
        try text.write(toFile: repo + "/" + path, atomically: true, encoding: .utf8)
    }

    @discardableResult
    private func sh(_ script: String, in dir: String? = nil) -> String {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/bin/sh")
        process.arguments = ["-c", script]
        process.currentDirectoryURL = URL(fileURLWithPath: dir ?? repo)
        process.environment = ProcessInfo.processInfo.environment.merging([
            "GIT_AUTHOR_NAME": "t", "GIT_AUTHOR_EMAIL": "t@example.com", "GIT_COMMITTER_NAME": "t", "GIT_COMMITTER_EMAIL": "t@example.com",
            "TRAP": "touch '\(marker)'"]) { $1 }
        return String(decoding: ChildProcess.run(process, timeout: 20).out, as: UTF8.self)
    }

    private func ran() -> Bool {
        defer { try? FileManager.default.removeItem(atPath: marker) }
        return FileManager.default.fileExists(atPath: marker)
    }

    /// Everything the Changes panel, the sidebar and Home read by themselves.
    private func look(in dir: String) -> [ChangedFile] {
        _ = Git.topLevel(dir); _ = Git.gitDirectory(dir); _ = Git.currentBranch(dir); _ = Git.branches(dir)
        let base = Git.diffBase(dir: dir, worktree: nil)
        let files = Git.changedFiles(dir: dir, base: base)
        for file in files { _ = Git.diff(dir: dir, base: base, file: file) }
        _ = Git.uncommittedFileCount(dir)
        _ = Git.blobIDs(dir: dir, paths: files.map(\.path))
        _ = WorkStats.commits(in: dir, from: .distantPast, to: Date().addingTimeInterval(60))
        return files
    }

    private func check(_ name: String, plain: String, expecting: [String] = ["a.txt"], file: StaticString = #filePath, line: UInt = #line) {
        sh(plain)
        XCTAssertTrue(ran(), "\(name): the trap doesn't work with plain git", file: file, line: line)
        // A changed time, so git looks at the file again.
        sh("touch -t 202001010101 a.txt")
        let files = look(in: repo)
        XCTAssertFalse(ran(), "\(name) ran", file: file, line: line)
        XCTAssertEqual(files.map(\.path), expecting, name, file: file, line: line)
    }

    func testFileMonitorDoesNotRun() {
        sh(#"git config core.fsmonitor "$TRAP; false""#)
        check("fsmonitor", plain: "git status")
    }

    func testFiltersDoNotRun() throws {
        try write("a.txt filter=x=y\n", ".git/info/attributes")
        for kind in ["clean", "process"] {
            sh(#"git config filter.x=y.required true; git config filter.x=y.\#(kind) "$TRAP; cat""#)
            check(kind, plain: "git diff")
            sh("git config --unset filter.x=y.\(kind)")
        }
    }

    func testFiltersFromAnIncludedFileDoNotRun() throws {
        try write("a.txt filter=x\n", ".git/info/attributes")
        sh(#"git config -f .git/more filter.x.clean "$TRAP; cat"; git config include.path more"#)
        check("included filter", plain: "git diff")
    }

    func testDiffProgramsDoNotRun() throws {
        try write("a.txt diff=x\n", ".git/info/attributes")
        sh(#"git config diff.x.textconv "$TRAP; cat""#)
        check("textconv", plain: "git diff")
        sh(#"git config --unset diff.x.textconv; git config diff.external "$TRAP; true""#)
        check("external diff", plain: "git diff")
    }

    func testHooksDoNotRun() {
        sh(##"printf '#!/bin/sh\n%s\n' "$TRAP" > .git/hooks/post-index-change; chmod +x .git/hooks/post-index-change"##)
        try? write("one\n", "a.txt")
        check("hook", plain: "touch -t 202101010101 a.txt; git diff", expecting: [])
    }

    func testMissingObjectsAreNotFetched() {
        sh(#"""
        blob=$(git rev-parse HEAD:a.txt); rm -f .git/objects/$(printf %s "$blob" | cut -c1-2)/$(printf %s "$blob" | cut -c3-)
        git config core.repositoryformatversion 1; git config extensions.partialClone origin; git config remote.origin.promisor true
        git config remote.origin.url ssh://host.invalid/x; git config core.sshCommand "$TRAP; false"
        """#)
        sh("git diff")
        XCTAssertTrue(ran(), "the trap doesn't work with plain git")
        XCTAssertFalse(Git.changedListing(dir: repo, base: "HEAD").ok, "a read that failed says so")
        _ = look(in: repo)
        XCTAssertFalse(ran())
    }

    func testSignatureCheckDoesNotRun() {
        sh(##"""
        printf '#!/bin/sh\n%s\n' "$TRAP" > .git/gpg; chmod +x .git/gpg; git config gpg.program "$PWD/.git/gpg"; git config log.showSignature true
        printf 'tree %s\nauthor t <t@example.com> 1 +0000\ncommitter t <t@example.com> 1 +0000\ngpgsig -----BEGIN PGP SIGNATURE-----\n \n x\n -----END PGP SIGNATURE-----\n\nm\n' "$(git write-tree)" > .git/signed
        git update-ref HEAD "$(git hash-object -t commit -w .git/signed)"
        """##)
        check("gpg", plain: "git log")
    }

    /// A clone can carry a bare repository, config and all, among its ordinary files.
    func testARepositoryHiddenInACloneIsNotUsed() {
        sh(#"""
        mkdir -p docs/wt && git init -q --bare tmp && mv tmp/* docs/ && rmdir tmp && rm -rf docs/hooks && echo x > docs/wt/f
        git config -f docs/config core.bare false; git config -f docs/config core.worktree wt; git config -f docs/config core.fsmonitor "$TRAP; false"
        """#)
        sh("git status", in: repo + "/docs")
        XCTAssertTrue(ran(), "the trap doesn't work with plain git")
        _ = look(in: repo + "/docs")
        XCTAssertFalse(ran())
    }

    /// Large files stay clean: the user's own filters, and what `git lfs install --local` writes.
    func testTrustedFiltersAreKept() {
        let listing = ["global", "filter.lfs.required\ntrue", "global", "filter.mine.clean\nmine", "local", "filter.lfs.clean\ngit-lfs clean -- %f",
                       "local", "filter.lfs.required\ntrue", "local", "filter.mine.clean\nevil", "worktree", "filter.x.process\nevil", ""].joined(separator: "\0")
        let overrides = Git.filterOverrides(listing)
        XCTAssertEqual(overrides.map(\.key), ["filter.lfs.required", "filter.mine.clean", "filter.x.process"])
        XCTAssertEqual(overrides.map(\.value), ["true", "mine", ""])
        XCTAssertTrue(Git.filterOverrides("").isEmpty)
    }

    /// The same guard as it runs on another machine.
    func testTheGuardForAnotherMachine() throws {
        try write("a.txt filter=x=y\n", ".git/info/attributes")
        sh(#"git config filter.x=y.required true; git config filter.x=y.clean "$TRAP; cat""#)
        sh("git diff")
        XCTAssertTrue(ran(), "the trap doesn't work with plain git")
        let out = sh("touch -t 202001010101 a.txt\n" + Git.remoteFilterGuard + "exec git \(Git.shellGuards) diff --numstat HEAD")
        XCTAssertFalse(ran())
        XCTAssertEqual(out, "1\t1\ta.txt\n")
    }

    /// What the user asks for keeps their hooks.
    func testCommitsStillRunHooks() {
        sh(##"git config user.name t; git config user.email t@example.com; printf '#!/bin/sh\n%s\n' "$TRAP" > .git/hooks/pre-commit; chmod +x .git/hooks/pre-commit"##)
        XCTAssertTrue(Git.run(["commit", "-qam", "second"], in: repo).ok)
        XCTAssertTrue(ran())
    }
}
