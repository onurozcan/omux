import XCTest
@testable import omux

final class ProjectNextTasksTests: XCTestCase {
    private let project = UUID()
    private let now = Date(timeIntervalSince1970: 1_800_000_000)

    func testCountsOnlyImmediateSoleUnlocksAndRanksByImpactThenRecency() {
        let start = FlowStep(name: "Start", prompt: "Plan")
        let second = FlowStep(name: "Next", prompt: "Prepare")
        let done = FlowStep(name: "Done", prompt: "Done", phase: .done)
        let reviewed = FlowStep(name: "Reviewed", prompt: "Review", phase: .review)
        let child = FlowStep(name: "Build", prompt: "Build", after: [start.id, done.id, reviewed.id])
        let older = Flow(name: "Older", project: project, root: "/tmp", steps: [
            start, second, done, reviewed, child,
            FlowStep(name: "Queued", prompt: "Act", after: [start.id], phase: .queued, date: now),
            FlowStep(name: "Later", prompt: "Act", after: [start.id], date: now.addingTimeInterval(1)),
            FlowStep(name: "Joint", prompt: "Act", after: [start.id, second.id]),
            FlowStep(name: "Missing", prompt: "Act", after: [start.id, UUID()]),
            FlowStep(name: "Indirect", prompt: "Act", after: [child.id]),
            FlowStep(name: "Running", prompt: "Act", after: [start.id], phase: .running)
        ])
        let newer = Flow(name: "New", project: project, root: "/tmp", steps: [
            FlowStep(name: "First", prompt: "Act"), FlowStep(name: "Second", prompt: "Act")
        ])
        let other = Flow(name: "Other", project: UUID(), root: "/tmp", steps: [start])
        let flows = [older, newer, other]
        let tasks = ProjectNextTask.suggestions(in: flows, project: project, now: now)
        XCTAssertEqual(tasks.map(\.title), ["Start", "First", "Second"])
        XCTAssertEqual(tasks.map(\.unlocks), [2, 0, 0])
        XCTAssertEqual(tasks.first?.flowID, older.id)
        XCTAssertEqual(tasks.first?.workflow, "Older")
        XCTAssertEqual(ProjectNextTask.suggestions(in: flows, project: project, now: now, limit: 1).map(\.id), [start.id])
        XCTAssertTrue(ProjectNextTask.suggestions(in: flows, project: project, limit: -1).isEmpty)
    }

    func testPendingApprovalBlocksThroughCompletedParents() {
        let gate = FlowStep(name: "Check", prompt: "Approve", phase: .review, kind: .approval)
        let bridge = FlowStep(name: "Bridge", prompt: "Ready", after: [gate.id], phase: .done)
        let start = FlowStep(name: "Start", prompt: "Start")
        let hidden = FlowStep(name: "Blocked", prompt: "Act", after: [bridge.id])
        let joint = FlowStep(name: "Joint", prompt: "Act", after: [bridge.id, start.id], phase: .queued)
        var flow = Flow(name: "Plan", project: project, root: "/tmp", steps: [gate, bridge, start, hidden, joint])
        let pending = ProjectNextTask.suggestions(in: [flow], project: project)
        XCTAssertEqual(pending.map(\.id), [start.id])
        XCTAssertEqual(pending.map(\.unlocks), [0])
        flow.steps[0].phase = .done
        let approved = ProjectNextTask.suggestions(in: [flow], project: project)
        XCTAssertEqual(approved.map(\.id), [start.id, hidden.id])
        XCTAssertEqual(approved.map(\.unlocks), [1, 0])
    }

    func testOnlyRunnableBacklogAtScheduleBoundary() {
        let ready = FlowStep(name: "Now", prompt: "Go", date: now)
        let flow = Flow(name: "Plan", project: project, root: "/tmp", steps: [
            ready,
            FlowStep(name: "Future", prompt: "Go", date: now.addingTimeInterval(1)),
            FlowStep(name: "Missing", prompt: "Go", after: [UUID()]),
            FlowStep(name: "Paused", prompt: "Go", pauseAfterItem: true),
            FlowStep(name: "Partly saved", prompt: "Go", artifacts: ["one.png"]),
            FlowStep(name: "Paused child", prompt: "Go", after: [ready.id], pauseAfterItem: true),
            FlowStep(name: "Empty", prompt: "  "),
            FlowStep(name: "Queued", prompt: "Go", phase: .queued),
            FlowStep(name: "Failed", prompt: "Go", phase: .failed)
        ])
        let tasks = ProjectNextTask.suggestions(in: [flow], project: project, now: now, limit: 10)
        XCTAssertEqual(tasks.map(\.id), [ready.id])
        XCTAssertEqual(tasks.map(\.unlocks), [0])
    }
}
