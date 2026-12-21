import XCTest
@testable import omux

final class WorkflowOriginTests: XCTestCase {
    func testCoordinatorAttributionPersistsIndependentlyOfDecisions() throws {
        let session = UUID()
        let author = FlowCoordinatorChange(.added, session: session, name: "HQ")
        let task = FlowStep(name: "Read notes", prompt: "Read the project notes.", coordinatorOrigin: author)
        var flow = Flow(name: "Backlog", project: UUID(), root: "/tmp", steps: [task],
                        coordinatorOrigin: .init(.created, session: session, name: "HQ"))
        XCTAssertEqual(task.phase, .backlog)
        XCTAssertFalse(flow.ready(task, now: Date()))
        flow.setQueued(true)
        XCTAssertNil(flow.moveCard(task.id, to: .backlog))
        let hold = FlowCoordinatorChange(.held, session: UUID(), name: "Review")
        flow.steps[0].lastCoordinatorDecision = hold
        let saved = try JSONDecoder().decode(Flow.self, from: JSONEncoder().encode(flow))
        XCTAssertEqual(saved.coordinatorOrigin?.session, session)
        XCTAssertEqual(saved.steps.first?.coordinatorOrigin, author)
        XCTAssertEqual(saved.steps.first?.lastCoordinatorDecision, hold)
        XCTAssertTrue(author.label.contains("coordinator HQ"))
        let exported = try XCTUnwrap(flow.template(project: UUID(), root: ""))
        XCTAssertNil(exported.coordinatorOrigin)
        XCTAssertNil(exported.steps.first?.coordinatorOrigin)
        XCTAssertNil(exported.steps.first?.lastCoordinatorDecision)
    }

    func testOldWorkflowsHaveNoCoordinatorAttribution() throws {
        let flow = Flow.starter(project: UUID(), root: "/tmp")
        let bytes = try JSONEncoder().encode(flow)
        XCTAssertFalse(String(decoding: bytes, as: UTF8.self).contains("coordinatorOrigin"))
        XCTAssertEqual(try JSONDecoder().decode(Flow.self, from: bytes), flow)
    }
}
