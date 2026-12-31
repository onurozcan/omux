import XCTest
@testable import omux

final class FileTreeTests: XCTestCase {
    private var folder: URL!

    override func setUpWithError() throws {
        folder = FileManager.default.temporaryDirectory.appendingPathComponent("omux-tree-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: folder)
    }

    private func make(_ path: String, folder isFolder: Bool = false, changed: TimeInterval? = nil) throws {
        let url = folder.appendingPathComponent(path)
        if isFolder {
            try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        } else {
            try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try Data("x".utf8).write(to: url)
        }
        if let changed {
            try FileManager.default.setAttributes([.modificationDate: Date(timeIntervalSince1970: changed)], ofItemAtPath: url.path)
        }
    }

    func testFoldersFirstThenByNameAndOnlyOpenFoldersAreRead() throws {
        try make("b.txt")
        try make("a10.txt")
        try make("a2.txt")
        try make("src/main.swift")
        try make("src/deep/inner.swift")
        try make("docs/guide.md")
        try make(".hidden")
        try make("node_modules/pkg/index.js")
        try make(".git/HEAD")

        let closed = FileNode.read(folder, expanded: [], byDate: false)
        XCTAssertEqual(closed.children?.map(\.name), ["docs", "src", "a2.txt", "a10.txt", "b.txt"])
        XCTAssertEqual(closed.children?.map(\.isDirectory), [true, true, false, false, false])
        XCTAssertTrue(closed.children?.allSatisfy { $0.children == nil } ?? false, "a folder not open is not read")

        // A folder is opened by the name its row goes by, as a click on it does: the listing can
        // spell a path another way than the folder asked for (/var and /private/var).
        let src = try XCTUnwrap(closed.children?.first { $0.name == "src" }?.id)
        let open = FileNode.read(folder, expanded: [src], byDate: false)
        let srcNode = open.children?.first { $0.name == "src" }
        XCTAssertEqual(srcNode?.children?.map(\.name), ["deep", "main.swift"])
        XCTAssertNil(srcNode?.children?.first?.children, "open folders only, however deep the tree goes")
        XCTAssertNil(open.children?.first { $0.name == "docs" }?.children)
        XCTAssertEqual(srcNode?.id, src, "a row keeps its name from one read to the next")

        // A folder open under one that is closed is not reached, and costs nothing.
        let orphan = FileNode.read(folder, expanded: [src + "/deep"], byDate: false)
        XCTAssertNil(orphan.children?.first { $0.name == "src" }?.children)

        let both = FileNode.read(folder, expanded: [src, src + "/deep"], byDate: false)
        XCTAssertEqual(both.children?.first { $0.name == "src" }?.children?.first?.children?.map(\.name), ["inner.swift"])
    }

    func testByDateNewestFirstWithinFoldersAndFiles() throws {
        try make("old.txt", changed: 1_000)
        try make("new.txt", changed: 3_000)
        try make("mid.txt", changed: 2_000)
        try make("zz", folder: true, changed: 5_000)
        try make("aa", folder: true, changed: 4_000)
        let tree = FileNode.read(folder, expanded: [], byDate: true)
        XCTAssertEqual(tree.children?.map(\.name), ["zz", "aa", "new.txt", "mid.txt", "old.txt"])
    }

    /// A folder that couldn't be read looked empty, and a long one complete.
    func testAFolderSaysWhatItDoesNotList() throws {
        let missing = FileNode.read(folder.appendingPathComponent("nothing here"), expanded: [], byDate: false)
        XCTAssertEqual(missing.children?.count, 0)
        XCTAssertEqual(missing.note?.text, "This folder can't be read")
        XCTAssertNotNil(missing.note?.reason)

        XCTAssertNil(FileNode.read(folder, expanded: [], byDate: false).note)
        try make(".DS_Store")
        XCTAssertNil(FileNode.read(folder, expanded: [], byDate: false).note, "the Finder's own, in a folder that is empty")
        try make("node_modules/pkg/index.js")
        XCTAssertEqual(FileNode.read(folder, expanded: [], byDate: false).note?.text, "Only hidden files here")

        for index in 0..<(FileNode.most + 20) { try make(String(format: "f%04d.txt", index)) }
        let long = FileNode.read(folder, expanded: [], byDate: false)
        XCTAssertEqual(long.children?.count, FileNode.most)
        XCTAssertEqual(long.children?.first?.name, "f0000.txt")
        XCTAssertEqual(long.note?.text, "20 more not shown")
    }
}
