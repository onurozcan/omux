import Foundation
#if canImport(Glibc)
import Glibc
#elseif canImport(Musl)
import Musl
#endif

/// Runs a command and collects what it printed. Done when the command exits, not when its
/// output closes: a hook, a dotfile or a `cmd &` can leave a background process holding the
/// pipes, and waiting for that one would block the caller for as long as it lives.
public enum ChildProcess {
    public struct Output {
        public var status: Int32
        public var out: Data
        public var err: Data
    }

    /// How long output may keep coming once the command has exited. With nothing else holding
    /// the pipes it ends at once, so this only costs time when something does.
    static let grace: TimeInterval = 0.5

    /// Runs `process`, set up but for its output, and waits. Past `timeout` seconds it is
    /// terminated, killed if it ignores that, and the result is a failure saying so.
    /// `mergingErrors` sends standard error into `out`, interleaved as printed.
    ///
    /// The caller's own thread reads the output. Read on a dispatch queue, as it was, it needed a
    /// second thread for each command: with every session starting at once all of them were
    /// callers waiting here, none was left to read, and omux never got its shell's PATH.
    public static func run(_ process: Process, timeout: TimeInterval? = nil, mergingErrors: Bool = false) -> Output {
        let outPipe = Pipe(), errPipe = Pipe(), exit = Pipe()
        process.standardOutput = outPipe
        process.standardError = mergingErrors ? outPipe : errPipe
        // A byte rather than closing it: a shell forked meanwhile may hold a copy of this end.
        // The handler keeps both ends open, so writing late, to nobody, does no harm.
        process.terminationHandler = { _ in
            var byte: UInt8 = 1
            _ = write(exit.fileHandleForWriting.fileDescriptor, &byte, 1)
        }
        do { try process.run() } catch { return Output(status: -1, out: Data(), err: Data(error.localizedDescription.utf8)) }
        // Both pipes are read while it runs: a full pipe would otherwise block it for good
        // (a chatty commit hook fills 64 KB fast).
        let reader = Reader([outPipe] + (mergingErrors ? [] : [errPipe]), exit: exit)
        let timedOut = !reader.readUntilExit(timeout)
        if timedOut {
            if process.isRunning { process.terminate() }
            if !reader.readUntilExit(2) {
                if process.isRunning { kill(process.processIdentifier, SIGKILL) }
                // Bounded too: Linux's Foundation sees the exit only once every holder of a
                // descriptor the child inherited has closed it.
                _ = reader.readUntilExit(2)
            }
        }
        reader.readRest(grace)
        if timedOut {
            return Output(status: -1, out: reader.data[0], err: Data("Timed out after \(String(format: "%g", timeout ?? 0)) seconds".utf8))
        }
        return Output(status: process.terminationStatus, out: reader.data[0], err: mergingErrors ? Data() : reader.data[1])
    }

    /// Reads a command's pipes as data comes, on the thread that asks.
    private final class Reader {
        private(set) var data: [Data]
        private let pipes: [Pipe], exit: Pipe
        /// The pipes, then the one the exit is told through. -1 once a pipe has ended.
        private var fds: [pollfd]
        private var buffer = [UInt8](repeating: 0, count: 65536)

        init(_ pipes: [Pipe], exit: Pipe) {
            self.pipes = pipes
            self.exit = exit
            data = pipes.map { _ in Data() }
            fds = (pipes + [exit]).map { pollfd(fd: $0.fileHandleForReading.fileDescriptor, events: Int16(POLLIN), revents: 0) }
        }

        /// Until the command exits, true, or `seconds` have passed, false.
        func readUntilExit(_ seconds: TimeInterval?) -> Bool { read(seconds, untilExit: true) }

        /// What is still in the pipes after the exit, for at most `seconds`.
        func readRest(_ seconds: TimeInterval) { _ = read(seconds, untilExit: false) }

        private func read(_ seconds: TimeInterval?, untilExit: Bool) -> Bool {
            let end = seconds.map { ProcessInfo.processInfo.systemUptime + $0 }
            let last = fds.count - 1
            fds[last].events = untilExit ? Int16(POLLIN) : 0
            while true {
                if !untilExit, fds[..<last].allSatisfy({ $0.fd < 0 }) { return true }
                let left = end.map { max($0 - ProcessInfo.processInfo.systemUptime, 0) }
                let ready = poll(&fds, nfds_t(untilExit ? fds.count : last), left.map { Int32(min($0 * 1000, 3_600_000).rounded(.up)) } ?? -1)
                if ready > 0 {
                    for index in 0..<last where fds[index].fd >= 0 && fds[index].revents != 0 { take(index) }
                    if untilExit, fds[last].revents != 0 { return true }
                } else if ready < 0, errno != EINTR, errno != EAGAIN {
                    return false
                }
                // Also with output still coming: a command that prints without end has its time too.
                if let end, ProcessInfo.processInfo.systemUptime >= end { return false }
            }
        }

        private func take(_ index: Int) {
            let count = Self.read(fds[index].fd, &buffer)
            if count > 0 {
                data[index].append(buffer, count: count)
            } else if count == 0 || (errno != EINTR && errno != EAGAIN) {
                fds[index].fd = -1
            }
        }

        private static func read(_ fd: Int32, _ buffer: inout [UInt8]) -> Int {
            #if canImport(Darwin)
            Darwin.read(fd, &buffer, buffer.count)
            #elseif canImport(Glibc)
            Glibc.read(fd, &buffer, buffer.count)
            #else
            Musl.read(fd, &buffer, buffer.count)
            #endif
        }
    }
}
