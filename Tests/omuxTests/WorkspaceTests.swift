import XCTest
@testable import omux
import OmuxCore

final class WorkspaceTests: XCTestCase {
    /// Saved by a version that had pages and tools per project: the rest of the layout is kept.
    func testALayoutSavedWithProjectToolsStillLoads() throws {
        let project = UUID(), tab = UUID()
        let saved = """
        {"pinned":["\(tab)"],"archived":[],"recent":["\(tab)"],"collapsed":[],"order":["\(project)"],"hidden":["\(project)",["Workflows"]]}
        """
        let layout = try JSONDecoder().decode(WorkspaceLayout.self, from: Data(saved.utf8))
        XCTAssertEqual(layout.order, [project])
        XCTAssertEqual(layout.pinned, [tab])
        XCTAssertEqual(layout.recent, [tab])
    }

    func testProjectSwitchUsesLastVisitBeforeBackgroundActivity() throws {
        let one = TabItem(name: "One"), two = TabItem(name: "Two"), three = TabItem(name: "Three")
        let project = TabGroup(name: "Studio", tabs: [one, two, three])
        let runtime = [one.id: TabRuntime(lastActivity: Date(), statusState: .blocked)]
        var layout = WorkspaceLayout()
        layout.visit(two.id)
        layout.visit(three.id)
        layout.visit(UUID())
        layout = try JSONDecoder().decode(WorkspaceLayout.self, from: JSONEncoder().encode(layout))
        XCTAssertEqual(layout.lastSession(in: project, selected: two.id, remembered: three.id, runtime: runtime), two.id)
        XCTAssertEqual(layout.lastSession(in: project, selected: UUID(), remembered: three.id, runtime: runtime), three.id)
        layout.toggleArchive(three.id)
        XCTAssertEqual(layout.lastSession(in: project, selected: three.id, remembered: three.id, runtime: runtime), two.id)
        layout.toggleArchive(two.id)
        layout.toggleArchive(one.id)
        XCTAssertNil(layout.lastSession(in: project, selected: nil, remembered: nil, runtime: runtime))
    }

    func testProjectSwitchUsesRecentActivityOnlyWhenVisitHistoryIsMissing() {
        let one = TabItem(name: "One"), two = TabItem(name: "Two")
        let project = TabGroup(name: "Studio", tabs: [one, two])
        let layout = WorkspaceLayout()
        let runtime = [two.id: TabRuntime(lastActivity: Date())]
        XCTAssertEqual(layout.lastSession(in: project, selected: nil, remembered: UUID(), runtime: runtime), two.id)
        XCTAssertEqual(layout.lastSession(in: project, selected: nil, remembered: two.id, runtime: [:]), two.id)
        XCTAssertEqual(layout.lastSession(in: project, selected: nil, remembered: nil, runtime: [:]), one.id)
    }

    #if DEBUG
    @MainActor
    func testAProjectWithoutSessionsIsOnShowAndNewSessionsStartInIt() {
        let one = TabItem(name: "One"), two = TabItem(name: "Two")
        let project = TabGroup(name: "Studio", tabs: [one, two]), empty = TabGroup(name: "Empty"), other = TabGroup(name: "Other")
        let rail = RailState.shared
        let previous = rail.shownGroupID, open = rail.open
        defer { rail.shownGroupID = previous; rail.open = open }
        let store = Store(testing: [project, empty, other])
        store.selectedTabID = two.id
        store.switchProject(empty)
        XCTAssertNil(store.selectedTabID)
        XCTAssertNil(store.visibleSelection)
        XCTAssertEqual(store.selectedGroup?.id, empty.id)
        store.switchProject(other)
        XCTAssertEqual(store.selectedGroup?.id, other.id)
        XCTAssertNil(store.terminal(ifRunning: two.id))
        store.switchProject(project)
        XCTAssertNotNil(store.visibleSelection)
        XCTAssertEqual(store.visibleSelection?.project, project.id)
    }
    #endif

    func testProjectDragKeepsPinsAndSurvivesAutomaticReordering() throws {
        var groups = (0..<10).map { TabGroup(name: "Project \($0)") }
        groups[0].pinned = true
        groups[1].pinned = true
        let ids = groups.map(\.id)
        var layout = WorkspaceLayout()
        layout.move(ids[9], onto: ids[0], groups: groups)
        XCTAssertEqual(layout.order, [ids[0], ids[1], ids[9]] + ids[2...8])
        layout.move(ids[1], onto: ids[0], groups: groups)
        let restored = try JSONDecoder().decode(WorkspaceLayout.self, from: JSONEncoder().encode(layout))
        XCTAssertEqual(restored.arranged(groups.reversed()).map(\.id), layout.order)
        groups.removeFirst()
        groups.append(TabGroup(name: "New"))
        layout.prune(groups: groups)
        XCTAssertFalse(layout.order.contains(ids[0]))
        XCTAssertEqual(layout.arranged(groups).last?.name, "New")
        XCTAssertEqual(layout.arranged(groups).first?.id, ids[1])
    }

    func testSessionPinsArchiveAndRecentAreIndependentOfProcessState() {
        var layout = WorkspaceLayout()
        let first = TabItem(name: "Shell"), second = TabItem(name: "Code")
        layout.visit(first.id)
        layout.visit(second.id)
        layout.visit(first.id)
        XCTAssertEqual(layout.recent, [first.id, second.id])
        layout.togglePin(first.id)
        layout.toggleArchive(first.id)
        XCTAssertFalse(layout.pinned.contains(first.id))
        XCTAssertTrue(layout.archived.contains(first.id))
        layout.togglePin(first.id)
        XCTAssertTrue(layout.archived.isEmpty)
        layout.prune(groups: [TabGroup(name: "B", tabs: [second])])
        XCTAssertTrue(layout.pinned.isEmpty)
        XCTAssertEqual(layout.recent, [second.id])
    }
}
