import SwiftUI

/// A plan Codex made in Plan mode waits for a word on it. The plan itself is Codex's answer in
/// the conversation; a message says what to change.
struct CodexPlanCard: View {
    @EnvironmentObject private var store: Store
    let tabID: UUID
    @State private var starting = false

    var body: some View {
        Card(color: Palette.agent, title: "Plan ready", icon: "list.bullet.clipboard") {
            Text("Approve it, or say what to change.").font(.system(size: 12)).foregroundStyle(WorkspaceStyle.muted)
        } actions: {
            Button("Approve and start", action: start).buttonStyle(PromptButtonStyle(.primary, .card)).disabled(starting)
        }
    }

    /// What the first row of Codex's own list does: out of Plan mode, then on with the plan.
    private func start() {
        guard !starting, let settings = CodexManager.shared.settings[tabID] else { return }
        starting = true
        Task {
            do {
                try await CodexManager.shared.update(tabID, settings.planUpdate(false))
                let text = "Implement the plan."
                guard store.sendText(text, to: tabID, submit: true) else { throw CodexError.disconnected }
                TranscriptModels.shared.existing(tabID)?.echo(text, queued: false)
            } catch {
                starting = false
                PromptDelivery.shared.say("Codex didn't take it: \(error.localizedDescription)", tabID, lasts: true)
            }
        }
    }
}
