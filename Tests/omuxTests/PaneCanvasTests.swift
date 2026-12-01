import AppKit
import SwiftUI
import XCTest
@testable import omux
@testable import OmuxCore

/// Panes and tabs: sessions of any project side by side, and sessions or projects in tabs of their own.
final class PaneCanvasTests: XCTestCase {
    let a = UUID(), b = UUID(), c = UUID(), d = UUID()

    private func pair(_ x: UUID, _ y: UUID) -> PaneLayout { .split(axis: .horizontal, first: .session(x), second: .session(y)) }

    // MARK: The model

    func testRemovingKeepsATabWithOneSessionButNotPanes() {
        let panes = PaneCanvas(layout: pair(a, b))
        let tab = PaneCanvas(layout: pair(c, d), isTab: true, focus: d)
        let left = [panes, tab].removing(a).removing(d)
        XCTAssertEqual(left.count, 1, "two panes less one are no panes")
        XCTAssertEqual(left.first?.layout, .session(c))
        XCTAssertEqual(left.first?.focus, c, "the focus moves to a pane that stays")
        XCTAssertTrue([PaneCanvas(layout: .session(c), isTab: true)].removing(c).isEmpty, "an empty tab goes")
    }

    func testKeepingPutsASessionOnOneCanvasAtMost() {
        let first = PaneCanvas(layout: pair(a, b))
        let second = PaneCanvas(layout: pair(b, c), isTab: true, focus: b)
        let kept = [first, second].keeping { $0 != d }
        XCTAssertEqual(kept.map(\.layout), [pair(a, b), .session(c)])
        XCTAssertEqual(kept.last?.focus, c)
        XCTAssertEqual([PaneCanvas(layout: pair(a, d))].keeping { $0 != d }, [], "panes of one are dropped")
    }

    func testFrontIsTheLastSelectedPane() {
        XCTAssertEqual(PaneCanvas(layout: pair(a, b), focus: b).front, b)
        XCTAssertEqual(PaneCanvas(layout: pair(a, b), focus: c).front, a, "a focus no longer there falls back to the first pane")
    }

    func testOldLayoutsBecomeCanvasesAndAreStillWritten() {
        let one = TabGroup(name: "one", tabs: [TabItem(name: "a"), TabItem(name: "b")])
        let two = TabGroup(name: "two", tabs: [TabItem(name: "c"), TabItem(name: "d")])
        let (a, b, c, d) = (one.tabs[0].id, one.tabs[1].id, two.tabs[0].id, two.tabs[1].id)
        let canvases = [PaneCanvas].from(layouts: [two.id.uuidString: pair(c, d), one.id.uuidString: pair(a, b)], groups: [one, two])
        XCTAssertEqual(canvases.map(\.layout), [pair(a, b), pair(c, d)], "in the order of the projects")
        XCTAssertTrue(canvases.allSatisfy { !$0.isTab })

        // A build from before tabs sees each project's panes; a tab or mixed panes it can't show.
        let now = [PaneCanvas(layout: pair(a, b)), PaneCanvas(layout: pair(c, d), isTab: true)]
        XCTAssertEqual(now.layoutsByProject([one, two]), [one.id.uuidString: pair(a, b)])
        XCTAssertEqual([PaneCanvas(layout: pair(a, c))].layoutsByProject([one, two]), [:])
    }

