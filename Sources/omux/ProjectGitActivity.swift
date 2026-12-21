import Foundation

struct ProjectGitDay: Equatable, Sendable {
    let date: Date
    let commits: Int
    let added: Int
    let deleted: Int
}

/// Local branches and HEAD, grouped by committer day in the user's calendar.
/// Merge commits count once, without counting the merged changes a second time.
enum ProjectGitActivity {
    static func load(in folder: String) async throws -> [ProjectGitDay]? {
        try Task.checkCancellation()
        let worker = Task.detached(priority: .utility) { try scan(folder) }
        return try await withTaskCancellationHandler {
            let result = try await worker.value
            try Task.checkCancellation()
            return result
        } onCancel: { worker.cancel() }
    }

    private static func scan(_ folder: String) throws -> [ProjectGitDay]? {
        let path = (folder as NSString).expandingTildeInPath
        guard path.hasPrefix("/") else { return nil }
        let root = URL(fileURLWithPath: path, isDirectory: true)
        // A linked worktree has a regular .git file. Never discover a parent repo.
        guard let marker = try? root.appendingPathComponent(".git").resourceValues(
            forKeys: [.isDirectoryKey, .isRegularFileKey, .isSymbolicLinkKey]),
              marker.isSymbolicLink != true, marker.isDirectory == true || marker.isRegularFile == true else { return nil }

        let process = Process(), pipe = Pipe()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/git")
        process.currentDirectoryURL = root
        process.standardInput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice
        process.standardOutput = pipe
        process.environment = [
            "PATH": "/usr/bin:/bin", "LC_ALL": "C", "GIT_CONFIG_NOSYSTEM": "1", "GIT_CONFIG_GLOBAL": "/dev/null",
            "GIT_OPTIONAL_LOCKS": "0", "GIT_TERMINAL_PROMPT": "0", "GIT_NO_LAZY_FETCH": "1", "GIT_ALLOW_PROTOCOL": ""
        ]
        // --shortstat emits a summary only. Exact renames have no line churn.
        // --ignore-missing allows an unborn HEAD in an otherwise valid repository.
        process.arguments = [
            "--no-pager", "--no-replace-objects", "--git-dir=.git", "--work-tree=.",
            "-c", "core.hooksPath=/dev/null", "-c", "core.fsmonitor=false", "-c", "log.showSignature=false",
            "log", "--no-color", "--no-decorate", "--no-notes", "--no-ext-diff", "--no-textconv",
            "--root", "--find-renames=100%", "--ignore-submodules=all", "--diff-merges=off",
            "--shortstat", "--format=@%ct", "--branches", "--ignore-missing", "HEAD", "--"
        ]
        try Task.checkCancellation()
        do { try process.run() } catch { return nil }
        let reader = pipe.fileHandleForReading
        defer {
            try? reader.close()
            if process.isRunning { process.terminate() }
        }

        // A slow or partial history is unavailable, never a partial "All time" total.
        let deadline = DispatchTime.now() + 15
        var poller = pollfd(fd: reader.fileDescriptor, events: Int16(POLLIN), revents: 0)
        var buffer = [UInt8](repeating: 0, count: 64 * 1024)
        var line = [UInt8]()
        var history = History()
        while true {
            try Task.checkCancellation()
            guard DispatchTime.now() < deadline else { return nil }
            let ready = poll(&poller, 1, 100)
            if ready == 0 || (ready < 0 && errno == EINTR) { continue }
            guard ready > 0 else { return nil }
            let count = read(poller.fd, &buffer, buffer.count)
            if count == 0 { break }
            if count < 0 && errno == EINTR { continue }
            guard count > 0 else { return nil }
            var start = 0
            while start < count {
                let end = buffer[start..<count].firstIndex(of: 10) ?? count
                guard line.count + end - start <= 256 else { return nil }
                line.append(contentsOf: buffer[start..<end])
                if end < count {
                    if !line.isEmpty { history.record(String(decoding: line, as: UTF8.self)) }
                    line.removeAll(keepingCapacity: true)
                }
                start = end + 1
            }
        }
        while process.isRunning {
            try Task.checkCancellation()
            guard DispatchTime.now() < deadline else { return nil }
            Thread.sleep(forTimeInterval: 0.01)
        }
        guard process.terminationStatus == 0 else { return nil }
        if !line.isEmpty { history.record(String(decoding: line, as: UTF8.self)) }
        return history.days
    }

    private struct History {
        private struct Counts {
            var commits = 0, added = 0, deleted = 0
        }
        private let calendar = Calendar.current
        private var totals = [Date: Counts]()
        private var day: Date?

        mutating func record(_ line: String) {
            if line.first == "@", let seconds = Int(line.dropFirst()) {
                let date = calendar.startOfDay(for: Date(timeIntervalSince1970: TimeInterval(seconds)))
                day = date
                totals[date, default: Counts()].commits += 1
            } else if let day {
                // Git omits zero-valued fields and uses singular or plural labels.
                for field in line.split(separator: ",").dropFirst() {
                    let words = field.split(separator: " ", maxSplits: 1)
                    guard words.count == 2, let count = Int(words[0]) else { continue }
                    if words[1].hasPrefix("insertion") { totals[day]?.added += count }
                    if words[1].hasPrefix("deletion") { totals[day]?.deleted += count }
                }
            }
        }

        var days: [ProjectGitDay] {
            totals.map { date, counts in
                ProjectGitDay(date: date, commits: counts.commits, added: counts.added, deleted: counts.deleted)
            }.sorted { $0.date < $1.date }
        }
    }
}
