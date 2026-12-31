import SwiftUI
import XCTest
@testable import omux

@MainActor
final class ProjectFilesTests: XCTestCase {
    private var base: URL!

    override func setUp() async throws {
        base = FileManager.default.temporaryDirectory.appendingPathComponent("omux-files-\(UUID().uuidString)", isDirectory: true)
        for path in ["src/main.swift", "src/deep/inner.swift", "docs/guide.md", "README.md"] { try write(path) }
    }

    override func tearDown() async throws { try? FileManager.default.removeItem(at: base) }

    private func write(_ path: String) throws {
        let url = base.appendingPathComponent(path)
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data("x".utf8).write(to: url)
    }

    // MARK: The folder listed

    #if DEBUG
    func testOnlyTheSelectedSessionsFolderIsListed() {
        let one = TabItem(name: "one"), two = TabItem(name: "two", directory: "/studio.worktrees/fix")
        let store = Store(testing: [TabGroup(name: "API", directory: "/api", tabs: [one]),
                                    TabGroup(name: "Studio", directory: "/studio", tabs: [two])])
        store.selectedTabID = one.id
        XCTAssertEqual(store.filesRoot.path, "/api")
        store.selectedTabID = two.id
        XCTAssertEqual(store.filesRoot.path, "/studio.worktrees/fix", "a worktree session has its own folder")
    }

    func testAnotherSessionsServersAreNotShown() {
        let one = TabItem(name: "one"), two = TabItem(name: "two")
        let store = Store(testing: [TabGroup(name: "API", directory: "/api", tabs: [one, two])])
        store.selectedTabID = one.id
        store.mentions = (one.id, ["http://localhost:3000"])
        XCTAssertEqual(store.mentionedURLs, ["http://localhost:3000"])
        store.selectedTabID = two.id
        XCTAssertEqual(store.mentionedURLs, [])
    }

    func testWithoutASessionTheProjectOnShowIsListed() {
        let one = TabItem(name: "one")
        let first = TabGroup(name: "API", directory: "/api", tabs: [one]), empty = TabGroup(name: "Studio", directory: "/studio", tabs: [])
        let store = Store(testing: [first, empty])
        let rail = RailState.shared, previous = rail.shownGroupID
        defer { rail.shownGroupID = previous }
        store.selectedTabID = nil
        rail.shownGroupID = nil
        XCTAssertEqual(store.filesRoot.path, "/api")
        rail.shownGroupID = empty.id
        XCTAssertEqual(store.selectedGroup?.id, empty.id)
        XCTAssertEqual(store.filesRoot.path, "/studio")
        store.selectedTabID = one.id
        XCTAssertEqual(store.selectedGroup?.id, first.id)
        XCTAssertEqual(store.filesRoot.path, "/api")
    }
    #endif

    // MARK: Its rows

