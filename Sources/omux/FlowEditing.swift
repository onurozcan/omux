import SwiftUI

extension Flow {
    func waitingReason(_ step: FlowStep, busy: Set<String>, now: Date = Date()) -> String? {
        guard step.phase == .queued else { return nil }
        let parents = step.after.compactMap(self.step)
        if let failed = parents.first(where: { $0.phase == .failed }) { return "Retry " + failed.name }
        if let gate = parents.first(where: { $0.node == .approval && $0.phase == .review }) {
            return "Approval needed · " + gate.name
        }
        let waiting = parents.filter { !$0.releasesChildren }
        if !waiting.isEmpty { return "Waiting for " + waiting.map(\.name).joined(separator: ", ") }
        if hasBlockedApproval(before: step) { return "Waiting for approval" }
        if let date = step.date, date > now { return "Scheduled " + date.formatted(date: .abbreviated, time: .shortened) }
        if let path = step.node != .agent ? root : step.path ?? (step.isolated ? nil : parents.first?.path ?? root), busy.contains(path) {
            return "Workspace in use"
        }
        return "Waiting for a runner"
    }
}

/// Never replay a run or overwrite an agent result when undoing a design change.
struct FlowHistoryStack {
    private(set) var past = [Flow]()
    private(set) var future = [Flow]()
    private var restoring: Flow?
    mutating func record(_ old: Flow, _ new: Flow) {
        if restoring == new { restoring = nil; return }
        restoring = nil
        future = []
        let prior = Dictionary(uniqueKeysWithValues: old.steps.map { ($0.id, $0) })
        let changedRun = new.steps.contains { s in
            guard let previous = prior[s.id] else { return s.locked }
            return previous.phase != s.phase || previous.output != s.output || previous.checkpoint != s.checkpoint
        }
        if changedRun || old.steps.contains(where: { $0.locked && new.step($0.id) == nil }) {
            past = []
            return
        }
        past.append(old)
        if past.count > 40 { past.removeFirst() }
    }
    mutating func restore(_ current: Flow, redo: Bool) -> Flow? {
        guard let value = redo ? future.popLast() : past.popLast() else { return nil }
        if redo { past.append(current) } else { future.append(current) }
        restoring = value
        return value
    }
}

struct GraphCamera {
    var scale: CGFloat = 1
    var pan = CGSize.zero
    func screen(_ p: CGPoint) -> CGPoint { CGPoint(x: p.x * scale + pan.width, y: p.y * scale + pan.height) }
    func world(_ p: CGPoint) -> CGPoint { CGPoint(x: (p.x - pan.width) / scale, y: (p.y - pan.height) / scale) }
    mutating func zoom(_ factor: CGFloat, at anchor: CGPoint) {
        let point = world(anchor)
        scale = min(2.5, max(0.15, scale * factor))
        pan = CGSize(width: anchor.x - point.x * scale, height: anchor.y - point.y * scale)
    }
    mutating func fit(_ graph: FlowGraph, viewport: CGSize) {
        guard let first = graph.points.values.first else { self = GraphCamera(); return }
        let bounds = graph.points.values.reduce(CGRect(origin: first, size: .zero)) {
            $0.union(CGRect(x: $1.x - graph.cardWidth / 2, y: $1.y - 56, width: graph.cardWidth, height: 112))
        }
        scale = max(0.01, min(1, (viewport.width - 48) / bounds.width, (viewport.height - 100) / bounds.height))
        pan = CGSize(width: viewport.width / 2 - bounds.midX * scale, height: viewport.height / 2 - bounds.midY * scale)
    }
}
