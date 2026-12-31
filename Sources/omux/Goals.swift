import SwiftUI
import OmuxCore

/// Starting a goal, and how far it may go.
enum GoalLimit {
    /// Claude Code ends a round when it thinks it is done, and has the goal checked. By itself it
    /// pauses after nine rounds that didn't reach it.
    static let rounds = [3, 5, 9]
    static let tokens: [Int?] = [100_000, 250_000, 500_000, 1_000_000, nil]
    /// Claude Code's own limit for the condition; Codex takes more, but this is plenty.
    static let mostCharacters = 4000
    static let more = 250_000

    static func label(tokens: Int?) -> String { tokens.map { amount($0) + " tokens" } ?? "No limit" }
    static func amount(_ tokens: Int) -> String {
        tokens >= 1_000_000 ? "\((Double(tokens) / 1_000_000).formatted(.number.precision(.fractionLength(0...1)).locale(Locale(identifier: "en_US"))))M" : tokens >= 1000 ? "\(tokens / 1000)k" : "\(tokens)"
    }

    /// The command for Claude Code: on one line, or it would be sent at the first line's end.
    static func command(_ text: String) -> String? {
        let line = text.split(whereSeparator: \.isWhitespace).joined(separator: " ")
        guard line.count <= mostCharacters, SessionGoal.sets(line) else { return nil }
        return "/goal " + line
    }

    /// Goals need omux's own connection to the agent, to keep to the limit.
    @MainActor
    static func available(_ provider: SessionProvider, remote: Bool) -> Bool {
        switch provider {
        case .codex: return true
        case .claude:
            guard !remote, let version = ClaudeHooks.lastVersion else { return false }
            return !version.lexicographicallyPrecedes(ClaudeHooks.minimumVersion)
        default: return false
        }
    }
}

/// Above the message box: what the session works towards, how far it is, and how to end it.
struct GoalBar: View {
    @ObservedObject private var codex = CodexManager.shared
    @ObservedObject var link: ClaudeLink
    let goal: SessionGoal
    let provider: SessionProvider
    let tabID: UUID
    let working: Bool
    /// Sends a line to Claude Code the way the message box does.
    let send: (String) -> Void
    let dismiss: () -> Void
    @State private var problem: String?
    @State private var busy = false

    private var limited: Bool { provider == .claude && link.goal?.reached == true }

    var body: some View {
        HStack(spacing: 8) {
            Image(systemName: goal.state == .done ? "checkmark.circle.fill" : "scope")
                .font(.system(size: 11)).foregroundStyle(goal.state == .done ? Palette.done : .secondary)
            Text(goal.text).font(.system(size: 12, weight: .medium)).lineLimit(1).truncationMode(.tail)
                .help(goal.text)
            Text(problem ?? Self.progress(goal, provider: provider, working: working, limited: limited)).font(.system(size: 11)).foregroundStyle(.secondary)
                .lineLimit(1).layoutPriority(1).help(problem ?? goal.reason ?? "")
            Spacer(minLength: 4)
            actions
            Button(action: end) { Image(systemName: "xmark").font(.system(size: 9, weight: .semibold)) }
                .buttonStyle(IconButtonStyle(size: 20)).foregroundStyle(.secondary)
                .help(goal.state == .done ? "Dismiss" : "Stop working towards this goal")
                .accessibilityLabel(goal.state == .done ? "Dismiss the goal" : "Clear the goal")
        }
        .disabled(busy)
        .padding(.horizontal, 10).padding(.vertical, 5)
        .onChange(of: goal) { _, goal in
            problem = nil
            if provider == .claude, goal.state == .active, goal.checks > 0 { link.goalWentOn() }
        }
    }

    @ViewBuilder private var actions: some View {
        if goal.state == .done { EmptyView() }
        else if provider == .codex {
            switch goal.state {
            case .active: Button("Pause") { act { try await codex.changeGoal(tabID, status: "paused") } }.buttonStyle(PromptButtonStyle(.ghost)).help("Codex finishes this turn and doesn't start another")
            case .budgetLimited:
                Button("Allow \(GoalLimit.amount(GoalLimit.more)) more") { act { try await codex.changeGoal(tabID, status: "active", budget: max(goal.used ?? 0, goal.budget ?? 0) + GoalLimit.more) } }
                    .buttonStyle(PromptButtonStyle())
            default: Button("Go on") { act { try await codex.changeGoal(tabID, status: "active") } }.buttonStyle(PromptButtonStyle())
            }
        } else if !working {
            Button("Go on") { link.goal?.startOver(); send("Go on until the goal is reached.") }.buttonStyle(PromptButtonStyle())
        }
    }

    private func end() {
        if provider == .codex { act { try await codex.clearGoal(tabID) } }
        else if goal.state == .done { dismiss() }
        else { link.goal = nil; send("/goal clear") }
    }

    private func act(_ action: @escaping () async throws -> Void) {
        busy = true
        Task {
            do { try await action() } catch { problem = error.localizedDescription }
            busy = false
        }
    }

    static func progress(_ goal: SessionGoal, provider: SessionProvider, working: Bool, limited: Bool) -> String {
        let used: String? = provider == .codex
            ? goal.used.map { used in goal.budget.map { "\(GoalLimit.amount(used)) of \(GoalLimit.amount($0)) tokens" } ?? "\(GoalLimit.amount(used)) tokens" }
            : goal.checks > 0 ? "\(goal.checks) \(goal.checks == 1 ? "round" : "rounds")" : nil
        let state: String? = switch goal.state {
        case .done: "Reached"
        case .paused: "Paused"
        case .blocked: "Needs your help"
        case .usageLimited: "Out of usage"
        case .budgetLimited: "Limit reached"
        case .active: limited ? "Limit reached" : working || provider == .codex ? nil : "Waiting for you"
        }
        return [state, used].compactMap { $0 }.joined(separator: " · ")
    }
}
