import AppKit
import XCTest
@testable import omux

/// Adding, opening and deleting projects.
@MainActor
final class ProjectCommandTests: XCTestCase {
    private var shown: UUID?

    override func setUp() async throws { shown = RailState.shared.shownGroupID }
    override func tearDown() async throws { RailState.shared.shownGroupID = shown }

    func testClosingTheLastSessionStaysInItsProject() {
        let last = TabItem(name: "last"), a = TabItem(name: "a"), b = TabItem(name: "b")
        let first = TabGroup(name: "First", tabs: [a, b]), project = TabGroup(name: "Project", tabs: [last])
        let store = Store(testing: [first, project])
        store.selectedTabID = last.id
        store.closeTab(last.id)
        XCTAssertNil(store.selectedTabID, "no session of another project")
        XCTAssertEqual(store.selectedGroup?.id, project.id, "its start screen, where a new session starts in it")

        store.selectRelative(1)
        XCTAssertEqual(store.selectedTabID, a.id, "the next session is the first of the others, not the second")
        store.selectedTabID = nil
        store.selectRelative(-1)
        XCTAssertEqual(store.selectedTabID, b.id)
    }

    func testDeletingTheProjectOnShowGoesToTheOneBesideIt() {
        let groups = ["A", "B", "C", "D"].map { TabGroup(name: $0, tabs: $0 == "D" ? [] : [TabItem(name: "in \($0)"), TabItem(name: "more")]) }
        let store = Store(testing: groups)
        store.selectedTabID = groups[1].tabs[0].id
        store.deleteGroup(groups[0].id) { _ in .alertFirstButtonReturn }
        XCTAssertEqual(store.selectedTabID, groups[1].tabs[0].id, "another project's deletion changes nothing here")

        store.deleteGroup(groups[1].id) { _ in .alertFirstButtonReturn }
        XCTAssertEqual(store.selectedGroup?.id, groups[2].id)
        XCTAssertTrue(groups[2].tabs.contains { $0.id == store.selectedTabID })
        store.deleteGroup(groups[2].id) { _ in .alertFirstButtonReturn }
        XCTAssertNil(store.selectedTabID)
        XCTAssertEqual(store.selectedGroup?.id, groups[3].id, "a project without sessions opens on its start screen")
        store.deleteGroup(groups[3].id) { _ in .alertFirstButtonReturn }
        XCTAssertTrue(store.groups.isEmpty)
        XCTAssertNil(store.selectedGroup)
    }

    func testDeletingAProjectAlwaysAsksAndSaysWhatStays() {
        let tabs = [TabItem(name: "a"), TabItem(name: "b"), TabItem(name: "c")]
        let project = TabGroup(name: "Studio", tabs: tabs), one = TabGroup(name: "One", tabs: [TabItem(name: "d")]), empty = TabGroup(name: "Empty")
        let store = Store(testing: [project, one, empty])
        var asked: [String] = []
        func question(_ id: UUID) { store.deleteGroup(id) { asked.append($0.messageText + " " + $0.informativeText); return .alertSecondButtonReturn } }
        question(project.id)
        store.update(tabs[0].id) { $0.busy = true }
        question(project.id)
        for tab in tabs { store.update(tab.id) { $0.busy = true } }
        question(project.id)
        question(one.id)
        store.update(one.tabs[0].id) { $0.busy = true }
        question(one.id)
        question(empty.id)
        XCTAssertEqual(asked, [
            "Delete “Studio”? 3 sessions will be closed. The project's files stay where they are.",
            "Delete “Studio”? 3 sessions will be closed, 1 of them running. The project's files stay where they are.",
            "Delete “Studio”? 3 running sessions will be closed. The project's files stay where they are.",
            "Delete “One”? 1 session will be closed. The project's files stay where they are.",
            "Delete “One”? 1 running session will be closed. The project's files stay where they are.",
            "Delete “Empty”? The project's files stay where they are.",
        ])
        XCTAssertEqual(store.groups.count, 3, "Cancel keeps them all")
        XCTAssertEqual(store.allTabs.count, 4)
    }

