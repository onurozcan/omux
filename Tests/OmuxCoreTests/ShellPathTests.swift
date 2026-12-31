import XCTest
@testable import OmuxCore

final class ShellPathTests: XCTestCase {
    /// Programs were looked for in the login shell, which doesn't read .zshrc: what nvm, bun and
    /// the like put there counted as not installed.
    func testFindsWhatTheShellWould() throws {
        let fm = FileManager.default
        let dir = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? fm.removeItem(at: dir) }
        for (name, mode) in [("a", 0o600), ("b", 0o700), ("c", 0o700)] {
            let folder = dir.appendingPathComponent(name)
            try fm.createDirectory(at: folder, withIntermediateDirectories: true)
            try "#!/bin/sh\n".write(to: folder.appendingPathComponent("tool"), atomically: true, encoding: .utf8)
            try fm.setAttributes([.posixPermissions: mode], ofItemAtPath: folder.appendingPathComponent("tool").path)
        }
        let path = ["none", "a", "b", "c"].map { dir.appendingPathComponent($0).path }.joined(separator: ":")
        XCTAssertEqual(ShellPath.find("tool", on: path), dir.path + "/b/tool", "the first one that can be run")
        XCTAssertNil(ShellPath.find("tools", on: path))
        XCTAssertNotNil(ShellPath.find("git"))
    }

    /// Git is run in folders that aren't trusted: a git-lfs of their own must not be what it finds.
    func testARepositoryPutsNothingOnThePath() {
        XCTAssertEqual(ShellPath.absolute("./node_modules/.bin:/a/bin:node_modules/.bin:.:/usr/bin"), "/a/bin:/usr/bin")
        let result = Git.run(["-c", "alias.path=!printf %s \"$PATH\"", "path"], in: FileManager.default.temporaryDirectory.path)
        // Git puts its own folder in front.
        XCTAssertTrue(result.out.hasSuffix(ShellPath.absolute), result.out + result.err)
    }
}
