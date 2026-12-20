import Darwin
import Foundation
import OmuxCore

/// Only prompts and replies belong in search. Tool inputs, outputs and private reasoning
/// can contain the same text (and account for most of the bytes in a session file).
struct ConversationMessage {
    let user: Bool
    let text: String

    init(user: Bool, text: String) {
        self.user = user
        self.text = text
    }

    init?(record: [String: Any]) {
        guard record["isMeta"] as? Bool != true, record["isSidechain"] as? Bool != true,
              record["isCompactSummary"] as? Bool != true else { return nil }
        let type = record["type"] as? String
        let body: [String: Any]
        let role: String?
        if let message = record["message"] as? [String: Any] {
            guard type == nil || type == "user" || type == "assistant",
                  (message["model"] as? String)?.hasPrefix("<") != true else { return nil }
            body = message
            role = body["role"] as? String
        } else if let payload = record["payload"] as? [String: Any] {
            guard type == nil || (type == "response_item" && payload["type"] as? String == "message") else { return nil }
            body = payload
            role = body["role"] as? String
        } else {
            guard type == "user" || type == "gemini" else { return nil }
            body = record
            role = type == "user" ? "user" : "assistant"
        }
        guard role == "user" || role == "assistant" else { return nil }
        user = role == "user"
        let content: String
        if let string = body["content"] as? String {
            content = string
        } else if let parts = body["content"] as? [[String: Any]] {
            content = parts.compactMap { part -> String? in
                if let kind = part["type"] as? String, !["text", "input_text", "output_text"].contains(kind) { return nil }
                guard part["thought"] as? Bool != true else { return nil }
                return part["text"] as? String
            }.joined(separator: "\n")
        } else { return nil }
        // Match the transcript parser's boundaries. A trailing space in the file
        // must not make a reply impossible to locate once it is on screen.
        text = user && record["message"] != nil ? TranscriptParser.typed(content)
            : content.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return nil }
        if user {
            guard GeminiHistory.isUserText(text), !text.hasPrefix("# AGENTS.md instructions"),
                  !text.hasPrefix("<environment_context>"), !text.hasPrefix("<permissions instructions>"),
                  !text.hasPrefix("<task-notification>"), !text.hasPrefix("<local-command") else { return nil }
        }
    }
}

struct SearchConversation {
    let provider: SessionProvider
    var session: String?
    var folder: String
    var tab: UUID?
    var title = ""
    var file: URL?
    var date = Date()
    var archived = false
    var messages: [ConversationMessage] = []

    var key: String {
        provider.rawValue + ":" + (session?.lowercased() ?? tab?.uuidString ?? file?.path ?? "")
    }

    func match(_ query: String) throws -> ConversationMatch? {
        for message in messages.reversed() {
            try Task.checkCancellation()
            guard let range = message.text.range(of: query, options: .caseInsensitive) else { continue }
            var source = self
            source.messages = []
            if title.isEmpty {
                source.title = messages.first(where: \.user).map { String($0.text.prefix(80)) } ?? provider.label
            }
            // Keep just the context around the hit in the results, even for very long replies.
            let text = message.text
            let start = text.index(range.lowerBound, offsetBy: -100, limitedBy: text.startIndex) ?? text.startIndex
            let end = text.index(range.upperBound, offsetBy: 320, limitedBy: text.endIndex) ?? text.endIndex
            return ConversationMatch(source: source, user: message.user, before: String(text[start..<range.lowerBound]),
                                     term: String(text[range]), after: String(text[range.upperBound..<end]))
        }
        return nil
    }
}

struct ConversationMatch: Identifiable {
    var source: SearchConversation
    let user: Bool
    let before, term, after: String
    var id: String { source.key }
}

