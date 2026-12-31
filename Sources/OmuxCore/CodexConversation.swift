import Foundation

public struct CodexConversation: Identifiable, Hashable {
    public let id: String
    public let cwd: String
    /// What it is called, or its first message when nobody named it.
    public let name: String
    /// What a session showing it is called.
    public let title: String
    public let date: Date

    public init?(_ raw: [String: Any]) {
        guard let id = raw["id"] as? String, let cwd = raw["cwd"] as? String else { return nil }
        self.id = id; self.cwd = cwd
        let given = (raw["name"] as? String).flatMap { $0.isEmpty ? nil : $0 }
        // The whole first message, however long: the list shows and searches the start of it.
        let words = SessionTranscript.ownWords(raw["preview"] as? String ?? "").prefix(500)
        let said = words.isEmpty || given.map(Self.isPlaceholder) == false ? nil : String(words)
        name = said ?? given ?? "Codex conversation"
        title = said.flatMap(ConversationTitle.short) ?? String(name.prefix(60))
        date = Date(timeIntervalSince1970: (raw["updatedAt"] as? NSNumber)?.doubleValue ?? 0)
    }

    /// Whether omux gave the name, to a conversation that wasn't about anything yet.
    public static func isPlaceholder(_ name: String) -> Bool {
        name.range(of: "^(Codex conversation|(Session|Shell)( [0-9]+)?)$", options: .regularExpression) != nil
    }
}