    func testAWorkspaceKeepsItsCanvases() throws {
        let tab = PaneCanvas(layout: pair(a, b), isTab: true, focus: b)
        let panes = PaneCanvas(layout: pair(c, d))
        let data = try JSONEncoder().encode(Workspace(canvases: [tab, panes]))
        let read = try JSONDecoder().decode(Workspace.self, from: data)
        XCTAssertEqual(read.canvases, [tab, panes])

        // From before tabs: no canvases, so the layouts stand in.
        let old = try JSONDecoder().decode(Workspace.self, from: Data(#"{"groups": [], "layouts": {}}"#.utf8))
        XCTAssertNil(old.canvases)

        // A canvas that can't be read goes; the others and the projects stay.
        let json = #"{"groups": [{"name": "p", "tabs": []}], "canvases": [{"layout": {"session": "\#(a.uuidString)"}, "tab": true}, {"layout": 7}]}"#
        let mixed = try JSONDecoder().decode(Workspace.self, from: Data(json.utf8))
        XCTAssertEqual(mixed.groups.count, 1)
        XCTAssertEqual(mixed.canvases?.map(\.layout), [.session(a)])
        XCTAssertEqual(mixed.canvases?.first?.isTab, true)
    }

    // MARK: In the store

    /// Store.shared saves the workspace; never let that be the real one.
    @MainActor
    private func withStore(_ body: (Store) throws -> Void) throws {
        let scratch = FileManager.default.temporaryDirectory.appendingPathComponent("omux-tests-\(UUID().uuidString)")
        setenv("OMUX_WORKSPACE_DIRECTORY", scratch.path, 0)
        let support = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        guard !Persistence.directory.standardizedFileURL.path.hasPrefix(support.standardizedFileURL.path) else {
            throw XCTSkip("needs a disposable workspace (OMUX_WORKSPACE_DIRECTORY)")
        }
        _ = NSApplication.shared
        let store = Store.shared
        let saved = (store.groups, store.canvases, store.selectedTabID, store.maximizedID)
        defer { (store.groups, store.canvases, store.selectedTabID, store.maximizedID) = saved }
        try body(store)
    }

    @MainActor
    func testSessionsOfTwoProjectsShareThePanes() throws {
        try withStore { store in
            let one = TabGroup(name: "one", tabs: [TabItem(name: "a"), TabItem(name: "b")])
            let two = TabGroup(name: "two", tabs: [TabItem(name: "c")])
            let (a, b, c) = (one.tabs[0].id, one.tabs[1].id, two.tabs[0].id)
            store.groups = [one, two]
            store.canvases = [PaneCanvas(layout: pair(a, b))]
            store.selectedTabID = c

            store.splitPane(c, with: a, axis: .horizontal)
            XCTAssertEqual(store.canvases.map(\.layout), [pair(c, a)], "a left its project's panes for c's, and b's two panes became none")
            XCTAssertEqual(store.shownLayout, pair(c, a))
            XCTAssertEqual(store.selectedTabID, a)

            // A drop from the sidebar does the same.
            store.dropSession(b, on: c, edge: .bottom)
            XCTAssertEqual(store.shownLayout?.ids, [c, b, a])
        }
    }

    @MainActor
    func testASessionOpensInATabOfItsOwn() throws {
        try withStore { store in
            let one = TabGroup(name: "one", tabs: [TabItem(name: "a"), TabItem(name: "b"), TabItem(name: "c")])
            let (a, b, c) = (one.tabs[0].id, one.tabs[1].id, one.tabs[2].id)
            store.groups = [one]
            store.canvases = [PaneCanvas(layout: pair(a, b))]
            store.selectedTabID = a

            store.openInNewTab(b)
            XCTAssertEqual(store.canvases.map(\.layout), [.session(b)], "b left the panes, which a alone doesn't make")
            XCTAssertEqual(store.tabCanvases.count, 1)
            XCTAssertEqual(store.selectedTabID, b)
            XCTAssertEqual(store.activeCanvasID, store.tabCanvases.first?.id)
            XCTAssertNil(store.shownLayout, "one session on a tab shows alone")
            XCTAssertEqual(store.mainSessionID, a, "the main view goes back to what it showed")

            // Split on the tab, the new pane stays on the tab.
            store.splitPane(b, with: c, axis: .vertical)
            XCTAssertEqual(store.tabCanvases.first?.layout, .split(axis: .vertical, first: .session(b), second: .session(c)))
            XCTAssertTrue(store.isOnTab(c))

            store.selectCanvas(nil)
            XCTAssertEqual(store.selectedTabID, a)
            XCTAssertNil(store.activeCanvasID)
            store.selectCanvas(store.tabCanvases.first?.id)
            XCTAssertEqual(store.selectedTabID, c, "back on the pane selected there last")

            // Closing a session on the tab leaves the tab to the other one.
            store.removeFromSplit(c)
            XCTAssertEqual(store.tabCanvases.first?.layout, .session(b))
            store.removeFromSplit(b)
            XCTAssertTrue(store.tabCanvases.isEmpty, "the last pane of a tab closes it")
        }
    }

    @MainActor
    func testAProjectOpensInATabWithItsPanes() throws {
        try withStore { store in
            let one = TabGroup(name: "one", tabs: [TabItem(name: "a"), TabItem(name: "b")])
            let two = TabGroup(name: "two", tabs: [TabItem(name: "c"), TabItem(name: "d")])
            let (a, b, c, d) = (one.tabs[0].id, one.tabs[1].id, two.tabs[0].id, two.tabs[1].id)
            store.groups = [one, two]
            store.canvases = [PaneCanvas(layout: pair(a, b), focus: b)]
            store.selectedTabID = c

            store.openInNewTab(group: one.id)
            XCTAssertEqual(store.tabCanvases.map(\.layout), [pair(a, b)], "its panes, now with a tab")
            XCTAssertEqual(store.selectedTabID, b)

            // Without panes, the session it showed last.
            store.selectCanvas(nil)
            XCTAssertEqual(store.selectedTabID, c)
            store.openInNewTab(group: two.id)
            XCTAssertEqual(store.tabCanvases.count, 2)
            XCTAssertTrue(store.isOnTab(store.selectedTabID!))
            XCTAssertTrue([c, d].contains(store.selectedTabID!))

            // Closing the tab on show goes to its neighbour; the last one back to the main view.
            let shownTab = store.activeCanvasID!
            store.closeCanvas(shownTab)
            XCTAssertEqual(store.activeCanvasID, store.tabCanvases.first?.id)
            store.closeCanvas(store.tabCanvases.first!.id)
            XCTAssertTrue(store.tabCanvases.isEmpty)
            XCTAssertNil(store.activeCanvasID)
            XCTAssertNotNil(store.selectedTabID)
        }
    }

    @MainActor
    func testAProjectShownInAPaneBringsASessionBeside() throws {
        try withStore { store in
            let one = TabGroup(name: "one", tabs: [TabItem(name: "a")])
            let two = TabGroup(name: "two", tabs: [TabItem(name: "c")])
            let (a, c) = (one.tabs[0].id, two.tabs[0].id)
            store.groups = [one, two]
            store.canvases = []
            store.selectedTabID = a

            store.showInPane(group: two.id, axis: .horizontal)
            XCTAssertEqual(store.shownLayout, pair(a, c))
            XCTAssertEqual(store.selectedTabID, c)
            // Its session already on screen: only selected, not moved.
            store.selectedTabID = a
            store.showInPane(group: two.id, axis: .vertical)
            XCTAssertEqual(store.shownLayout, pair(a, c))
            XCTAssertEqual(store.selectedTabID, c)
        }
    }

    @MainActor
    func testTabsCycleWithTheMainViewFirst() throws {
        try withStore { store in
            let one = TabGroup(name: "one", tabs: [TabItem(name: "a"), TabItem(name: "b"), TabItem(name: "c")])
            let (a, b, c) = (one.tabs[0].id, one.tabs[1].id, one.tabs[2].id)
            store.groups = [one]
            store.canvases = []
            store.selectedTabID = a
            store.openInNewTab(b)
            store.openInNewTab(c)
            store.selectCanvas(nil)
            XCTAssertEqual(store.selectedTabID, a)
            store.cycleCanvas(by: 1)
            XCTAssertEqual(store.selectedTabID, b)
            store.cycleCanvas(by: 1)
            XCTAssertEqual(store.selectedTabID, c)
            store.cycleCanvas(by: 1)
            XCTAssertEqual(store.selectedTabID, a, "round at the end")
            store.cycleCanvas(by: -1)
            XCTAssertEqual(store.selectedTabID, c)
        }
    }

    /// ⌥⌘S on a tab that holds one session says Show Side by Side; it used to close the tab.
    @MainActor
    func testSideBySideOnATabOfOneKeepsTheTab() throws {
        try withStore { store in
            let one = TabGroup(name: "one", tabs: [TabItem(name: "a"), TabItem(name: "b")])
            let (a, b) = (one.tabs[0].id, one.tabs[1].id)
            store.groups = [one]
            store.canvases = []
            store.selectedTabID = a
            store.openInNewTab(b)
            XCTAssertTrue(store.splitIDs.isEmpty)
            store.toggleSplit(b)
            XCTAssertEqual(store.tabCanvases.map(\.layout), [.session(b)], "the tab stays, as the menu promised")
        }
    }

    /// Opening a project in a tab again goes to its tab; it used to take a session out of it.
    @MainActor
    func testAProjectOpenedAgainGoesToItsTab() throws {
        try withStore { store in
            let one = TabGroup(name: "one", tabs: [TabItem(name: "a"), TabItem(name: "b")])
            let two = TabGroup(name: "two", tabs: [TabItem(name: "c")])
            let (a, b, c) = (one.tabs[0].id, one.tabs[1].id, two.tabs[0].id)
            store.groups = [one, two]
            store.canvases = [PaneCanvas(layout: pair(a, b), focus: b)]
            store.selectedTabID = c
            store.openInNewTab(group: one.id)
            RailState.shared.noteSelection(in: store)
            store.selectCanvas(nil)
            store.openInNewTab(group: one.id)
            XCTAssertEqual(store.tabCanvases.map(\.layout), [pair(a, b)])
            XCTAssertEqual(store.selectedTabID, b)
        }
    }

    /// Closing the selected pane on a tab keeps the tab on show, on a pane that stays; the
    /// last one gone, the strip's main item is that session.
    @MainActor
    func testClosingTheSelectedPaneOnATabStaysOnTheTab() throws {
        try withStore { store in
            let one = TabGroup(name: "one", tabs: [TabItem(name: "a"), TabItem(name: "b"), TabItem(name: "c")])
            let (a, b, c) = (one.tabs[0].id, one.tabs[1].id, one.tabs[2].id)
            store.groups = [one]
            store.canvases = [PaneCanvas(layout: pair(b, c), isTab: true, focus: c)]
            store.selectedTabID = a
            store.selectedTabID = c
            store.removeFromSplit(c)
            XCTAssertEqual(store.selectedTabID, b)
            XCTAssertNotNil(store.activeCanvasID)
            store.removeFromSplit(b)
            XCTAssertTrue(store.tabCanvases.isEmpty)
            XCTAssertEqual(store.selectedTabID, b)
            XCTAssertEqual(store.mainSessionID, b, "the main item names the session on screen")
        }
    }
}
