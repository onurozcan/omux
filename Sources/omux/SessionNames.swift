import Foundation
import OmuxCore

/// Names the sessions nobody named: with the title Claude Code gave the conversation, or the
/// start of the first message for the agents that give none. A name the user chose stays.
@MainActor
enum SessionNames {
    /// What is asked about one session, off the main thread.
    struct Look: Sendable {
        let tab: UUID, conversation: String, name: String, automatic: Bool
        var config: String?

        /// The conversation's title, when the session may take it. omux used to name a reopened
        /// conversation with the first five words of its first message; such a name isn't the
        /// user's either.
        nonisolated func title(in file: URL) -> String? {
            guard automatic || RecentSession.read(file)?.tabName == name else { return nil }
            return ConversationTitle.read(file).flatMap { $0 == name ? nil : $0 }
        }
    }

    /// Looks up Claude's titles for all sessions, or for one whose turn just ended.
    static func refresh(_ store: Store, only id: UUID? = nil) {
        let looks = store.groups.filter { !$0.isRemote }.flatMap(\.tabs).filter { id == nil || $0.id == id }
            .filter { store.provider(of: $0) == .claude }
            .map { Look(tab: $0.id, conversation: $0.claudeSessionID.uuidString.lowercased(), name: $0.name, automatic: $0.autoName, config: $0.claudeConfig) }
        guard !looks.isEmpty else { return }
        Task.detached(priority: .utility) {
            for look in looks {
                guard let file = Store.claudeTranscriptURL(look.conversation, config: look.config), let title = look.title(in: file) else { continue }
                await MainActor.run { apply(title, to: look, in: store) }
            }
        }
    }

    private static func apply(_ title: String, to look: Look, in store: Store) {
        // Renamed, or on to another conversation, while the file was read.
        guard let tab = store.tab(look.tab), tab.name == look.name, tab.claudeSessionID.uuidString.lowercased() == look.conversation else { return }
        store.updateTab(look.tab) { $0.name = title; $0.autoName = true }
    }

    /// Codex doesn't name its conversations: "Session 3" becomes the start of the first message,
    /// which a shell command written with a "!" isn't.
    static func nameCodex(_ id: UUID, from blocks: [ChatBlock], in store: Store) {
        guard let tab = store.tab(id), tab.autoName, TabItem.isDefaultName(tab.name),
              let asked = blocks.lazy.filter({ $0.kind == .user && $0.pending != .removed }).map({ SessionTranscript.ownWords($0.text) }).first(where: { !$0.isEmpty && !$0.hasPrefix("!") }),
              let name = ConversationTitle.short(asked) else { return }
        store.updateTab(id) { $0.name = name }
        CodexManager.shared.rename(id, to: name, automatic: true)
    }
}
