import SwiftUI
import XCTest
@testable import omux
@testable import OmuxCore

final class ChangesTests: XCTestCase {
    private func makeRepo() throws -> String {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString).resolvingSymlinksInPath().path
        try FileManager.default.createDirectory(atPath: dir + "/sub", withIntermediateDirectories: true)
        addTeardownBlock { try? FileManager.default.removeItem(atPath: dir) }
        try "one\n".write(toFile: dir + "/sub/file.txt", atomically: true, encoding: .utf8)
        git(["init", "-q", "-b", "main"], in: dir)
        git(["add", "."], in: dir)
        commit("first", in: dir)
        return dir
    }

    @discardableResult
    private func git(_ args: [String], in dir: String) -> Git.Result {
        let result = Git.run(args, in: dir)
        XCTAssertTrue(result.ok, result.message)
        return result
    }

    private func commit(_ message: String, in dir: String) {
        git(["-c", "user.name=omux", "-c", "user.email=omux@example.com", "commit", "-qam", message], in: dir)
    }

    func testTotalsSkipBinaryFiles() {
        let files = [ChangedFile(path: "a", added: 3, removed: 1, status: .modified),
                     ChangedFile(path: "b", added: nil, removed: nil, status: .modified),
                     ChangedFile(path: "c", added: 2, removed: 0, status: .untracked)]
        XCTAssertEqual(files.totals, DiffStat(added: 5, removed: 1))
        XCTAssertTrue([ChangedFile]().totals.isEmpty)
    }

    func testGitDirectoryOfLinkedWorktreeIsOutsideIt() throws {
        let repo = try makeRepo()
        let linked = repo + "-linked"
        addTeardownBlock { try? FileManager.default.removeItem(atPath: linked) }
        git(["worktree", "add", "-q", "-b", "other", linked], in: repo)
        // git reports the real path, without the /private that temporary folders resolve to.
        let root = try XCTUnwrap(Git.topLevel(repo))
        XCTAssertEqual(Git.gitDirectory(repo), root + "/.git")
        XCTAssertEqual(Git.gitDirectory(repo + "/sub"), root + "/.git")
        XCTAssertEqual(Git.gitDirectory(linked), root + "/.git/worktrees/" + (linked as NSString).lastPathComponent)
        XCTAssertNil(Git.gitDirectory(NSTemporaryDirectory()))
        // The quick look agrees with git, a worktree's `.git` file and a link into a checkout included.
        let link = repo + "-link"
        addTeardownBlock { try? FileManager.default.removeItem(atPath: link) }
        try FileManager.default.createSymbolicLink(atPath: link, withDestinationPath: repo + "/sub")
        for dir in [repo, repo + "/sub", linked, link] { XCTAssertTrue(Git.mayBeInRepository(dir), dir) }
        XCTAssertFalse(Git.mayBeInRepository(NSTemporaryDirectory()))
        XCTAssertFalse(Git.mayBeInRepository("/"))
    }

    /// A commit in a session in a subfolder only touches the repository's .git, above the
    /// session's folder, so watching that folder alone leaves the commit on the list.
    @MainActor
    func testCommitOutsideTheFolderRefreshes() async throws {
        let repo = try makeRepo()
        let dir = repo + "/sub"
        try "two\n".write(toFile: dir + "/file.txt", atomically: true, encoding: .utf8)
        let changes = Changes()
        changes.track(tabID: UUID(), dir: dir, worktree: nil)
        try await waitUntil { changes.files.count == 1 }
        commit("second", in: repo)
        try await waitUntil { changes.files.isEmpty }
    }

    /// A linked worktree's HEAD and index are under the main repository's .git.
    @MainActor
    func testCommitInLinkedWorktreeRefreshes() async throws {
        let repo = try makeRepo()
        let linked = repo + "-linked"
        addTeardownBlock { try? FileManager.default.removeItem(atPath: linked) }
        git(["worktree", "add", "-q", "-b", "other", linked], in: repo)
        try "two\n".write(toFile: linked + "/sub/file.txt", atomically: true, encoding: .utf8)
        let changes = Changes()
        changes.track(tabID: UUID(), dir: linked, worktree: nil)
        try await waitUntil { changes.files.count == 1 }
        commit("second", in: linked)
        try await waitUntil { changes.files.isEmpty }
    }

    /// Every change of session emptied the list and said "Not a Git repository" until git had
    /// been asked again, also for a session in the same folder.
    @MainActor
    func testTheListStaysWhenAnotherSessionIsShown() async throws {
        let repo = try makeRepo(), other = try makeRepo()
        try "two\n".write(toFile: repo + "/sub/file.txt", atomically: true, encoding: .utf8)
        let changes = Changes()
        changes.track(tabID: UUID(), dir: repo, worktree: nil)
        XCTAssertFalse(changes.looked, "nothing is said about a folder before it was looked at")
        try await waitUntil { changes.files.count == 1 }
        XCTAssertTrue(changes.looked)

        let second = UUID()
        changes.track(tabID: second, dir: repo, worktree: nil)
        XCTAssertEqual(changes.tabID, second)
        XCTAssertTrue(changes.isRepo)
        XCTAssertEqual(changes.files.count, 1, "the same folder has the same changes")
        // Still watched for the session that is shown now.
        try "new\n".write(toFile: repo + "/sub/more.txt", atomically: true, encoding: .utf8)
        try await waitUntil { changes.files.count == 2 }

        changes.track(tabID: UUID(), dir: other, worktree: nil)
        XCTAssertEqual(changes.files, [], "another folder doesn't show this one's")
        try await waitUntil { changes.isRepo }
        XCTAssertEqual(changes.files, [])

        // Changed while it was away: shown as it was, then as it is.
        commit("second", in: repo)
        git(["add", "."], in: repo)
        changes.track(tabID: UUID(), dir: repo, worktree: nil)
        XCTAssertTrue(changes.isRepo)
        XCTAssertEqual(changes.files.count, 2)
        try await waitUntil { changes.files.map(\.path) == ["sub/more.txt"] }

        // No repository any more when it is shown again.
        changes.track(tabID: UUID(), dir: other, worktree: nil)
        try FileManager.default.removeItem(atPath: repo + "/.git")
        changes.track(tabID: UUID(), dir: repo, worktree: nil)
        try await waitUntil { !changes.isRepo }
        XCTAssertEqual(changes.files, [])
        XCTAssertTrue(changes.looked)
    }

    @MainActor
    func testRepositoryCreatedLaterIsFound() async throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString).path
        try FileManager.default.createDirectory(atPath: dir, withIntermediateDirectories: true)
        addTeardownBlock { try? FileManager.default.removeItem(atPath: dir) }
        let changes = Changes()
        changes.track(tabID: UUID(), dir: dir, worktree: nil)
        try await Task.sleep(for: .milliseconds(300))
        XCTAssertFalse(changes.isRepo)
        git(["init", "-q"], in: dir)
        changes.refresh()
        try await waitUntil { changes.isRepo }
    }

    func testSubfolderPathsAreFromTheSessionFolder() throws {
        let repo = try makeRepo()
        let dir = repo + "/sub"
        try "one\ntwo\n".write(toFile: dir + "/file.txt", atomically: true, encoding: .utf8)
        try "new\n".write(toFile: dir + "/new.txt", atomically: true, encoding: .utf8)
        let files = Git.changedFiles(dir: dir, base: "HEAD")
        XCTAssertEqual(files.map(\.path), ["file.txt", "new.txt"])
        let diff = Git.diff(dir: dir, base: "HEAD", file: files[0])
        XCTAssertEqual(diff.filter { $0.kind == .added }.map(\.text), ["two"])
    }

    func testNamesAreNotPathspecPatterns() throws {
        let repo = try makeRepo()
        for name in ["a*", "abc", ":colon"] { try "x\n".write(toFile: repo + "/" + name, atomically: true, encoding: .utf8) }
        git(["add", "."], in: repo)
        commit("names", in: repo)
        for name in ["a*", "abc", ":colon"] { try "x\ny\n".write(toFile: repo + "/" + name, atomically: true, encoding: .utf8) }
        for file in Git.changedFiles(dir: repo, base: "HEAD") {
            XCTAssertEqual(Git.diff(dir: repo, base: "HEAD", file: file).filter { $0.kind == .added }.map(\.text), ["y"], file.path)
        }
    }

    func testListingReportsFailedAndTruncatedReads() throws {
        let repo = try makeRepo()
        let listed = Git.changedListing(dir: repo, base: "HEAD")
        XCTAssertTrue(listed.ok)
        XCTAssertFalse(listed.truncated)
        XCTAssertFalse(Git.changedListing(dir: repo, base: "no-such-commit").ok)
        for i in 0...300 { try "x\n".write(toFile: repo + "/new-\(i).txt", atomically: true, encoding: .utf8) }
        let truncated = Git.changedListing(dir: repo, base: "HEAD")
        XCTAssertTrue(truncated.ok)
        XCTAssertTrue(truncated.truncated)
        XCTAssertEqual(truncated.files.count, 300)
    }

    func testStagedFilesShowBeforeTheFirstCommit() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString).path
        try FileManager.default.createDirectory(atPath: dir, withIntermediateDirectories: true)
        addTeardownBlock { try? FileManager.default.removeItem(atPath: dir) }
        git(["init", "-q"], in: dir)
        try "hi\n".write(toFile: dir + "/staged.txt", atomically: true, encoding: .utf8)
        git(["add", "staged.txt"], in: dir)
        let files = Git.changedFiles(dir: dir, base: Git.diffBase(dir: dir, worktree: nil))
        XCTAssertEqual(files.map(\.path), ["staged.txt"])
        XCTAssertEqual(files.first?.status, .added)
    }

    func testSymlinkToABigFileCountsAsBig() throws {
        let repo = try makeRepo()
        let big = repo + "-big"
        addTeardownBlock { try? FileManager.default.removeItem(atPath: big) }
        try String(repeating: "line\n", count: 400_000).write(toFile: big, atomically: true, encoding: .utf8)
        try FileManager.default.createSymbolicLink(atPath: repo + "/link", withDestinationPath: big)
        XCTAssertNil(Git.textLines(atPath: repo + "/link"))
    }

    /// In a Gemini session the button said Claude, and in a stopped one too.
    @MainActor
    func testNotesNameWhoGetsThem() {
        let tabs = [SessionProvider.claude, .codex, .gemini, .shell].map { provider in
            var tab = TabItem(name: provider.label)
            tab.provider = provider
            return tab
        }
        let store = Store(testing: [TabGroup(name: "p", tabs: tabs)])
        XCTAssertEqual(tabs.map { store.receiver($0.id) }, ["Claude Code", "Codex", "Gemini", "the agent"])
        XCTAssertEqual(store.receiver(nil), "the agent")
    }

    // MARK: The open diff

    private func diff(_ lines: [String]) -> [DiffLine] { Git.parseDiff(lines.joined(separator: "\n")) }
    private var before: [DiffLine] {
        diff(["@@ -1,6 +1,8 @@ class A", " func a() {", "+    one()", " }", " ", " func b() {", "+    two()", " }"])
    }
    /// Another line above, and the call in the second function written anew.
    private var after: [DiffLine] {
        diff(["@@ -1,6 +1,9 @@ class A", " func a() {", "+    zero()", "+    one()", " }", " ", " func b() {", "+    three()", " }"])
    }

    /// The counts of a file say nothing of its text: the panel is told of every look.
    @MainActor
    func testAnEditWithTheSameCountsIsToldOf() async throws {
        let repo = try makeRepo()
        try "two\n".write(toFile: repo + "/sub/file.txt", atomically: true, encoding: .utf8)
        let changes = Changes()
        changes.track(tabID: UUID(), dir: repo, worktree: nil)
        try await waitUntil { changes.files.count == 1 }
        let files = changes.files
        var looks = 0
        let told = changes.refreshed.sink { looks += 1 }
        try "three\n".write(toFile: repo + "/sub/file.txt", atomically: true, encoding: .utf8)
        try await waitUntil { looks > 0 }
        told.cancel()
        XCTAssertEqual(changes.files, files)
        let lines = await changes.diff(for: files[0])
        XCTAssertEqual(lines.filter { $0.kind == .added }.map(\.text), ["three"])
    }

    /// At every edit the open diff was emptied, and whoever read it was back at its top.
    @MainActor
    func testTheOpenDiffStaysWhereItIsRead() async throws {
        let repo = try makeRepo()
        var lines = (1...300).map { "line \($0)" }
        func write() throws { try (lines.joined(separator: "\n") + "\n").write(toFile: repo + "/sub/file.txt", atomically: true, encoding: .utf8) }
        try write()
        let store = Store(testing: [TabGroup(name: "p", directory: repo, tabs: [TabItem(name: "a", directory: repo)])])
        store.selectedTabID = store.groups[0].tabs[0].id
        Changes.shared.track(tabID: store.selectedTabID, dir: repo, worktree: nil)
        defer { Changes.shared.track(tabID: nil, dir: nil, worktree: nil) }
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 400, height: 600), styleMask: [.borderless], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = NSHostingView(rootView: ChangesPanel(theme: .dark).environmentObject(store))
        defer { window.close() }
        window.contentView?.layoutSubtreeIfNeeded()
        func lists(_ view: NSView?) -> [NSScrollView] { (view as? NSScrollView).map { [$0] } ?? view?.subviews.flatMap(lists) ?? [] }
        func height(_ list: NSScrollView) -> CGFloat { list.documentView?.frame.height ?? 0 }
        try await waitUntil { lists(window.contentView).contains { height($0) > 4000 } }
        let list = try XCTUnwrap(lists(window.contentView).first { height($0) > 4000 }), clip = list.contentView
        clip.scroll(to: NSPoint(x: 0, y: 2000))
        list.reflectScrolledClipView(clip)
        try await Task.sleep(for: .milliseconds(300))

        let before = height(list)
        lines[290] = "another"
        lines.append("one more")
        try write()
        // Looked at all the while: a jump that is made good again is one as well.
        for _ in 0..<1000 where height(list) <= before + 10 && clip.bounds.minY > 1999 { try await Task.sleep(for: .milliseconds(5)) }
        XCTAssertGreaterThan(height(list), before + 10, "the new line isn't shown")
        try await Task.sleep(for: .milliseconds(300))
        XCTAssertEqual(clip.bounds.minY, 2000, accuracy: 1)
    }

    /// What is read or typed in a diff stays where it is while lines come and go around it.
    func testRowsKeepTheirIDsWhenTheDiffChanges() {
        let old = DiffRow.rows(before, after: [])
        XCTAssertEqual(old.map(\.id), Array(0..<8))
        let new = DiffRow.rows(after, after: old)
        XCTAssertEqual(new.map(\.line), after)
        // The header, "func a", the new line, "one", "}", the blank one, "func b", the changed line, "}".
        XCTAssertEqual(new.map(\.id), [0, 1, 8, 2, 3, 4, 5, 9, 7])
        XCTAssertEqual(DiffRow.rows(before, after: new).map(\.id), [0, 1, 2, 3, 4, 5, 10, 7])
    }

    /// Notes were tied to a row's number, and sat beside another line once one came in above.
    @MainActor
    func testNotesGoAlongWithTheirLines() throws {
        let changes = Changes(), tab = UUID()
        changes.track(tabID: tab, dir: nil, worktree: nil)
        let rows = DiffRow.rows(before, after: []), moved = DiffRow.rows(after, after: rows)
        func leave(_ text: String, at row: Int) { changes.setNote(text, at: row, of: rows, path: "a.swift") }
        func texts(at row: Int) -> [String] { (changes.notes[tab] ?? []).filter { $0.lineIndex == row }.map(\.text) }
        leave("on one", at: 2)
        leave("on the second brace", at: 7)
        leave("on two", at: 6)
        leave("on func b", at: 5)
        changes.setNote("elsewhere", at: 2, of: rows, path: "b.swift")

        changes.moveNotes(path: "a.swift", to: after)
        XCTAssertEqual(texts(at: 3), ["on one"])
        XCTAssertEqual(texts(at: 8), ["on the second brace"])
        // Its line is gone, the note isn't: it is at the one above, beside the note that is there.
        XCTAssertEqual(texts(at: 6), ["on two", "on func b"])
        XCTAssertEqual(texts(at: 2), ["elsewhere"], "another file's notes stay")
        XCTAssertEqual(changes.notes[tab]?.first?.lineNumber, 3)

        // Nothing to go along with: left as it was, for when there is. A new file caught while it
        // is being written has only a row that says it can't be shown.
        for nothing in [[], [DiffLine(index: 0, kind: .info, oldNumber: nil, newNumber: nil, text: "Binary or large file")]] {
            changes.moveNotes(path: "a.swift", to: nothing)
            XCTAssertEqual(texts(at: 3), ["on one"])
            changes.moveNotes(path: "a.swift", to: after)
            XCTAssertEqual(texts(at: 3), ["on one"])
        }

        // One of two notes at a line is written anew, the other stays.
        let edited = try XCTUnwrap(changes.notes[tab]?.first { $0.text == "on two" })
        changes.setNote("on three", at: moved[6].id, of: moved, path: "a.swift", replacing: edited.id)
        XCTAssertEqual(texts(at: 6), ["on func b", "on three"])
        changes.setNote(" ", at: moved[6].id, of: moved, path: "a.swift", replacing: changes.notes[tab]?.last?.id)
        XCTAssertEqual(texts(at: 6), ["on func b"])

        // One begun before the diff changed is added at its line as it is now.
        changes.setNote("typed meanwhile", at: rows[2].id, of: moved, path: "a.swift")
        XCTAssertEqual(texts(at: 3), ["on one", "typed meanwhile"])
    }

    /// Notes were typed straight into the terminal and submitted. In a session whose agent had
    /// quit, its shell ran them, `$(…)` in a note or a file name included. They now go the way
    /// the message box sends a prompt, which starts the agent and waits for its prompt.
    @MainActor
    func testNotesWaitForTheAgentAndOnlyTheSentOnesAreCleared() throws {
        let changes = Changes()
        let tab = UUID()
        changes.track(tabID: tab, dir: nil, worktree: nil)
        var pending: [(text: String, done: @MainActor (Bool) -> Void)] = []
        changes.deliver = { text, id, done in
            XCTAssertEqual(id, tab)
            pending.append((text, done))
        }
        let first = DiffNote(path: "$(touch pwned).swift", lineIndex: 3, lineNumber: 12, text: "Use `let` here")
        changes.notes[tab] = [first]

        changes.sendNotes()
        XCTAssertEqual(pending.map(\.text), ["Review notes on your changes:\n- $(touch pwned).swift:12: Use `let` here"])
        XCTAssertEqual(changes.sendingNotes, [tab])
        // While the agent starts, Send again doesn't type the notes a second time.
        changes.sendNotes()
        XCTAssertEqual(pending.count, 1)

        // A note left while it starts wasn't in the message, so it stays once the message is in.
        let later = DiffNote(path: "b.swift", lineIndex: 0, lineNumber: nil, text: "And this")
        changes.notes[tab]?.append(later)
        try XCTUnwrap(pending.first).done(true)
        XCTAssertEqual(changes.notes[tab], [later])
        XCTAssertEqual(changes.sendingNotes, [])
    }

    /// The agent never took them: the notes stay, to be sent again.
    @MainActor
    func testNotesTheAgentDidntTakeAreKept() throws {
        let changes = Changes()
        let tab = UUID()
        changes.track(tabID: tab, dir: nil, worktree: nil)
        var done: (@MainActor (Bool) -> Void)?
        changes.deliver = { _, _, finish in done = finish }
        let note = DiffNote(path: "a.swift", lineIndex: 1, lineNumber: 2, text: "Rename")
        changes.notes[tab] = [note]

        changes.sendNotes()
        try XCTUnwrap(done)(false)
        XCTAssertEqual(changes.notes[tab], [note])
        XCTAssertEqual(changes.sendingNotes, [])
    }

    /// What the delivery waits for: an agent that reports its state. One that quit leaves the
    /// shell at its prompt with nothing reported, and that doesn't take input.
    @MainActor
    func testAShellWhoseAgentQuitDoesntTakeInput() {
        XCTAssertFalse(TranscriptPanel.takesInput(TabRuntime(provider: .claude)))
        XCTAssertFalse(TranscriptPanel.takesInput(TabRuntime(provider: .codex)))
        XCTAssertFalse(TranscriptPanel.takesInput(TabRuntime(provider: .shell)))
        XCTAssertTrue(TranscriptPanel.takesInput(TabRuntime(provider: .claude, statusState: .idle)))
        XCTAssertTrue(TranscriptPanel.takesInput(TabRuntime(provider: .codex, agentConnected: true, tuiReady: true)))
    }

    func testViewedMarkGoesWhenTheChangeMoves() {
        let file = ChangedFile(path: "a", added: 3, removed: 1, status: .modified)
        let marks = ["a": ViewedMarks.signature(file, blob: "b1")]
        XCTAssertEqual(ViewedMarks.kept(marks, files: [file], blobs: ["a": "b1"]), marks)
        // Same counts, other content: an edit that swapped one line for another.
        XCTAssertEqual(ViewedMarks.kept(marks, files: [file], blobs: ["a": "b2"]), [:])
        let more = ChangedFile(path: "a", added: 4, removed: 1, status: .modified)
        XCTAssertEqual(ViewedMarks.kept(marks, files: [more], blobs: ["a": "b1"]), [:])
        let gone = ChangedFile(path: "a", added: 0, removed: 5, status: .deleted)
        XCTAssertEqual(ViewedMarks.kept(marks, files: [gone], blobs: [:]), [:])
        // A path git can no longer hash.
        XCTAssertEqual(ViewedMarks.kept(marks, files: [file], blobs: ["a": ""]), [:])
    }

    func testViewedMarkStaysWhileItsContentIsUnknown() {
        let file = ChangedFile(path: "a", added: 3, removed: 1, status: .modified)
        let marks = ["a": ViewedMarks.signature(file, blob: "b1")]
        XCTAssertEqual(ViewedMarks.kept(marks, files: [file], blobs: nil), marks)
        XCTAssertEqual(ViewedMarks.kept(marks, files: [file], blobs: [:]), marks)
    }

    func testViewedMarkOnAPathGitCantHashFollowsItsCounts() {
        let module = ChangedFile(path: "vendor", added: 1, removed: 1, status: .modified)
        let marks = ["vendor": ViewedMarks.signature(module, blob: "")]
        XCTAssertEqual(ViewedMarks.kept(marks, files: [module], blobs: ["vendor": ""]), marks)
        let moved = ChangedFile(path: "vendor", added: 2, removed: 1, status: .modified)
        XCTAssertEqual(ViewedMarks.kept(marks, files: [moved], blobs: ["vendor": ""]), [:])
    }

    func testViewedMarksDropForFilesNoLongerListed() {
        let a = ChangedFile(path: "a", added: 1, removed: 0, status: .untracked)
        let b = ChangedFile(path: "b", added: 0, removed: 2, status: .deleted)
        let marks = ["a": ViewedMarks.signature(a, blob: "x"), "b": ViewedMarks.signature(b, blob: nil)]
        XCTAssertEqual(ViewedMarks.kept(marks, files: [b], blobs: [:]), ["b": marks["b"]!])
        XCTAssertEqual(ViewedMarks.kept(marks, files: [], blobs: nil), [:])
    }

    func testViewedMarksStayWhenTheListingFailed() {
        let a = ChangedFile(path: "a", added: 1, removed: 0, status: .modified)
        let marks = ["a": ViewedMarks.signature(a, blob: "x")]
        XCTAssertEqual(ViewedMarks.kept(marks, files: [], blobs: nil, ok: false), marks)
        let wrong = ChangedFile(path: "a", added: 1, removed: 0, status: .added)
        XCTAssertEqual(ViewedMarks.kept(marks, files: [wrong], blobs: ["a": "y"], ok: false), marks)
    }

    func testViewedMarksStayForFilesLeftOutOfATruncatedListing() {
        let a = ChangedFile(path: "a", added: 1, removed: 0, status: .modified)
        let b = ChangedFile(path: "b", added: 2, removed: 0, status: .untracked)
        let marks = ["a": ViewedMarks.signature(a, blob: "x"), "b": ViewedMarks.signature(b, blob: "y")]
        XCTAssertEqual(ViewedMarks.kept(marks, files: [a], blobs: ["a": "x"], truncated: true), marks)
        // A listed file still loses its mark when its change moved.
        XCTAssertEqual(ViewedMarks.kept(marks, files: [a], blobs: ["a": "z"], truncated: true), ["b": marks["b"]!])
    }

    func testViewedLabel() {
        XCTAssertNil(ViewedMarks.label(viewed: 0, of: 5))
        XCTAssertEqual(ViewedMarks.label(viewed: 2, of: 5), "2/5 viewed")
    }

    func testBlobIDsFollowTheContent() throws {
        let repo = try makeRepo()
        let before = try XCTUnwrap(Git.blobIDs(dir: repo, paths: ["sub/file.txt"]))
        XCTAssertEqual(before["sub/file.txt"]?.count, 40)
        try "two\n".write(toFile: repo + "/sub/file.txt", atomically: true, encoding: .utf8)
        XCTAssertNotEqual(Git.blobIDs(dir: repo, paths: ["sub/file.txt"]), before)
        XCTAssertEqual(Git.blobIDs(dir: repo, paths: []), [:])
    }

    func testBlobIDsGiveEmptyForWhatGitCantHash() throws {
        let repo = try makeRepo()
        let id = try XCTUnwrap(Git.blobIDs(dir: repo, paths: ["sub/file.txt"])?["sub/file.txt"])
        // A folder (a submodule's) and a file gone meanwhile, before and after a file that hashes.
        XCTAssertEqual(Git.blobIDs(dir: repo, paths: ["sub", "sub/file.txt", "missing"]),
                       ["sub": "", "sub/file.txt": id, "missing": ""])
    }

    func testBlobIDsAreUnknownWhenGitDoesNotRun() {
        XCTAssertNil(Git.blobIDs(dir: "/nonexistent-\(UUID().uuidString)", paths: ["a"]))
    }
}
