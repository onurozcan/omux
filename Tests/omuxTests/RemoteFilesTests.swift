import XCTest
@testable import omux

/// Where a file from another machine is copied to here.
final class RemoteFilesTests: XCTestCase {
    private let files = RemoteHost.mirrorRoot.appendingPathComponent("devbox/files", isDirectory: true).standardizedFileURL.path

    func testAnOrdinaryPathMapsUnderTheHostsFiles() throws {
        let local = try XCTUnwrap(RemoteFiles.localURL(host: "devbox", path: "/home/u/p/file.txt"))
        XCTAssertEqual(local.standardizedFileURL.path, files + "/home/u/p/file.txt")
        let home = try XCTUnwrap(RemoteFiles.localURL(host: "devbox", path: "~/p/file.txt"))
        XCTAssertEqual(home.standardizedFileURL.path, files + "/~/p/file.txt")
    }

    func testDotDotNeverLeavesTheHostsFiles() throws {
        // ".." at "/" stays at "/", as the shell there does: the same file, copied inside.
        let rooted = try XCTUnwrap(RemoteFiles.localURL(host: "devbox", path: "/a/../../../../../../tmp/x"))
        XCTAssertEqual(rooted.standardizedFileURL.path, files + "/tmp/x")
        let home = try XCTUnwrap(RemoteFiles.localURL(host: "devbox", path: "~/p/../q/x"))
        XCTAssertEqual(home.standardizedFileURL.path, files + "/~/q/x")
        // Above the home folder, or above wherever a relative path starts, is refused, not remapped.
        for path in ["~/../../tmp/x", "../../tmp/x", "~/..", "a/../../x"] {
            XCTAssertNil(RemoteFiles.normalized(path), path)
            XCTAssertNil(RemoteFiles.localURL(host: "devbox", path: path), path)
        }
        XCTAssertEqual(RemoteFiles.normalized("/a/../../../../../../tmp/x"), "/tmp/x")
        XCTAssertEqual(RemoteFiles.normalized("/./a/./../b//x"), "/b/x")
        XCTAssertEqual(RemoteFiles.normalized("~/a/../b"), "~/b")
        XCTAssertEqual(RemoteFiles.normalized("~"), "~")
    }

    /// The listing as a machine makes it, run here: 600 names, and how many more there are.
    func testALongFolderSaysHowManyAreLeftOut() throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: folder) }
        func list() throws -> [RemoteFiles.Entry] {
            let process = Process(), pipe = Pipe()
            process.executableURL = URL(fileURLWithPath: "/bin/sh")
            process.arguments = ["-c", RemoteFiles.listing]
            process.currentDirectoryURL = folder
            process.standardOutput = pipe
            try process.run()
            return try XCTUnwrap(RemoteFiles.listed(String(decoding: pipe.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self))).entries
        }
        try FileManager.default.createDirectory(at: folder.appendingPathComponent("sub"), withIntermediateDirectories: true)
        for index in 0..<599 { try Data().write(to: folder.appendingPathComponent("f\(index)")) }
        let all = try list()
        XCTAssertEqual(all.count, 600)
        XCTAssertEqual(all.first?.name, "sub")
        XCTAssertNil(all.last?.note)
        for index in 599..<612 { try Data().write(to: folder.appendingPathComponent("f\(index)")) }
        let cut = try list()
        XCTAssertEqual(cut.count, 601)
        XCTAssertEqual(cut.last?.note, "13 more not shown")
        XCTAssertEqual(cut.dropLast().filter { $0.note != nil }.count, 0)
        XCTAssertNil(RemoteFiles.listed(""))
    }

    func testAHostNamedToClimbOutIsRefused() {
        XCTAssertNil(RemoteFiles.localURL(host: "..", path: "/x"))
    }
}
