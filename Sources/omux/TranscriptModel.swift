import Foundation

// The Transcript view's data: a session's conversation as blocks, read from Claude Code's
// transcript file or Codex's thread, kept per session while the app runs. TranscriptPanel.swift draws it.

/// The models, one per session, kept while the app runs so switching sessions doesn't reread
/// and reparse the transcript. A model is paused while no panel shows it.
@MainActor
final class TranscriptModels {
    static let shared = TranscriptModels()
    private var models: [UUID: SessionTranscript] = [:]
    private var readers: [ObjectIdentifier: Int] = [:]
    private var answers: [UUID: ClaudeAnswer] = [:]

    func answer(for tab: UUID, tool: String) -> ClaudeAnswer {
        if let current = answers[tab], current.tool == tool { return current }
        let answer = ClaudeAnswer(tool: tool)
        answers[tab] = answer
        return answer
    }

    func clearAnswer(_ tab: UUID) { answers[tab] = nil }

    // Two views of a conversation can overlap for a moment during navigation.
    func show(_ model: SessionTranscript) {
        readers[ObjectIdentifier(model), default: 0] += 1
        model.resume()
    }

    func hide(_ model: SessionTranscript) {
        let key = ObjectIdentifier(model)
        if let count = readers[key], count > 1 { readers[key] = count - 1; return }
        readers[key] = nil
        model.pause()
    }

    func model(for tab: TabItem, provider: SessionProvider, claudeFile: @escaping () -> URL?, claudeFolder: @escaping () -> URL? = { nil },
               codexThread: @escaping () -> String?) -> SessionTranscript {
        if let existing = models[tab.id] {
            existing.switchTo(provider)
            return existing
        }
        let model = SessionTranscript(tab: tab, provider: provider, claudeFile: claudeFile,
                                      findClaudeFile: { await Store.shared.findClaudeTranscript(for: tab.id) }, claudeFolder: claudeFolder, codexThread: codexThread)
        // Without its hooks Claude Code doesn't say that it is on another conversation.
        model.onFollow = { Store.shared.claudeMoved(tab.id, to: $0) }
        model.onSetting = { AgentSwitch.shared.heard($0, $1, $2, for: tab.id, in: .shared) }
        models[tab.id] = model
        return model
    }

    /// The transcript of a session that has shown one, for views outside the transcript panel.
    func existing(_ id: UUID) -> SessionTranscript? { models[id] }

    /// Drops the models of sessions that no longer exist, and the content of ones nothing has
    /// shown for a while, so a workspace of many sessions doesn't hold every conversation.
    func prune(keeping ids: Set<UUID>, store: Store) {
        for id in models.keys where !ids.contains(id) { models[id]?.pause(); models[id]?.unload(); models[id] = nil; clearAnswer(id) }
        for model in models.values {
            guard let since = model.pausedAt, Date().timeIntervalSince(since) > Self.unloadAfter else { continue }
            // A live Gemini process owns its stream. Resume its exact ID on the
            // next visit, and never discard a turn that is waiting for approval.
            if model.provider == .gemini {
                guard store.releaseIdleGemini(model.tabID) else { continue }
            }
            if model.memoryBytes > Self.unloadOver, !model.blocks.contains(where: \.isWaiting) { model.unload() }
        }
    }
    private static let unloadAfter: TimeInterval = 10 * 60
    private static let unloadOver = 1 << 20
}

extension SessionTranscript {
    /// A session's transcript, with Codex's threads coming from the app's connection to it.
    convenience init(tab: TabItem, provider: SessionProvider, claudeFile: @escaping () -> URL?,
                     findClaudeFile: (@MainActor () async -> URL?)? = nil, claudeFolder: @escaping () -> URL? = { nil },
                     codexThread: @escaping () -> String?) {
        self.init(tabID: tab.id, provider: provider, claudeFile: claudeFile, findClaudeFile: findClaudeFile, claudeFolder: claudeFolder,
                  codexThread: codexThread, codex: CodexManager.shared)
    }
}

extension CodexManager: CodexThreads {}
