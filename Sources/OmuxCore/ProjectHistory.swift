import Foundation
#if canImport(Glibc)
import Glibc
#elseif canImport(Musl)
import Musl
#endif

public struct ProjectHistorySession: Sendable {
    public let id: String
    public let provider: String
    public let spans: [WorkSpan]
    public let tokens: [WorkTokenDay]

    public init(id: String, provider: String, spans: [WorkSpan], tokens: [WorkTokenDay]) {
        self.id = id
        self.provider = provider
        self.spans = spans
        self.tokens = tokens
    }
}

/// Local usage summaries only. Neither transcripts nor prompts are retained.
public actor ProjectHistory {
    public static let shared = ProjectHistory()
    private let claude, codex, gemini: URL
    private static let mib = 1024 * 1024
    private typealias Object = [String: Any]

    public init(claude: URL = URL(fileURLWithPath: ProcessInfo.processInfo.environment["CLAUDE_CONFIG_DIR"] ?? NSHomeDirectory() + "/.claude").appendingPathComponent("projects"),
                codex: URL = URL(fileURLWithPath: ProcessInfo.processInfo.environment["CODEX_HOME"] ?? NSHomeDirectory() + "/.codex"),
                gemini: URL = GeminiHistory.home) {
        self.claude = claude
        self.codex = codex
        self.gemini = gemini
    }

    private struct File: Equatable {
        let url: URL
        let size: Int
        let modified: Date
    }

    private struct Entry {
        let file: File
        let folder: String
        let children: [File]
        var session: ProjectHistorySession?
    }

    // Preserve the inexpensive project index independently of parsed usage.
    // A large Codex archive must not force a reread of every unrelated header.
    private var codexHeaders: [URL: (file: File, folder: String?)] = [:]
    private var cache: [URL: Entry] = [:]
    private static let summaryLimit = 4096
    private var timeZone = TimeZone.current
    private var codexFiles: [File] = []
    private var lastScan = Date.distantPast
    private var scannedProjects = Set<String>()

    private func canonical(_ path: String) -> String? {
        let expanded = (path as NSString).expandingTildeInPath
        guard expanded.hasPrefix("/"), !expanded.contains("\0") else { return nil }
        return URL(fileURLWithPath: expanded).standardizedFileURL.resolvingSymlinksInPath().path
    }

    public func sessions(in folder: String) async throws -> [ProjectHistorySession] {
        try Task.checkCancellation()
        guard let project = canonical(folder) else { return [] }
        if timeZone != .current {
            cache.removeAll()
            timeZone = .current
        } else if cache.count >= Self.summaryLimit {
            cache = cache.filter { $0.value.folder == project }
        }
        var found = [String: ProjectHistorySession]()
        func add(_ session: ProjectHistorySession?) {
            guard let session else { return }
            let key = session.provider + ":" + session.id
            if let other = found[key], (other.spans.last?.end ?? .distantPast) >= (session.spans.last?.end ?? .distantPast) { return }
            found[key] = session
        }

        let names = Set([project, folder].map { ClaudePaths.projectFolder(for: $0) })
        for name in names {
            let root = claude.appendingPathComponent(name)
            for file in try files(root) { add(try summary(file, provider: "claude", project: project)) }
        }
        // Codex partitions by date instead of project. Reuse this listing
        // during rapid navigation, and retain each unchanged file's cwd.
        if !(0..<10).contains(Date().timeIntervalSince(lastScan)) || scannedProjects.contains(project) {
            codexFiles = try ["sessions", "archived_sessions"].flatMap {
                try files(codex.appendingPathComponent($0), recursive: true)
            }
            let current = Set(codexFiles.map(\.url))
            for url in codexHeaders.keys where !current.contains(url) {
                codexHeaders[url] = nil
                cache[url] = nil
            }
            lastScan = Date()
            scannedProjects.removeAll()
        }
        scannedProjects.insert(project)
        for file in codexFiles {
            try Task.checkCancellation()
            if codexHeaders[file.url]?.file != file {
                codexHeaders[file.url] = (file, try header(file.url, codex: true))
            }
            if codexHeaders[file.url]?.folder == project {
                add(try summary(file, provider: "codex", project: project))
            }
        }

        let registry = gemini.appendingPathComponent("projects.json")
        if let data = try read(registry, limit: Self.mib),
           let projects = try? JSONDecoder().decode([String: [String: String]].self, from: data)["projects"] {
            for (path, key) in projects {
                try Task.checkCancellation()
                guard !key.isEmpty, key != ".", key != "..", !key.contains("/"), canonical(path) == project else { continue }
                for file in try files(gemini.appendingPathComponent("tmp/\(key)/chats"), chat: true) {
                    add(try summary(file, provider: "gemini", project: project))
                }
            }
        }
        try Task.checkCancellation()
        return found.values.sorted { ($0.spans.last?.end ?? .distantPast) > ($1.spans.last?.end ?? .distantPast) }
    }

    private func files(_ root: URL, recursive: Bool = false, chat: Bool = false) throws -> [File] {
        let keys: Set<URLResourceKey> = [.isRegularFileKey, .isSymbolicLinkKey, .fileSizeKey, .contentModificationDateKey]
        guard (try? root.resourceValues(forKeys: [.isSymbolicLinkKey]).isSymbolicLink) == false,
              let walk = FileManager.default.enumerator(at: root, includingPropertiesForKeys: Array(keys),
                   options: recursive ? [.skipsHiddenFiles] : [.skipsHiddenFiles, .skipsSubdirectoryDescendants]) else { return [] }
        var result = [File]()
        for case let url as URL in walk {
            try Task.checkCancellation()
            guard url.pathExtension == "jsonl" || (chat && url.pathExtension == "json"),
                  !chat || url.lastPathComponent.hasPrefix("session-"),
                  let values = try? url.resourceValues(forKeys: keys),
                  values.isRegularFile == true, values.isSymbolicLink == false,
                  let size = values.fileSize, size > 0, size <= 64 * Self.mib,
                  let modified = values.contentModificationDate else { continue }
            result.append(File(url: url, size: size, modified: modified))
        }
        return result
    }

    private func summary(_ file: File, provider: String, project: String) throws -> ProjectHistorySession? {
        try Task.checkCancellation()
        let hit = cache[file.url]
        let unchanged = hit?.file == file && hit?.folder == project
        var children: [File] = []
        if provider == "claude" {
            if !unchanged, try header(file.url, codex: false) != project { return nil }
            let root = file.url.deletingPathExtension().appendingPathComponent("subagents")
            children = try files(root).sorted { $0.url.path < $1.url.path }
        }
        if unchanged, hit?.children == children { return hit?.session }
        guard let data = try read(file.url, limit: file.size) else { return nil }
        var entry = Entry(file: file, folder: project, children: children)
        if provider == "claude" {
            var budget = 32 * Self.mib
            var subagents = [Data]()
            for child in children where child.size <= budget {
                if let bytes = try read(child.url, limit: child.size) {
                    budget -= bytes.count
                    subagents.append(bytes)
                }
            }
            let id = file.url.deletingPathExtension().lastPathComponent
            if let session = WorkStats.parse(data, id: id, subagents: subagents, historyOnly: true),
               canonical(session.cwd) == project {
                entry.session = ProjectHistorySession(id: id, provider: provider, spans: session.spans, tokens: session.tokenDays)
            } else { entry.session = nil }
        } else {
            entry.session = try parse(data, provider: provider, legacy: file.url.pathExtension == "json", project: project)
        }
        try Task.checkCancellation()
        if hit != nil || cache.count < Self.summaryLimit { cache[file.url] = entry }
        return entry.session
    }

    private func open(_ url: URL) -> FileHandle? {
        let fd = url.path.withCString { openat(AT_FDCWD, $0, O_RDONLY | O_CLOEXEC | O_NONBLOCK | O_NOFOLLOW) }
        guard fd >= 0 else { return nil }
        var info = stat()
        guard fstat(fd, &info) == 0, info.st_mode & S_IFMT == S_IFREG else { close(fd); return nil }
        return FileHandle(fileDescriptor: fd, closeOnDealloc: true)
    }

    private func read(_ url: URL, limit: Int) throws -> Data? {
        guard let handle = open(url) else { return nil }
        defer { try? handle.close() }
        var data = Data()
        // Bound the snapshot to the length observed during enumeration. An
        // append belongs to the next refresh and must not hide earlier turns.
        while data.count < limit {
            try Task.checkCancellation()
            let block: Data
            do {
                guard let next = try handle.read(upToCount: min(Self.mib, limit - data.count)) else { return data }
                block = next
            } catch { return nil }
            if block.isEmpty { return data }
            data.append(block)
        }
        return data
    }

    private func header(_ url: URL, codex: Bool) throws -> String? {
        guard let handle = open(url) else { return nil }
        defer { try? handle.close() }
        let limit = codex ? Self.mib + 1 : 128 * 1024
        var data = Data(), start = 0
        while data.count < limit {
            try Task.checkCancellation()
            // The first record may include a long instruction block. Search
            // only the newly read bytes for its terminating newline.
            var cursor = data.count
            let next = try? handle.read(upToCount: min(4096, limit - data.count))
            if let next { data.append(next) }
            while start < data.count {
                let end = data[cursor...].firstIndex(of: 10)
                if end == nil && next?.isEmpty == false { break }
                let line = data[start..<(end ?? data.count)]
                start = (end ?? data.count) + 1
                cursor = start
                guard let object = try? JSONSerialization.jsonObject(with: line) as? Object else { continue }
                if codex {
                    guard object["type"] as? String == "session_meta",
                          let path = (object["payload"] as? Object)?["cwd"] as? String else { return nil }
                    return canonical(path)
                }
                if let path = object["cwd"] as? String { return canonical(path) }
            }
            if next?.isEmpty != false { break }
        }
        return nil
    }

    private func parse(_ data: Data, provider: String, legacy: Bool, project: String) throws -> ProjectHistorySession? {
        let calendar = Calendar.current
        var times = [Date](), days = [Date: WorkTokens](), id: String?
        var previous = WorkTokens()
        var messages = [String: (Date, WorkTokens)]()
        func record(_ row: Object) {
            let payload = row["payload"] as? Object
            let type = row["type"] as? String
            if provider == "codex", type == "session_meta" {
                if let cwd = payload?["cwd"] as? String, canonical(cwd) == project { id = payload?["id"] as? String }
                return
            }
            if let session = row["sessionId"] as? String { id = session }
            guard let stamp = row["timestamp"] as? String, let date = WorkStats.timestamp(stamp) else { return }
            if provider == "codex" {
                guard type == "event_msg" || type == "response_item" else { return }
                times.append(date)
                guard payload?["type"] as? String == "token_count", let info = payload?["info"] as? Object else { return }
                let cumulative = info["total_token_usage"] as? Object
                let last = info["last_token_usage"] as? Object
                guard let usage = cumulative ?? last else { return }
                let current = Self.tokens(usage, codex: true)
                let delta: WorkTokens
                if cumulative != nil && current.total >= previous.total {
                    delta = WorkTokens(input: current.input - previous.input, output: current.output - previous.output,
                                       cacheRead: current.cacheRead - previous.cacheRead)
                } else {
                    delta = last.map { Self.tokens($0, codex: true) } ?? current
                }
                if cumulative != nil { previous = current }
                if delta.total > 0 { days[calendar.startOfDay(for: date), default: WorkTokens()] += delta }
            } else if type == "user" || type == "gemini" || type == "assistant" {
                times.append(date)
                if let usage = row["tokens"] as? Object {
                    let key = row["id"] as? String ?? String(times.count)
                    messages[key] = (date, Self.tokens(usage, codex: false))
                }
            }
        }
        if legacy {
            guard let root = try? JSONSerialization.jsonObject(with: data) as? Object else { return nil }
            id = root["sessionId"] as? String
            for row in root["messages"] as? [Object] ?? [] {
                try Task.checkCancellation()
                record(row)
            }
        } else {
            var start = 0
            while start < data.count {
                try Task.checkCancellation()
                let end = data[start...].firstIndex(of: 10) ?? data.count
                defer { start = end + 1 }
                guard end - start <= Self.mib,
                      let row = try? JSONSerialization.jsonObject(with: data[start..<end]) as? Object else { continue }
                record(row)
            }
        }
        guard let id, !id.isEmpty, !times.isEmpty else { return nil }
        for (date, tokens) in messages.values { days[calendar.startOfDay(for: date), default: WorkTokens()] += tokens }
        return ProjectHistorySession(id: id, provider: provider, spans: WorkStats.spans(times.sorted()),
            tokens: days.map { WorkTokenDay(day: $0.key, tokens: $0.value) }.sorted { $0.day < $1.day })
    }

    // Both formats count cached input within input. Reasoning is already
    // included in Codex output. Prefer a provider's reported total when present.
    private static func tokens(_ row: Object, codex: Bool) -> WorkTokens {
        func count(_ key: String) -> Int { min(1_000_000_000_000, max(0, row[key] as? Int ?? 0)) }
        let input = count(codex ? "input_tokens" : "input")
        let cached = min(input, count(codex ? "cached_input_tokens" : "cached"))
        let output = codex ? count("output_tokens") : count("output") + count("thoughts") + count("tool")
        let total = count(codex ? "total_tokens" : "total")
        return WorkTokens(input: input - cached, output: total > 0 ? max(0, total - input) : output, cacheRead: cached)
    }
}
