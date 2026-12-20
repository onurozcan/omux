import XCTest
@testable import omux

final class ProjectNotesTests: XCTestCase {
    private var folder: URL!

    override func setUpWithError() throws {
        folder = FileManager.default.temporaryDirectory.appendingPathComponent("omux-notes-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: folder)
    }

    private var file: URL { folder.appendingPathComponent(ProjectNotes.fileName) }

    /// A page for the test folder that has read its file once, as the panel's has when it shows.
    private func open(_ url: URL? = nil) -> NotesDocument {
        let document = NotesDocument(place: NotesPlace(url: url ?? file, inProject: true), following: false)
        document.take(NotesDocument.read(document.url))
        return document
    }

    private func onDisk(_ url: URL? = nil) -> String? {
        try? String(contentsOf: url ?? file, encoding: .utf8)
    }

    /// Writes as another program would, with a date the page can tell from its own.
    private func writeElsewhere(_ text: String, to url: URL? = nil, after seconds: TimeInterval = 5) throws {
        let url = url ?? file
        try Data(text.utf8).write(to: url)
        try FileManager.default.setAttributes([.modificationDate: Date().addingTimeInterval(seconds)], ofItemAtPath: url.path)
    }

    // MARK: Where

    func testALocalProjectKeepsItsNotesInItsFolder() {
        let elsewhere = URL(fileURLWithPath: "/nowhere/Notes", isDirectory: true)
        let place = ProjectNotes.place(directory: "/Users/someone/code/api/", host: nil, id: UUID(), elsewhere: elsewhere)
        XCTAssertEqual(place.url.path, "/Users/someone/code/api/notes-omux.md")
        XCTAssertTrue(place.inProject)

        let home = ProjectNotes.place(directory: "~/code/web", host: "", id: UUID(), elsewhere: elsewhere)
        XCTAssertEqual(home.url.path, NSHomeDirectory() + "/code/web/notes-omux.md")
        XCTAssertTrue(home.inProject)

        // The same folder is the same notes, however it was written and whichever entry it is.
        let again = ProjectNotes.place(directory: "/Users/someone/code/../code/api", host: nil, id: UUID(), elsewhere: elsewhere)
        XCTAssertEqual(again, place)
    }

    func testAProjectWithNoFolderHereKeepsItsNotesWithOmux() {
        let elsewhere = URL(fileURLWithPath: "/nowhere/Notes", isDirectory: true)
        let id = UUID()
        let remote = ProjectNotes.place(directory: "/srv/app", host: "build-box", id: id, elsewhere: elsewhere)
        XCTAssertFalse(remote.inProject)
        XCTAssertEqual(remote.url.deletingLastPathComponent().path, "/nowhere/Notes")
        XCTAssertTrue(remote.url.lastPathComponent.hasPrefix("app-"))
        XCTAssertTrue(remote.url.lastPathComponent.hasSuffix(".md"))
        // Another machine's folder of the same name is another project.
        let other = ProjectNotes.place(directory: "/srv/app", host: "other-box", id: id, elsewhere: elsewhere)
        XCTAssertNotEqual(other.url, remote.url)
        XCTAssertEqual(ProjectNotes.place(directory: "/srv/app", host: "build-box", id: UUID(), elsewhere: elsewhere), remote)

        let bare = ProjectNotes.place(directory: nil, host: nil, id: id, elsewhere: elsewhere)
        XCTAssertFalse(bare.inProject)
        XCTAssertTrue(bare.url.lastPathComponent.hasPrefix("project-"))
        XCTAssertEqual(ProjectNotes.place(directory: "", host: nil, id: id, elsewhere: elsewhere), bare)
        XCTAssertNotEqual(ProjectNotes.place(directory: nil, host: nil, id: UUID(), elsewhere: elsewhere), bare)

        // Nothing of a folder's name can lead out of omux's folder or hide the file.
        let odd = ProjectNotes.place(directory: "/srv/..hidden dir/élan vital", host: "h", id: id, elsewhere: elsewhere)
        XCTAssertEqual(odd.url.deletingLastPathComponent().path, "/nowhere/Notes")
        XCTAssertFalse(odd.url.lastPathComponent.hasPrefix("."))
        XCTAssertFalse(odd.url.lastPathComponent.contains("/"))
        XCTAssertFalse(odd.url.lastPathComponent.contains(" "))
    }

    @MainActor
    func testTypingInAProjectWithNoSessionsAutosavesInItsOwnFolder() async throws {
        let second = folder.appendingPathComponent("second", isDirectory: true)
        try FileManager.default.createDirectory(at: second, withIntermediateDirectories: false)
        let prior = TabGroup(name: "Prior", directory: folder.path, tabs: [TabItem(name: "Session")])
        let empty = TabGroup(name: "New", directory: second.path)
        let rail = RailState()
        rail.shownGroupID = empty.id
        let shown = try XCTUnwrap(rail.shownGroup(in: [prior, empty], selected: prior))
        let document = NotesDocument(place: ProjectNotes.place(for: shown))
        let expected = second.appendingPathComponent("notes-omux.md")
        XCTAssertEqual(document.url, expected.standardizedFileURL)

        try await waitUntil { document.state == .ready }
        XCTAssertNil(onDisk(expected))
        document.edit("# Plan\n- Test")
        try await waitUntil { self.onDisk(expected) != nil }
        XCTAssertEqual(onDisk(expected), "# Plan\n- Test\n")
        XCTAssertEqual(open(expected).text, "# Plan\n- Test")
        XCTAssertNil(onDisk())
        XCTAssertEqual(rail.shownGroup(in: [prior], selected: prior)?.id, prior.id)
    }

    @MainActor
    private func waitUntil(_ condition: () -> Bool) async throws {
        let end = ContinuousClock.now + .seconds(5)
        while !condition() {
            guard ContinuousClock.now < end else { return XCTFail("Timed out waiting for Notes") }
            try await Task.sleep(for: .milliseconds(50))
        }
    }

    // MARK: The file

    func testBookmarkKeepsUnsavedTypingAndAvoidsRepeatingTheSameReply() {
        let page = open()
        page.edit("Current draft")
        page.appendReply("**Reviewed** the change.")
        page.appendReply("**Reviewed** the change.")
        XCTAssertTrue(page.savedOnDisk)
        XCTAssertEqual(onDisk(), "Current draft\n\n**Reviewed** the change.\n")
    }

    func testTypingMakesTheFileAndEmptyingTakesItAway() {
        let document = open()
        XCTAssertEqual(document.state, .ready)
        XCTAssertEqual(document.text, "")
        XCTAssertNil(onDisk(), "nothing is made until something is typed")

        document.edit("ship the fix\n- then the docs")
        document.save()
        XCTAssertEqual(onDisk(), "ship the fix\n- then the docs\n")
        XCTAssertNil(document.problem)

        // The same page comes back: the last line's ending is the file's, not the page's.
        XCTAssertEqual(open().text, "ship the fix\n- then the docs")

        document.edit("")
        document.save()
        XCTAssertFalse(FileManager.default.fileExists(atPath: file.path))
    }

    func testAnEmptyLineAtTheEndSurvives() {
        let document = open()
        document.edit("one\n")
        document.save()
        XCTAssertEqual(onDisk(), "one\n\n")
        XCTAssertEqual(open().text, "one\n")
    }

    func testThePageFollowsTheFileWhenNothingIsTyped() throws {
        let document = open()
        document.edit("mine")
        document.save()

        try writeElsewhere("from the agent\n")
        document.take(NotesDocument.read(file))
        XCTAssertEqual(document.text, "from the agent")
        XCTAssertFalse(document.changedOnDisk)

        // Deleted by someone else: the page empties with it, and saving makes no file.
        try FileManager.default.removeItem(at: file)
        document.take(NotesDocument.read(file))
        XCTAssertEqual(document.text, "")
        document.save()
        XCTAssertFalse(FileManager.default.fileExists(atPath: file.path))
    }

    func testTypingIsNeverWrittenOverAnothersChange() throws {
        let document = open()
        document.edit("first")
        document.save()

        // Typed, and before it is saved the file is written by someone else.
        document.edit("first, and mine")
        try writeElsewhere("first, and theirs\n")
        document.save()
        XCTAssertEqual(onDisk(), "first, and theirs\n", "a save looks before it writes")

        document.take(NotesDocument.read(file))
        XCTAssertTrue(document.changedOnDisk)
        XCTAssertEqual(document.text, "first, and mine", "the typing stays on the page until one is chosen")
        document.save()
        XCTAssertEqual(onDisk(), "first, and theirs\n")

        document.reload()
        XCTAssertFalse(document.changedOnDisk)
        XCTAssertEqual(document.text, "first, and theirs")
        document.save()
        XCTAssertEqual(onDisk(), "first, and theirs\n")
    }

    func testKeepMineWritesOverTheChange() throws {
        let document = open()
        document.edit("first")
        document.save()
        document.edit("mine")
        try writeElsewhere("theirs\n")
        document.take(NotesDocument.read(file))
        XCTAssertTrue(document.changedOnDisk)

        document.keepMine()
        XCTAssertFalse(document.changedOnDisk)
        XCTAssertEqual(onDisk(), "mine\n")
        XCTAssertEqual(document.text, "mine")
    }

    func testClearingNotesStillConflictsWithAnOutsideEditAfterSwitchingProjects() throws {
        try writeElsewhere("base\n")
        var document: NotesDocument? = open()
        document?.edit("")
        try writeElsewhere("other\n", after: 10)
        document?.take(NotesDocument.read(file))
        document = nil

        let next = open()
        XCTAssertTrue(next.changedOnDisk)
        XCTAssertEqual(next.text, "")
        XCTAssertEqual(onDisk(), "other\n")
        next.reload()
        XCTAssertEqual(next.text, "other")
    }

    func testOutsideDeletionStillConflictsWithADraftAfterSwitchingProjects() throws {
        try writeElsewhere("base\n")
        var document: NotesDocument? = open()
        document?.edit("draft")
        try FileManager.default.removeItem(at: file)
        document?.take(NotesDocument.read(file))
        document = nil

        let next = open()
        next.save()
        XCTAssertTrue(next.changedOnDisk)
        XCTAssertNil(onDisk())
        next.keepMine()
        XCTAssertEqual(onDisk(), "draft\n")
    }

    func testKeepMineCanRestoreTheOriginalText() throws {
        try writeElsewhere("base\n")
        let document = open()
        document.edit("draft")
        try writeElsewhere("other\n", after: 10)
        document.take(NotesDocument.read(file))
        document.edit("base")
        document.keepMine()
        XCTAssertFalse(document.changedOnDisk)
        XCTAssertEqual(onDisk(), "base\n")
    }

    func testATouchOrTheSameTextIsNoConflict() throws {
        let document = open()
        document.edit("same")
        document.save()

        // Touched and not changed, with typing waiting: the typing is still saved.
        document.edit("same, and more")
        try writeElsewhere("same\n")
        document.take(NotesDocument.read(file))
        XCTAssertFalse(document.changedOnDisk)
        document.save()
        XCTAssertEqual(onDisk(), "same, and more\n")

        // Someone wrote exactly what was typed.
        document.edit("agreed")
        try writeElsewhere("agreed\n", after: 10)
        document.take(NotesDocument.read(file))
        XCTAssertFalse(document.changedOnDisk)
        XCTAssertEqual(document.text, "agreed")
    }

    func testAFileThatIsNotTextIsLeftAlone() throws {
        let bytes = Data([0xFF, 0xFE, 0x00, 0xC3, 0x28])
        try bytes.write(to: file)
        let document = open()
        guard case .unreadable = document.state else { return XCTFail("\(document.state)") }
        document.edit("typed over it")
        document.save()
        XCTAssertEqual(try Data(contentsOf: file), bytes)

        let large = Data(repeating: 0x61, count: NotesDocument.most + 1)
        try large.write(to: file)
        guard case .unreadable = NotesDocument.read(file) else { return XCTFail("a file too large was read") }
    }

    func testALinkedNotesFileStaysALink() throws {
        let real = folder.appendingPathComponent("shared.md")
        try Data("shared\n".utf8).write(to: real)
        try FileManager.default.createSymbolicLink(at: file, withDestinationURL: real)

        let document = open()
        XCTAssertEqual(document.text, "shared")
        document.edit("shared, and more")
        document.save()
        XCTAssertEqual(onDisk(real), "shared, and more\n")
        XCTAssertNotNil(try? FileManager.default.destinationOfSymbolicLink(atPath: file.path), "the link was replaced by a file")

        // Emptied, the file it links to is emptied and both stay.
        document.edit("")
        document.save()
        XCTAssertEqual(onDisk(real), "")
        XCTAssertNotNil(try? FileManager.default.destinationOfSymbolicLink(atPath: file.path))
    }

    func testTypingThatCouldNotBeSavedIsKeptForTheNextPage() {
        // The project's folder is gone: there is nowhere to write.
        let missing = folder.appendingPathComponent("gone", isDirectory: true).appendingPathComponent(ProjectNotes.fileName)
        var document: NotesDocument? = open(missing)
        XCTAssertEqual(document?.state, .ready)
        document?.edit("not lost")
        document?.save()
        XCTAssertNotNil(document?.problem)
        XCTAssertFalse(FileManager.default.fileExists(atPath: missing.deletingLastPathComponent().path), "a note must not make a project's folder")

        document = nil
        let next = open(missing)
        XCTAssertEqual(next.text, "not lost")

        // The folder is back: the next save writes it, and the notice goes.
        try? FileManager.default.createDirectory(at: missing.deletingLastPathComponent(), withIntermediateDirectories: true)
        next.edit("not lost.")
        next.save()
        XCTAssertNil(next.problem)
        XCTAssertEqual(onDisk(missing), "not lost.\n")
    }

    func testAPageGoingAwayWritesWhatWasTyped() {
        var document: NotesDocument? = open()
        document?.edit("typed a moment before the tab was left")
        document = nil
        XCTAssertEqual(onDisk(), "typed a moment before the tab was left\n")
    }

    func testNotesKeptWithOmuxMakeTheirFolder() {
        let own = folder.appendingPathComponent("Notes", isDirectory: true).appendingPathComponent("app-1a2b3c4d.md")
        let document = NotesDocument(place: NotesPlace(url: own, inProject: false), following: false)
        document.take(NotesDocument.read(own))
        document.edit("kept here")
        document.save()
        XCTAssertNil(document.problem)
        XCTAssertEqual(onDisk(own), "kept here\n")
    }
}
