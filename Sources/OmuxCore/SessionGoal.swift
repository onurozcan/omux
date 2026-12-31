import Foundation

/// What a session works towards until it is reached: the agent checks it at the end of each
/// turn and goes on by itself while it isn't met.
public struct SessionGoal: Equatable, Sendable {
    public enum State: String, Equatable, Sendable {
        case active, paused, blocked
        /// The account's usage ran out, or the budget the goal was given.
        case usageLimited, budgetLimited
        case done
    }

    public var text: String
    public var state = State.active
    /// Why it isn't met, or how it was, in the agent's words.
    public var reason: String?
    /// How often Claude Code has checked it.
    public var checks = 0
    /// Codex's account of what it has used, and may use.
    public var used: Int?
    public var budget: Int?

    public init(text: String, state: State = .active, reason: String? = nil, checks: Int = 0, used: Int? = nil, budget: Int? = nil) {
        self.text = text; self.state = state; self.reason = reason; self.checks = checks; self.used = used; self.budget = budget
    }

    /// Codex's `ThreadGoal`.
    public init?(codex raw: [String: Any]) {
        guard let text = raw["objective"] as? String, let name = raw["status"] as? String else { return nil }
        let states: [String: State] = ["active": .active, "paused": .paused, "blocked": .blocked, "usageLimited": .usageLimited, "budgetLimited": .budgetLimited, "complete": .done]
        self.init(text: text, state: states[name] ?? .paused, used: raw["tokensUsed"] as? Int, budget: raw["tokenBudget"] as? Int)
    }

    /// Whether `/goal` with these words sets a goal, rather than showing or ending one.
    public static func sets(_ args: String) -> Bool {
        let args = args.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        return !args.isEmpty && !["clear", "stop", "off", "reset", "none", "cancel"].contains(args)
    }

    /// One thing Claude Code's transcript says about its goal.
    public enum Mark: Equatable, Sendable {
        case set(String)
        case checked(String, met: Bool, reason: String?)
        case cleared
        case paused

        init?(attachment raw: [String: Any]) {
            guard raw["type"] as? String == "goal_status", let text = raw["condition"] as? String else { return nil }
            let met = raw["met"] as? Bool ?? false
            if raw["sentinel"] as? Bool == true { self = met ? .cleared : .set(text) }
            else { self = .checked(text, met: met, reason: (raw["reason"] as? String).map { String($0.prefix(1000)) }) }
        }
    }

    /// The goal after `mark`, and the line the conversation gets for it.
    public static func after(_ mark: Mark, _ goal: SessionGoal?) -> (goal: SessionGoal?, note: String?) {
        switch mark {
        case .set(let text): return (SessionGoal(text: text), nil)
        case .cleared: return (nil, nil)
        case .paused:
            var goal = goal
            goal?.state = .paused
            return (goal, nil)
        case .checked(let text, let met, let reason):
            var goal = goal?.text == text ? goal! : SessionGoal(text: text)
            goal.checks += 1
            goal.state = met ? .done : .active
            goal.reason = reason
            let why = reason.flatMap { $0.isEmpty ? nil : ": " + String($0.prefix(300)) } ?? ""
            return (goal, (met ? "Goal reached" : "Goal not reached yet") + why)
        }
    }
}
