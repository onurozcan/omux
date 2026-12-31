import Foundation

/// What a conversation is called: the title Claude Code gives it, or a few words of the first
/// message for an agent that gives none.
public enum ConversationTitle {
    /// The newest title in a Claude Code conversation's file: one set with /rename, else the one
    /// Claude wrote. Claude Code repeats it with every few records, so the end of the file has it.
    public static func read(_ url: URL, tail: Int = 256 * 1024) -> String? {
        guard let handle = try? FileHandle(forReadingFrom: url), let size = try? handle.seekToEnd() else { return nil }
        defer { try? handle.close() }
        try? handle.seek(toOffset: size > UInt64(tail) ? size - UInt64(tail) : 0)
        var written: String?
        for line in handle.readData(ofLength: tail).split(separator: 0x0A).reversed() where line.count < 4096 {
            guard line.range(of: Data("-title\"".utf8)) != nil,
                  let record = try? JSONSerialization.jsonObject(with: Data(line)) as? [String: Any] else { continue }
            switch record["type"] as? String {
            case "custom-title":
                if let title = clean(record["customTitle"] as? String ?? record["title"] as? String) { return title }
            case "ai-title":
                if written == nil { written = clean(record["aiTitle"] as? String) }
            default: continue
            }
        }
        return written
    }

    private static func clean(_ title: String?) -> String? {
        guard let words = title?.split(whereSeparator: \.isWhitespace).joined(separator: " "), !words.isEmpty else { return nil }
        return words.count > 80 ? String(words.prefix(80)) + "…" : words
    }

    /// The start of a message as a name: whole words, no links or long paths, and not ending in
    /// the middle of a thought. "change site seo title to X" → "Change site seo title".
    public static func short(_ message: String) -> String? {
        let line = message.split(whereSeparator: \.isNewline).first { !$0.allSatisfy(\.isWhitespace) } ?? ""
        var words: [String] = []
        for word in line.split(whereSeparator: \.isWhitespace).map(String.init) {
            if words.isEmpty, TranscriptParser.isCommand(word) { continue }
            if word.contains("://") || word.contains("/") && word.count > 24 { continue }
            guard words.count < 7, words.joined(separator: " ").count + word.count < 42 else { break }
            words.append(word)
            if word.count > 2, let end = word.last, ".?!:;".contains(end) { break }
        }
        while words.count > 1, let last = words.last, loose.contains(last.lowercased()) { words.removeLast() }
        let name = words.joined(separator: " ").trimmingCharacters(in: CharacterSet(charactersIn: " ,.:;-–—\"'“”"))
        return name.isEmpty ? nil : name.prefix(1).uppercased() + name.dropFirst()
    }

    private static let loose: Set<String> = ["a", "an", "the", "to", "of", "in", "on", "at", "for", "from", "with", "and", "or", "but", "so", "as",
                                             "is", "are", "be", "that", "this", "my", "our", "your", "its", "it", "i", "we", "if", "when", "into", "by"]
}