    func testTheProjectNamedInTheQuestionIsDeletedAlsoWhenTheListMoves() {
        let live = TabItem(name: "live"), kept = TabItem(name: "kept")
        let named = TabGroup(name: "Named", tabs: [live]), neighbour = TabGroup(name: "Neighbour", tabs: [kept])
        let store = Store(testing: [neighbour, named], runtime: [live.id: TabRuntime()])
        store.deleteGroup(named.id) { _ in
            // An agent starts a turn meanwhile, which moves its project to the top.
            store.groups.swapAt(0, 1)
            return .alertFirstButtonReturn
        }
        XCTAssertEqual(store.groups.map(\.id), [neighbour.id])
        XCTAssertNotNil(store.tab(kept.id))
    }

    func testTheFolderGoesToTheProjectItWasAskedFor() {
        let bare = TabGroup(name: "Project 2"), other = TabGroup(name: "Other")
        let store = Store(testing: [other, bare])
        let chosen = store.askFolderIfMissing(bare.id) { question in
            XCTAssertEqual(question, "Choose the folder for Project 2")
            store.groups.swapAt(0, 1)
            return "/tmp/site"
        }
        XCTAssertTrue(chosen)
        XCTAssertEqual(store.groups.map(\.name), ["site", "Other"])
        XCTAssertEqual(store.groups.map(\.directory), ["/tmp/site", nil])

        let gone = store.askFolderIfMissing(other.id) { _ in
            store.groups.removeAll { $0.id == other.id }
            return "/tmp/other"
        }
        XCTAssertFalse(gone, "a project deleted meanwhile gets no session")
        XCTAssertEqual(store.groups.map(\.directory), ["/tmp/site"])
    }

    private func remote(_ name: String, _ host: String = "devbox", directory: String? = nil, tabs: [TabItem] = []) -> TabGroup {
        var group = TabGroup(name: name, directory: directory, tabs: tabs)
        group.host = host
        return group
    }

    func testAProjectOnAnotherMachineIsLeftOutOfWhatNeedsThisMac() {
        var away = remote("Away", directory: "~/code/app"), here = TabGroup(name: "Here", directory: "~/code/app")
        away.useWorktrees = true
        here.useWorktrees = true
        XCTAssertFalse(away.startsInWorktree, "the worktree would be made by this Mac's Git")
        XCTAssertTrue(here.startsInWorktree)

        let store = Store(testing: [away, here, remote("Bare")])
        XCTAssertEqual(store.localProject(at: NSHomeDirectory() + "/code/app")?.id, here.id)
        XCTAssertNil(store.localProject(at: "/code/other"))
        let asked = store.askFolderIfMissing(store.groups[2].id) { _ in XCTFail("a folder of this Mac is no answer"); return nil }
        XCTAssertTrue(asked, "it starts in the home folder there")
        XCTAssertNil(store.groups[2].directory)
    }

    func testASessionMovesOnlyToProjectsOnItsMachine() {
        let store = Store(testing: [TabGroup(name: "A"), remote("B", ""), remote("C"), remote("D"), remote("E", "other")])
        func targets(_ index: Int) -> [String] { store.projectsToMove(from: store.groups[index].id).map(\.name) }
        XCTAssertEqual(targets(0), ["B"], "a machine field left empty is this Mac")
        XCTAssertEqual(targets(2), ["D"])
        XCTAssertEqual(targets(4), [])
    }

    func testAShellBesideASessionGetsItsFolderAsSaved() {
        let own = TabItem(name: "own", directory: "~/code/app/web"), plain = TabItem(name: "plain")
        let group = remote("Away", directory: "~/code/app", tabs: [own, plain])
        XCTAssertEqual(Store.shell(beside: own, in: group).directory, "~/code/app/web", "not this Mac's home folder")
        XCTAssertNil(Store.shell(beside: plain, in: group).directory, "it starts in the project's")
        XCTAssertEqual(Store.shell(beside: plain, in: group).provider, .shell)
    }
}