/// Reuse recently read messages across the two search entry points. Keep the cache
/// in memory for a minute so following a hit and reopening search is inexpensive.
actor ConversationIndex {
    static let shared = ConversationIndex()
    static let limit = 100

    struct Progress {
        var results = [ConversationMatch]()
        var checked = 0
        var total = 0
        var skipped = 0
        var full: Bool { results.count >= ConversationIndex.limit }
    }

    private struct File: Equatable {
        let url: URL
        let provider: SessionProvider
        let date: Date
        let size: Int
        let folder: String
        let archived: Bool
    }
    private let claude, codex, gemini: URL
    private var cache = [URL: (file: File, value: SearchConversation, cost: Int, skipped: Int)]()
    private let budget = 32 * 1024 * 1024
    private var expiration: Task<Void, Never>?

    init(claude: URL = URL(fileURLWithPath: NSHomeDirectory() + "/.claude/projects"),
         codex: URL = URL(fileURLWithPath: ProcessInfo.processInfo.environment["CODEX_HOME"] ?? NSHomeDirectory() + "/.codex"),
         gemini: URL = GeminiHistory.home) {
        self.claude = claude
        self.codex = codex
        self.gemini = gemini
    }

    func search(_ query: String, open: [SearchConversation] = [],
                update: @Sendable (Progress) async -> Void = { _ in }) async throws -> Progress {
        var state = Progress()
        guard !query.isEmpty else { return state }
        expiration?.cancel()
        defer {
            expiration?.cancel()
            expiration = Task { [weak self] in
                try? await Task.sleep(for: .seconds(60))
                guard !Task.isCancelled else { return }
                await self?.expire()
            }
        }
        var shown = Set<String>()
        var tabs = [String: SearchConversation]()
        for conversation in open {
            try Task.checkCancellation()
            var info = conversation
            info.messages = []
            tabs[info.key] = info
            if let hit = try conversation.match(query), shown.insert(hit.id).inserted {
                state.results.append(hit)
                if state.full { return state }
            }
        }
        if !state.results.isEmpty { await update(state) }
        let files = try files()
        state.total = files.count
        var lastUpdate = ContinuousClock.now
        let current = Set(files.map(\.url))
        cache = cache.filter { current.contains($0.key) }
        var used = cache.values.reduce(0) { $0 + $1.cost }
        for file in files {
            try Task.checkCancellation()
            state.checked += 1
            let value: SearchConversation
            if let entry = cache[file.url], entry.file == file {
                state.skipped += entry.skipped
                value = entry.value
            } else {
                used -= cache.removeValue(forKey: file.url)?.cost ?? 0
                let skipped = state.skipped
                do { value = try read(file, skipped: &state.skipped) }
                catch is CancellationError { throw CancellationError() }
                catch { state.skipped += 1; continue }
                let cost = value.messages.reduce(0) { $0 + $1.text.utf8.count + 64 }
                if used + cost <= budget {
                    cache[file.url] = (file, value, cost, state.skipped - skipped)
                    used += cost
                }
            }
            if !shown.contains(value.key), var hit = try value.match(query) {
                if let tab = tabs[hit.id] {
                    hit.source.tab = tab.tab
                    hit.source.title = tab.title
                    hit.source.folder = tab.folder
                }
                shown.insert(hit.id)
                state.results.append(hit)
                if state.full { break }
            }
            if lastUpdate.duration(to: .now) >= .milliseconds(90) || (state.results.count == 1 && state.checked == 1) {
                await update(state)
                lastUpdate = .now
            }
        }
        return state
    }

    private func expire() { cache.removeAll() }

    private func files() throws -> [File] {
        var files = [File]()
        let keys: Set<URLResourceKey> = [.isRegularFileKey, .isSymbolicLinkKey, .fileSizeKey, .contentModificationDateKey]
        for (root, provider, archived) in [(claude, SessionProvider.claude, false),
                                            (codex.appendingPathComponent("sessions"), .codex, false),
                                            (codex.appendingPathComponent("archived_sessions"), .codex, true)] {
            guard let urls = FileManager.default.enumerator(at: root, includingPropertiesForKeys: Array(keys),
                                                            options: [.skipsHiddenFiles]) else { continue }
            for case let url as URL in urls {
                try Task.checkCancellation()
                if provider == .claude, urls.level >= 2 { urls.skipDescendants() }
                guard url.pathExtension == "jsonl", let attrs = try? url.resourceValues(forKeys: keys),
                      attrs.isRegularFile == true, attrs.isSymbolicLink != true else { continue }
                files.append(File(url: url, provider: provider, date: attrs.contentModificationDate ?? .distantPast,
                                  size: attrs.fileSize ?? 0, folder: "", archived: archived))
            }
        }
        for entry in GeminiHistory.files(home: gemini) {
            let size = try? entry.url.resourceValues(forKeys: keys).fileSize
            files.append(File(url: entry.url, provider: .gemini, date: entry.date, size: size ?? 0,
                              folder: entry.folder, archived: false))
        }
        return files.sorted { $0.date > $1.date }
    }

    private func read(_ file: File, skipped: inout Int) throws -> SearchConversation {
        var result = SearchConversation(provider: file.provider, folder: file.folder, file: file.url,
                                        date: file.date, archived: file.archived)
        if file.provider == .claude { result.session = file.url.deletingPathExtension().lastPathComponent }
        let handle = try FileHandle(forReadingFrom: file.url)
        defer { try? handle.close() }
        if file.url.pathExtension == "json" {
            guard file.size <= 16 * 1024 * 1024,
                  let data = try handle.read(upToCount: 16 * 1024 * 1024),
                  let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
                  let messages = object["messages"] as? [[String: Any]] else { skipped += 1; return result }
            result.session = object["sessionId"] as? String
            result.messages = messages.compactMap(ConversationMessage.init(record:))
            return result
        }
        try Self.lines(handle, skipped: &skipped) { line in
            // Fast rejection of opaque blobs and tool-only records before copying or decoding.
            guard let p = line.baseAddress else { return }
            let head = min(line.count, 2048)
            func contains(_ marker: StaticString, in length: Int) -> Bool {
                memmem(p, length, marker.utf8Start, marker.utf8CodeUnitCount) != nil
            }
            switch file.provider {
            case .claude:
                if !contains(#""message""#, in: head) || contains(#""type":"api-request-blob""#, in: head) { return }
                if (contains(#""type":"tool_"#, in: head) || contains(#""type":"thinking""#, in: head))
                    && !contains(#""type":"text""#, in: line.count) { return }
            case .codex:
                if !contains(#""session_meta""#, in: head) && !contains(#""role""#, in: head) { return }
            default: break
            }
            guard let object = try? JSONSerialization.jsonObject(with: Data(line)) as? [String: Any] else { return }
            if file.provider == .codex, object["type"] as? String == "session_meta",
               let payload = object["payload"] as? [String: Any] {
                result.session = payload["id"] as? String
                result.folder = payload["cwd"] as? String ?? ""
            } else if file.provider == .gemini, let id = object["sessionId"] as? String {
                result.session = id
            } else if file.provider == .claude && result.folder.isEmpty {
                result.folder = object["cwd"] as? String ?? ""
            }
            if let message = ConversationMessage(record: object) { result.messages.append(message) }
        }
        return result
    }

    /// Provider logs can contain single, multi-megabyte base64 records. Keep the read
    /// buffer bounded and check cancellation even when no newline is in the chunk.
    private static func lines(_ file: FileHandle, skipped: inout Int,
                              consume: (UnsafeRawBufferPointer) -> Void) throws {
        var partial = Data(), discarding = false
        let limit = 4 * 1024 * 1024
        let buffer = UnsafeMutableRawBufferPointer.allocate(byteCount: 1024 * 1024, alignment: 16)
        defer { buffer.deallocate() }
        while true {
            try Task.checkCancellation()
            let count = Darwin.read(file.fileDescriptor, buffer.baseAddress, buffer.count)
            if count < 0 && errno == EINTR { continue }
            guard count >= 0 else { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
            if count == 0 { break }
            autoreleasepool {
                let bytes = UnsafeRawBufferPointer(start: buffer.baseAddress, count: count)
                var start = 0
                while start < bytes.count {
                    let p = bytes.baseAddress!.advanced(by: start)
                    let newline = memchr(p, 10, bytes.count - start)
                    let length = newline.map { p.distance(to: $0) } ?? bytes.count - start
                    if !discarding {
                        if partial.count + length > limit {
                            skipped += 1
                            discarding = true
                        } else if newline != nil && partial.isEmpty {
                            if length > 0 { consume(UnsafeRawBufferPointer(start: p, count: length)) }
                        } else {
                            partial.append(p.assumingMemoryBound(to: UInt8.self), count: length)
                            if newline != nil { partial.withUnsafeBytes(consume) }
                        }
                    }
                    if newline != nil {
                        partial.removeAll(keepingCapacity: true)
                        discarding = false
                    }
                    start += length + 1
                }
            }
        }
        if !partial.isEmpty && !discarding { partial.withUnsafeBytes(consume) }
    }
}
