import XCTest
@testable import omux

final class PanelDragTests: XCTestCase {
    @MainActor
    private func inspector() throws -> SessionInspector {
        let name = "test.omux.panel.\(UUID())"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: name))
        addTeardownBlock { defaults.removePersistentDomain(forName: name) }
        return SessionInspector(defaults: defaults)
    }

    @MainActor
    func testWindowCappedStartAndAbsoluteTranslation() {
        var drag = PanelDrag(owner: .legacy(nil), width: 810, limit: 510)
        drag.move(by: 10, limit: 510)
        XCTAssertEqual(drag.width, 500)
        drag.move(by: 20, limit: 510)
        XCTAssertEqual(drag.width, 490)
        drag.move(by: -70, limit: 450)
        XCTAssertEqual(drag.width, 450)
        drag.move(by: -900, limit: .infinity)
        XCTAssertEqual(drag.width, PanelHandle.maxWidth)
        drag.move(by: 900, limit: .infinity)
        XCTAssertEqual(drag.width, PanelHandle.minWidth)
    }

    @MainActor
    func testHiddenPanelOrProjectSwitchDiscardsExpandedPreview() throws {
        let state = try inspector()
        let a = UUID(), b = UUID()
        state.select(a)
        state.change { $0.width = 355 }
        state.expanded = true
        let owner = PanelDrag.Owner.project(a, expanded: true)
        var drag = PanelDrag(owner: owner, width: PanelHandle.maxWidth, limit: 600)
        drag.move(by: 0, limit: 600)
        drag.commit(ifCurrent: owner, inspector: state) { _ in XCTFail() }
        XCTAssertTrue(state.expanded)
        XCTAssertEqual(state.layout.width, 355)
        drag.move(by: 25, limit: 600)
        XCTAssertEqual(drag.width, 575)
        XCTAssertTrue(state.expanded)
        XCTAssertEqual(state.layout.width, 355)
        // Entering HQ or hiding the panel makes the current owner nil.
        drag.commit(ifCurrent: nil, inspector: state) { _ in XCTFail() }
        XCTAssertTrue(state.expanded)
        drag.commit(ifCurrent: .project(b, expanded: false), inspector: state) { _ in XCTFail() }
        XCTAssertEqual(state.layout.width, 355)
        state.select(b)
        state.expanded = true
        // A callback from the old view may still hold the old owner.
        drag.commit(ifCurrent: owner, inspector: state) { _ in XCTFail() }
        XCTAssertEqual(state.layout.width, SessionInspector.Layout().width)
        XCTAssertTrue(state.expanded)
        state.select(a)
        XCTAssertEqual(state.layout.width, 355)
    }

    @MainActor
    func testFinishedDragCommitsOnlyToItsOwnLayout() throws {
        let state = try inspector()
        let id = UUID()
        state.select(id)
        state.expanded = true
        let project = PanelDrag.Owner.project(id, expanded: true)
        var drag = PanelDrag(owner: project, width: PanelHandle.maxWidth, limit: 680)
        drag.move(by: 80, limit: 680)
        drag.commit(ifCurrent: project, inspector: state) { _ in XCTFail() }
        XCTAssertFalse(state.expanded)
        XCTAssertEqual(state.layout.width, 600)
        state.select(nil)
        state.select(id)
        XCTAssertEqual(state.layout.width, 600)

        let legacy = PanelDrag.Owner.legacy(id)
        var old = PanelDrag(owner: legacy, width: 250, limit: 680)
        old.move(by: -40, limit: 680)
        old.commit(ifCurrent: .project(id, expanded: false), inspector: state) { _ in XCTFail() }
        old.commit(ifCurrent: .legacy(UUID()), inspector: state) { _ in XCTFail() }
        var saved: Double?
        old.commit(ifCurrent: legacy, inspector: state) { saved = $0 }
        XCTAssertEqual(saved, 290)
        XCTAssertEqual(state.layout.width, 600)
    }
}
