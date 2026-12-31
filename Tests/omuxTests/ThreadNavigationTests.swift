import XCTest
import SwiftUI
import OmuxCore
@testable import omux

final class ThreadNavigationTests: XCTestCase {
    func testRecentSkipsClosedAndArchivedSessions() {
        let a = UUID(), b = UUID(), c = UUID(), d = UUID()
        XCTAssertEqual(ThreadOrder.recent(current: b, recent: [c, UUID(), a, c], sessions: [a,b,c,d], archived: [a]), [b,c,d])
        XCTAssertEqual(ThreadOrder.recent(current: a, recent: [b,c], sessions: [a,b,c], archived: [a]), [a,b,c])
        XCTAssertEqual(ThreadOrder.recent(current: nil, recent: [c], sessions: [a,b,c], archived: []), [c,a,b], "with none on show, the last used one leads")
    }

    func testTheFirstStepWithNoSessionOnShowSkipsNone() {
        XCTAssertEqual(ThreadOrder.step(1, from: 0, of: 3), 1)
        XCTAssertEqual(ThreadOrder.step(1, from: 2, of: 3), 0)
        XCTAssertEqual(ThreadOrder.step(-1, from: 0, of: 3), 2)
        XCTAssertEqual(ThreadOrder.step(1, from: nil, of: 3), 0)
        XCTAssertEqual(ThreadOrder.step(-1, from: nil, of: 3), 2)
        XCTAssertEqual(ThreadOrder.step(1, from: nil, of: 1), 0, "the only one left")
    }

    func testWaitingGoesRoundWithoutComingBackToTheSessionItLeft() {
        let a = UUID(), b = UUID(), c = UUID()
        func next(_ id: UUID?, _ waits: @escaping (UUID) -> Bool) -> UUID? {
            ThreadOrder.waiting(after: id, sessions: [a, b, c], waits: waits)
        }
        XCTAssertEqual(next(a) { $0 == c }, c)
        XCTAssertEqual(next(c) { _ in true }, a)
        XCTAssertNil(next(b) { $0 == b })
        XCTAssertEqual(next(UUID()) { _ in true }, a, "from a session that is gone")
        XCTAssertEqual(next(nil) { $0 != a }, b, "from a project without sessions")
        XCTAssertNil(ThreadOrder.waiting(after: nil, sessions: [], waits: { _ in true }))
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
    func testQuickSwitchOffersTheSessionBeforeThisOneFirst() {
        let ids = (0..<4).map { _ in UUID() }
        XCTAssertEqual(WorkspaceSwitcher.order(used: [ids[0], ids[1], ids[2]], shown: ids[0], all: ids), [ids[1], ids[2], ids[0], ids[3]])
        XCTAssertEqual(WorkspaceSwitcher.order(used: [], shown: ids[1], all: ids), ids)
    }

    func testSettingsSearch() {
        XCTAssertTrue(SettingsView.Pane.mcp.matches("MCP server"))
        XCTAssertTrue(SettingsView.Pane.sessions.matches("bypass"))
        XCTAssertTrue(SettingsView.Pane.text.matches("Font"))
        XCTAssertTrue(SettingsView.Pane.machines.matches("ssh"))
        XCTAssertFalse(SettingsView.Pane.appearance.matches("SSH"))
    }
}