    func testAnEmptyFolderSaysSoOnceItIsRead() async throws {
        let base = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: base, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: base) }
        let folder = FolderFiles(root: base)
        XCTAssertFalse(folder.isEmpty, "not read yet")
        folder.follow(true, byDate: false)
        for _ in 0..<100 where !folder.isEmpty { try await Task.sleep(for: .milliseconds(20)) }
        XCTAssertTrue(folder.isEmpty)
        XCTAssertTrue(folder.rows.isEmpty)
        try Data().write(to: base.appendingPathComponent(".hidden"))
        for _ in 0..<200 where folder.rows.isEmpty { try await Task.sleep(for: .milliseconds(20)) }
        XCTAssertEqual(folder.rows.first?.note?.text, "Only hidden files here")
        XCTAssertTrue(folder.isEmpty)
        for name in ["b.txt", "a.txt"] { try Data().write(to: base.appendingPathComponent(name)) }
        for _ in 0..<200 where folder.rows.count < 2 { try await Task.sleep(for: .milliseconds(20)) }
        XCTAssertEqual(folder.rows.map(\.name), ["a.txt", "b.txt"], "by name, not by when they changed")
        folder.follow(false, byDate: false)
    }

    /// What a folder doesn't list is said under its own entries, not at the end of them all.
    func testAFolderSaysWhatItDoesNotListInItsPlace() async throws {
        let locked = base.appendingPathComponent("docs")
        try FileManager.default.setAttributes([.posixPermissions: 0], ofItemAtPath: locked.path)
        defer { try? FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: locked.path) }
        for index in 0..<FileNode.most { try write("src/f\(index).txt") }
        let folder = FolderFiles(root: base)
        folder.follow(true, byDate: false)
        defer { folder.follow(false, byDate: false) }
        try await waitUntil("listed") { !folder.rows.isEmpty }
        for name in ["docs", "src"] { folder.setOpen(try XCTUnwrap(folder.rows.first { $0.name == name }).id, true) }
        try await waitUntil("both said") { folder.rows.filter { $0.note != nil }.count == 2 }
        XCTAssertEqual(folder.rows[1].note?.text, "This folder can't be read")
        // "deep", main.swift and all but two of the files make the 500.
        XCTAssertEqual(folder.rows[folder.rows.count - 2].note?.text, "2 more not shown")
        XCTAssertEqual(folder.rows[folder.rows.count - 2].depth, 1)
        XCTAssertEqual(folder.rows.last?.name, "README.md")
        XCTAssertEqual(Set(folder.rows.map(\.id)).count, folder.rows.count)
        XCTAssertFalse(folder.isEmpty)
    }

    func testAFolderOpensInPlaceAndComesBackAsItWasLeft() async throws {
        let folder = FolderFiles.at(base)
        folder.follow(true, byDate: false)
        try await waitUntil("listed") { !folder.rows.isEmpty }
        XCTAssertEqual(folder.rows.map(\.name), ["docs", "src", "README.md"])

        let src = try XCTUnwrap(folder.rows.first { $0.name == "src" }).id
        folder.toggle(src)
        try await waitUntil("opened") { folder.rows.count == 5 }
        XCTAssertEqual(folder.rows.map(\.name), ["docs", "src", "deep", "main.swift", "README.md"])
        XCTAssertEqual(folder.rows.map(\.depth), [0, 0, 1, 1, 0])
        folder.shown = base.appendingPathComponent("README.md")

        // Another session's folder, and back: nothing is read or closed in between.
        XCTAssertFalse(FolderFiles.at(base.appendingPathComponent("docs")) === folder)
        let back = FolderFiles.at(base)
        XCTAssertEqual(back.rows.count, 5)
        XCTAssertEqual(back.open, [src])
        XCTAssertEqual(back.shown?.lastPathComponent, "README.md")

        folder.toggle(src)
        XCTAssertEqual(folder.rows.count, 3, "closing is at once")
        folder.toggle(src)
        XCTAssertEqual(folder.rows.count, 5, "and so is opening it again")
    }

    func testAFileMadeInAnOpenFolderShows() async throws {
        let folder = FolderFiles(root: base)
        folder.follow(true, byDate: false)
        try await waitUntil("listed") { !folder.rows.isEmpty }
        // The watcher tells of changes from when it began.
        try await Task.sleep(for: .milliseconds(300))
        try write("new.txt")
        try await waitUntil("the new file shows") { folder.rows.contains { $0.name == "new.txt" } }
    }

    func testOnlyChangesThatCanShowAreRead() {
        let roots = ["/private/var/p", "/var/p"], open: Set<String> = ["/var/p/src"]
        func listed(_ path: String, byDate: Bool = false) -> Bool { FolderFiles.listed([path], root: roots, open: open, byDate: byDate) }
        XCTAssertTrue(listed("/private/var/p/"), "the folder itself")
        XCTAssertTrue(listed("/private/var/p/src/"), "an open folder, spelled the other way")
        XCTAssertFalse(listed("/private/var/p/.build/debug/"), "a build")
        XCTAssertFalse(listed("/private/var/p/docs/"), "a closed folder")
        XCTAssertTrue(listed("/private/var/p/docs/", byDate: true), "sorted by date, it moves in the list")
        XCTAssertFalse(listed("/private/var/p/docs/deep/", byDate: true))
        XCTAssertTrue(listed("/elsewhere"), "unknown: read rather than missed")
    }

    /// A link to any other folder shows it in Finder.
    func testFoldersTheListCannotHave() {
        let folder = FolderFiles(root: base)
        for (path, has) in ["src": true, "src/deep": true, ".": false, "..": false, "../shared": false, ".github/workflows": false, "src/node_modules/x": false] {
            XCTAssertEqual(folder.has(base.appendingPathComponent(path).standardized.path), has, path)
        }
    }

    #if DEBUG
    /// The editor kept the keyboard behind another tab, and what was typed went on into its file.
    func testBehindAnotherTabItHasNoKeyboard() async throws {
        final class Shown: ObservableObject { @Published var files = true }
        struct Panel: View {
            @ObservedObject var shown: Shown
            let root: URL, store: Store
            var body: some View { FilePanel(root: root, theme: .black, visible: shown.files).environmentObject(store) }
        }
        let shown = Shown(), frame = NSRect(x: 0, y: 0, width: 400, height: 600)
        let panel = NSHostingView(rootView: Panel(shown: shown, root: base, store: Store(testing: [])))
        let window = NSWindow(contentRect: frame.offsetBy(dx: -4000, dy: -4000), styleMask: [.borderless], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        let content = NSView(frame: frame), editor = PageWebView(frame: frame), chat = TranscriptPageView(frame: frame)
        panel.frame = frame
        for view in [panel, editor, chat] { content.addSubview(view) }
        window.contentView = content
        window.orderBack(nil)
        defer { window.orderOut(nil) }

        for (page, keeps) in [(editor, false), (chat, true)] {
            shown.files = true
            try await Task.sleep(for: .milliseconds(100))
            XCTAssertTrue(window.makeFirstResponder(page))
            shown.files = false
            try await Task.sleep(for: .milliseconds(200))
            XCTAssertEqual(window.firstResponder === page, keeps, keeps ? "the chat isn't in this panel" : "the editor's page")
        }
    }
    #endif

    func testAnOpenFileLeavesRoomForTheList() {
        typealias Split = FilesSplit<Never, Never>
        XCTAssertEqual(Split.height(of: 700, share: 0.38, open: false, folded: true), 700)
        XCTAssertEqual(Split.height(of: 700, share: 0.4, open: true, folded: false), 280)
        XCTAssertEqual(Split.height(of: 700, share: 0.4, open: true, folded: true), Split.header)
        XCTAssertEqual(Split.height(of: 700, share: 0.9, open: true, folded: false), 520, "the file keeps 180 points")
        XCTAssertGreaterThan(Split.height(of: 700, share: 0.05, open: true, folded: false), 100, "and the list three rows")
        XCTAssertLessThanOrEqual(Split.height(of: 150, share: 0.5, open: true, folded: false), 75)
    }
}
