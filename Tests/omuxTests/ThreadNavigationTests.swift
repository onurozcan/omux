import XCTest
import SwiftUI
import OmuxCore
@testable import omux

final class ThreadNavigationTests: XCTestCase {
    func testRecentSkipsClosedAndArchivedSessions() {
        let a = UUID(), b = UUID(), c = UUID(), d = UUID()
        XCTAssertEqual(ThreadOrder.recent(current: b, recent: [c, UUID(), a, c], sessions: [a,b,c,d], archived: [a]), [b,c,d])
        XCTAssertEqual(ThreadOrder.recent(current: a, recent: [b,c], sessions: [a,b,c], archived: [a]), [a,b,c])
    }

    func testWaitingWrapsWithoutVisitingTheSendingSession() {
        let a = UUID(), b = UUID(), c = UUID()
        func next(_ id: UUID, waiting: (UUID) -> Bool) -> InboxTarget? {
            InboxTarget.next(after: .session(id), flows: [], sessions: [a, b, c], waiting: waiting)
        }
        XCTAssertEqual(next(a) { $0 == c }, .session(c))
        XCTAssertEqual(next(c) { _ in true }, .session(a))
        XCTAssertNil(next(b) { $0 == b })
        XCTAssertEqual(next(UUID()) { _ in true }, .session(a))
    }

    func testInboxFollowsReviewsFailuresAndSessionsEvenAfterResolvingTheCursor() {
        let a = UUID(), b = UUID()
        let start = FlowStep(name: "Running", prompt: "", phase: .running)
        let review = FlowStep(name: "Review", prompt: "", phase: .review)
        let failed = FlowStep(name: "Failed", prompt: "", phase: .failed)
        var flow = Flow(name: "Plan", project: UUID(), root: "/tmp", steps: [start, review, failed])
        let first = InboxTarget.task(flow: flow.id, step: review.id)
        let second = InboxTarget.task(flow: flow.id, step: failed.id)
        func next(_ current: InboxTarget?) -> InboxTarget? {
            InboxTarget.next(after: current, flows: [flow], sessions: [a, b]) { $0 == b }
        }
        XCTAssertEqual(next(nil), first)
        XCTAssertEqual(next(first), second)
        XCTAssertEqual(next(second), .session(b))
        XCTAssertEqual(next(.session(a)), .session(b))
        XCTAssertEqual(next(.session(b)), first)
        flow.steps[2].phase = .done
        XCTAssertEqual(next(second), .session(b))
        flow.steps[1].phase = .done
        XCTAssertNil(next(.session(b)))
        XCTAssertEqual(next(.session(UUID())), .session(b))
        XCTAssertNil(InboxTarget.next(after: nil, flows: [], sessions: []) { _ in true })
    }

    func testSplitWidthsRespectNestedPanesAndSavedFraction() {
        let a = PaneLayout.session(UUID()), b = PaneLayout.session(UUID())
        let pair = PaneLayout.split(axis: .horizontal, fraction: 0.15, first: a, second: b)
        XCTAssertEqual(pair.dividerPosition(total: 500), 205)
        XCTAssertEqual(pair.dividerPosition(total: 300), 150)
        XCTAssertEqual(pair.dividerPosition(total: 2000), 300)
        let triple = PaneLayout.split(axis: .horizontal, first: pair, second: .session(UUID()))
        XCTAssertEqual(triple.tracks(.horizontal), 3)
        XCTAssertEqual(triple.dividerPosition(total: 540), 360)
        XCTAssertEqual(PaneLayout.split(axis: .vertical, first: pair, second: a).tracks(.horizontal), 2)
    }

    @MainActor
    func testSettingsSearch() {
        XCTAssertTrue(SettingsView.Pane.mcp.matches("MCP server"))
        XCTAssertTrue(SettingsView.Pane.sessions.matches("bypass"))
        XCTAssertTrue(SettingsView.Pane.text.matches("Font"))
        XCTAssertTrue(SettingsView.Pane.machines.matches("ssh"))
        XCTAssertFalse(SettingsView.Pane.appearance.matches("SSH"))
    }
}
