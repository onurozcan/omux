import Foundation

struct ProjectNextTask: Identifiable {
    let id: UUID
    let flowID: UUID
    let title: String
    let workflow: String
    let unlocks: Int

    static func suggestions(in flows: [Flow], project: UUID, now: Date = Date(), limit: Int = 3) -> [ProjectNextTask] {
        guard limit > 0 else { return [] }
        var suggestions = [ProjectNextTask]()
        // FlowHub appends new workflows. A stable sort preserves recency and board order for ties.
        for flow in flows.reversed() where flow.project == project {
            guard flow.steps.contains(where: { $0.phase == .backlog }) else { continue }
            let released = Set(flow.steps.lazy.filter(\.releasesChildren).map(\.id))
            let gates = unresolvedApprovals(in: flow)
            var ready = [FlowStep]()
            var unlocks = [UUID: Int]()
            for step in flow.steps where step.phase == .backlog || step.phase == .queued {
                // finish() clears pauseAfterItem when returning a partially saved batch to backlog.
                guard (step.date ?? .distantPast) <= now, step.pauseAfterItem != true,
                      step.phase != .backlog || step.files.isEmpty,
                      step.prompt.contains(where: { !$0.isWhitespace }) else { continue }
                var waiting = gates[step.id] ?? []
                for parent in step.after where !released.contains(parent) {
                    waiting.insert(parent)
                    if waiting.count > 1 { break }
                }
                if waiting.isEmpty, step.phase == .backlog {
                    ready.append(step)
                } else if waiting.count == 1, let parent = waiting.first, step.after.contains(parent) {
                    unlocks[parent, default: 0] += 1
                }
            }
            for step in ready {
                suggestions.append(ProjectNextTask(id: step.id, flowID: flow.id, title: step.name,
                    workflow: flow.name, unlocks: unlocks[step.id, default: 0]))
            }
        }
        return Array(suggestions.sorted { $0.unlocks > $1.unlocks }.prefix(limit))
    }

    /// Propagate approval gates through completed intermediates, as in Flow.hasBlockedApproval.
    /// Two distinct blockers suffice to rule out a single-step unlock, bounding visits per edge.
    private static func unresolvedApprovals(in flow: Flow) -> [UUID: Set<UUID>] {
        let gates = flow.steps.filter { $0.node == .approval && $0.phase != .done }
        guard !gates.isEmpty else { return [:] }
        var children = [UUID: [UUID]]()
        for step in flow.steps {
            for parent in step.after { children[parent, default: []].append(step.id) }
        }
        var blocked = [UUID: Set<UUID>]()
        for gate in gates {
            var stack = children[gate.id] ?? []
            while let id = stack.popLast() {
                guard blocked[id, default: []].count < 2,
                      blocked[id, default: []].insert(gate.id).inserted else { continue }
                stack.append(contentsOf: children[id] ?? [])
            }
        }
        return blocked
    }
}
