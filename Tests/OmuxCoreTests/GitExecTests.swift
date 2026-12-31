import XCTest
@testable import OmuxCore

/// Running a command must end when the command ends, not when the last process holding its
/// output does. A hook, a dotfile or a shell command can leave a background child behind.
final class GitExecTests: XCTestCase {
    func testLoginReturnsWhenTheShellExitsDespiteABackgroundChild() throws {
        #if os(Linux)
        throw XCTSkip("Linux's Foundation reports the exit only once the background child closes the inherited pipes")
        #else
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString).path
        try FileManager.default.createDirectory(atPath: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(atPath: dir) }
        let start = Date()
        // The sleep inherits stdout and stderr and keeps them open after the shell exits.
        let result = Git.login("sleep 20 & echo done", in: dir)
        let elapsed = Date().timeIntervalSince(start)
        XCTAssertLessThan(elapsed, 5, "waited \(elapsed)s for a background child to close the output pipe")
        XCTAssertTrue(result.out.contains("done"), "out=<\(result.out)> err=<\(result.err)>")
        #endif
    }

    func testRunKillsACommandPastItsTimeout() {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/bin/sleep")
        process.arguments = ["30"]
        let start = Date()
        let result = ChildProcess.run(process, timeout: 1)
        let elapsed = Date().timeIntervalSince(start)
        XCTAssertLessThan(elapsed, 4, "waited \(elapsed)s for a timed-out command")
        XCTAssertEqual(result.status, -1)
        XCTAssertTrue(String(decoding: result.err, as: UTF8.self).contains("Timed out"), "err=<\(String(decoding: result.err, as: UTF8.self))>")
    }

    private func shell(_ script: String) -> Process {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/bin/sh")
        process.arguments = ["-c", script]
        process.standardInput = FileHandle.nullDevice
        return process
    }

    /// Every session starting at once asked for the PATH and for Git on all threads there are.
    /// Reading the output took one thread more, so with a dozen commands none ever finished.
    func testManyCommandsAtOnceAllFinish() {
        let count = 60, all = DispatchGroup(), lock = NSLock()
        nonisolated(unsafe) var good = 0
        for index in 0..<count {
            all.enter()
            let process = shell("sleep 0.\(index % 3); echo hi; echo no >&2")
            let work: @Sendable () -> Void = {
                let result = ChildProcess.run(process, timeout: 20)
                lock.withLock { if result.status == 0, result.out.count == 3, result.err.count == 3 { good += 1 } }
                all.leave()
            }
            switch index % 3 {
            case 0: Task.detached(priority: .utility) { work() }
            case 1: Task.detached(priority: .userInitiated) { work() }
            default: DispatchQueue.global(qos: .utility).async(execute: work)
            }
        }
        XCTAssertEqual(all.wait(timeout: .now() + 25), .success)
        XCTAssertEqual(lock.withLock { good }, count)
    }

    func testOutputIsReadWholeAndACommandsTimeIsItsOwn() {
        let long = ChildProcess.run(shell("head -c 3000000 /dev/zero; head -c 200000 /dev/zero >&2; exit 3"), timeout: 20)
        XCTAssertEqual(long.status, 3)
        XCTAssertEqual(long.out.count, 3_000_000)
        XCTAssertEqual(long.err.count, 200_000)
        XCTAssertEqual(ChildProcess.run(shell("echo a; echo b >&2; echo c"), mergingErrors: true).out, Data("a\nb\nc\n".utf8))

        #if !os(Linux)   // where Foundation reports the exit only once the one left behind closes the pipes
        // One it leaves behind holds the pipes: the command is done all the same.
        let before = Date()
        XCTAssertEqual(ChildProcess.run(shell("sleep 20 & echo done")).out, Data("done\n".utf8))
        XCTAssertLessThan(Date().timeIntervalSince(before), 5)
        #endif

        // One that prints without end is stopped on time.
        let start = Date()
        let endless = ChildProcess.run(shell("while :; do echo x; done"), timeout: 0.5)
        XCTAssertLessThan(Date().timeIntervalSince(start), 5)
        XCTAssertEqual(endless.status, -1)
        XCTAssertFalse(endless.out.isEmpty)
    }
}
