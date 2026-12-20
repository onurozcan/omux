import Foundation

public enum GeminiHistory {
    public static var home: URL {
        let base = ProcessInfo.processInfo.environment["GEMINI_CLI_HOME"] ?? NSHomeDirectory()
        return URL(fileURLWithPath: base).appendingPathComponent(".gemini", isDirectory: true)
    }

    /// Gemini records the working directory in its own project registry.
    public static func files(home: URL = home) -> [(url: URL, folder: String, date: Date)] {
        guard let data = try? Data(contentsOf: home.appendingPathComponent("projects.json")),
              let registry = try? JSONDecoder().decode([String: [String: String]].self, from: data)["projects"] else { return [] }
        var files: [(url: URL, folder: String, date: Date)] = []
        let keys: Set<URLResourceKey> = [.isRegularFileKey, .isSymbolicLinkKey, .contentModificationDateKey]
        for (folder, key) in registry where folder.hasPrefix("/") && !key.isEmpty && key != "." && key != ".." && !key.contains("/") {
            let dir = home.appendingPathComponent("tmp/\(key)/chats")
            for file in (try? FileManager.default.contentsOfDirectory(at: dir, includingPropertiesForKeys: Array(keys))) ?? []
                where file.lastPathComponent.hasPrefix("session-") && ["jsonl", "json"].contains(file.pathExtension) {
                guard let values = try? file.resourceValues(forKeys: keys), values.isRegularFile == true, values.isSymbolicLink != true else { continue }
                files.append((file, folder, values.contentModificationDate ?? .distantPast))
            }
        }
        return files.sorted(by: { $0.date > $1.date })
    }

    /// Read only a bounded prefix of each recent chat to get its ID and first human message.
    public static func recent(home: URL = home, limit: Int = 300) -> [RecentSession] {
        guard limit > 0 else { return [] }
        var seen = Set<UUID>(), result: [RecentSession] = []
        for file in files(home: home) {
            guard let handle = try? FileHandle(forReadingFrom: file.url) else { continue }
            defer { try? handle.close() }
            guard let head = try? handle.read(upToCount: 256 * 1024) else { continue }
            let lines = file.url.pathExtension == "json" ? [head] : head.split(separator: 10)
            guard let first = lines.first, let header = try? JSONSerialization.jsonObject(with: first) as? [String: Any],
                  let raw = header["sessionId"] as? String, let id = UUID(uuidString: raw), !seen.contains(id) else { continue }
            let messages = header["messages"] as? [[String: Any]] ?? lines.dropFirst().prefix(24).compactMap { try? JSONSerialization.jsonObject(with: $0) as? [String: Any] }
            guard let prompt = messages.lazy.compactMap({ item -> String? in
                guard item["type"] as? String == "user" else { return nil }
                let text = item["content"] as? String ?? (item["content"] as? [[String: Any]])?.compactMap { $0["text"] as? String }.joined(separator: " ") ?? ""
                return isUserText(text) ? String(text.prefix(450)) : nil
            }).first else { continue }
            seen.insert(id)
            result.append(RecentSession(id: id, cwd: file.folder, prompt: prompt, date: file.date))
            if result.count == limit { break }
        }
        return result
    }

    public static func isUserText(_ text: String) -> Bool {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        return !trimmed.isEmpty && !trimmed.hasPrefix("<session_context>") && !trimmed.hasPrefix("[Function Response:")
    }
}
