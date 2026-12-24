import XCTest
@testable import omux

final class ProjectFilesTests: XCTestCase {
    private var base: URL!

    override func setUpWithError() throws {
        base = FileManager.default.temporaryDirectory.appendingPathComponent("omux-files-\(UUID().uuidString)", isDirectory: true)
        for path in ["Studio/src/main.swift", "Studio2/other.swift", "API/server.swift", "Studio.worktrees/fix/main.swift"] {
            let url = base.appendingPathComponent(path)
            try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try Data("x".utf8).write(to: url)
        }
    }

    override func tearDownWithError() throws { try? FileManager.default.removeItem(at: base) }

    private func path(_ name: String) -> String { base.appendingPathComponent(name).path }

    func testOnlyFilesInsideTheProjectAreMentioned() {
        let text = """
        Read \(path("API/server.swift")) and \(path("Studio2/other.swift"))
        Edited \(path("Studio/src/main.swift")):12, see /etc/hosts
        \(path("Studio"))/../API/server.swift
        """
        XCTAssertEqual(TermView.mentionedPaths(in: text, within: [path("Studio")]), [path("Studio/src/main.swift")])
        XCTAssertEqual(TermView.mentionedPaths(in: text, within: []), [])
    }

    func testAProjectReachedThroughASymlinkStillListsItsFiles() throws {
        let link = base.appendingPathComponent("link")
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: base.appendingPathComponent("Studio"))
        XCTAssertEqual(TermView.mentionedPaths(in: path("Studio/src/main.swift"), within: [link.path]), [path("Studio/src/main.swift")])
    }

    func testAWorktreeSessionListsItsOwnFolderAndItsProject() {
        let text = [path("Studio.worktrees/fix/main.swift"), path("Studio/src/main.swift"), path("API/server.swift")].joined(separator: "\n")
        XCTAssertEqual(TermView.mentionedPaths(in: text, within: [path("Studio.worktrees/fix"), path("Studio")]),
                       [path("Studio.worktrees/fix/main.swift"), path("Studio/src/main.swift")])
    }
}

#if DEBUG
extension ProjectFilesTests {
    @MainActor
    func testAnotherSessionsFilesAreNotShown() {
        let one = TabItem(name: "one"), two = TabItem(name: "two", directory: "/studio.worktrees/fix")
        let store = Store(testing: [TabGroup(name: "API", directory: "/api", tabs: [one]),
                                    TabGroup(name: "Studio", directory: "/studio", tabs: [two])])
        store.selectedTabID = one.id
        store.mentions = (one.id, ["/api/a.swift"])
        XCTAssertEqual(store.mentionedPaths, ["/api/a.swift"])
        store.selectedTabID = two.id
        XCTAssertEqual(store.mentionedPaths, [])
        XCTAssertEqual(store.fileFolders(of: one.id), ["/api"])
        XCTAssertEqual(store.fileFolders(of: two.id), ["/studio.worktrees/fix", "/studio"])
    }

    @MainActor
    func testWithoutASessionTheProjectOnShowIsListed() {
        let one = TabItem(name: "one")
        let first = TabGroup(name: "API", directory: "/api", tabs: [one]), empty = TabGroup(name: "Studio", directory: "/studio", tabs: [])
        let store = Store(testing: [first, empty])
        store.selectedTabID = nil
        XCTAssertEqual(store.filesProject(shown: empty.id)?.id, empty.id)
        XCTAssertEqual(store.filesProject(shown: nil)?.id, first.id)
        store.selectedTabID = one.id
        XCTAssertEqual(store.filesProject(shown: empty.id)?.id, first.id)
    }
}
#endif
