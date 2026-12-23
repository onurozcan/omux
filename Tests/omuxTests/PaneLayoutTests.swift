import SwiftUI
import XCTest
@testable import omux
@testable import OmuxCore

final class PaneLayoutTests: XCTestCase {
    let a = UUID(), b = UUID(), c = UUID(), d = UUID()

    func testSplittingPutsTheNewPaneAfterOrBefore() {
        let right = PaneLayout.session(a).splitting(a, with: b, axis: .horizontal)
        XCTAssertEqual(right, .split(axis: .horizontal, first: .session(a), second: .session(b)))
        let above = PaneLayout.session(a).splitting(a, with: b, axis: .vertical, before: true)
        XCTAssertEqual(above, .split(axis: .vertical, first: .session(b), second: .session(a)))
        // Deep in the tree, and only the named pane.
        let tree = right.splitting(b, with: c, axis: .vertical)
        XCTAssertEqual(tree.ids, [a, b, c])
        XCTAssertEqual(tree, .split(axis: .horizontal, first: .session(a),
                                    second: .split(axis: .vertical, first: .session(b), second: .session(c))))
        XCTAssertEqual(tree.splitting(d, with: a, axis: .horizontal), tree, "an unknown pane changes nothing")
    }

    func testRemovingCollapsesTheSplit() {
        let tree = PaneLayout.session(a).splitting(a, with: b, axis: .horizontal).splitting(b, with: c, axis: .vertical)
        XCTAssertEqual(tree.removing(c), .split(axis: .horizontal, first: .session(a), second: .session(b)))
        XCTAssertEqual(tree.removing(a), .split(axis: .vertical, first: .session(b), second: .session(c)))
        XCTAssertEqual(tree.removing(b)?.ids, [a, c])
        XCTAssertNil(PaneLayout.session(a).removing(a))
        XCTAssertEqual(tree.removing(d), tree)
    }

    func testMovingToAnEdge() {
        let tree = PaneLayout.session(a).splitting(a, with: b, axis: .horizontal).splitting(b, with: c, axis: .vertical)
        // c goes to the left of a: a's pane splits horizontally with c first.
        let moved = tree.moving(c, to: a, edge: .leading)
        XCTAssertEqual(moved, .split(axis: .horizontal,
                                     first: .split(axis: .horizontal, first: .session(c), second: .session(a)),
                                     second: .session(b)))
        XCTAssertEqual(tree.moving(a, to: b, edge: .bottom).ids, [b, a, c])
        XCTAssertEqual(tree.moving(a, to: a, edge: .top), tree, "onto itself changes nothing")
        XCTAssertEqual(tree.moving(d, to: a, edge: .top), tree)
        XCTAssertEqual(tree.moving(a, to: d, edge: .top), tree)
        XCTAssertEqual(Set(tree.moving(c, to: a, edge: .trailing).ids), Set(tree.ids), "nothing is lost in a move")
    }

    func testKeepingDropsClosedSessions() {
        let tree = PaneLayout.session(a).splitting(a, with: b, axis: .horizontal).splitting(b, with: c, axis: .vertical)
        XCTAssertEqual(tree.keeping { $0 != b }, .split(axis: .horizontal, first: .session(a), second: .session(c)))
        XCTAssertEqual(tree.keeping { $0 == c }, .session(c))
        XCTAssertNil(tree.keeping { _ in false })
    }

    func testDropEdgeIsTheNearestSide() {
        let size = CGSize(width: 800, height: 200)
        XCTAssertEqual(PaneDropDelegate.edge(at: CGPoint(x: 20, y: 100), in: size), .leading)
        XCTAssertEqual(PaneDropDelegate.edge(at: CGPoint(x: 780, y: 100), in: size), .trailing)
        XCTAssertEqual(PaneDropDelegate.edge(at: CGPoint(x: 400, y: 10), in: size), .top)
        XCTAssertEqual(PaneDropDelegate.edge(at: CGPoint(x: 400, y: 190), in: size), .bottom)
        // Shares, not pixels: 60 px from the left of a wide pane is still nearer the left than
        // 60 px from the top of a short one.
        XCTAssertEqual(PaneDropDelegate.edge(at: CGPoint(x: 60, y: 60), in: size), .leading)
    }

    func testLayoutRoundTripsThroughTheWorkspace() throws {
        let tree = PaneLayout.session(a).splitting(a, with: b, axis: .horizontal).splitting(b, with: c, axis: .vertical)
        let project = UUID()
        let data = try JSONEncoder().encode(Workspace(groups: [], selectedTabID: a, layouts: [project.uuidString: tree]))
        XCTAssertEqual(try JSONDecoder().decode(Workspace.self, from: data).layouts[project.uuidString], tree)
        // Older files have no layouts; a broken one doesn't take the workspace down with it.
        XCTAssertEqual(try JSONDecoder().decode(Workspace.self, from: Data(#"{"groups":[]}"#.utf8)).layouts, [:])
        let broken = try JSONDecoder().decode(Workspace.self, from: Data(#"{"groups":[],"layouts":{"x":{"axis":"diagonal"}}}"#.utf8))
        XCTAssertEqual(broken.layouts, [:])
        // The single layout of the previous beta lands on its first session's project.
        var group = TabGroup(name: "p")
        group.tabs = [TabItem(name: "a"), TabItem(name: "b")]
        let legacy = PaneLayout.session(group.tabs[0].id).splitting(group.tabs[0].id, with: group.tabs[1].id, axis: .horizontal)
        let old = try JSONEncoder().encode(["groups": AnyEncodable([group]), "layout": AnyEncodable(legacy)])
        XCTAssertEqual(try JSONDecoder().decode(Workspace.self, from: old).layouts[group.id.uuidString], legacy)
    }

    func testResizingByPathIsClamped() {
        let tree = PaneLayout.session(a).splitting(a, with: b, axis: .horizontal).splitting(b, with: c, axis: .vertical)
        guard case .split(_, let outer, _, let inner) = tree.resizing([], to: 0.3), case .split(_, let innerFraction, _, _) = inner else {
            return XCTFail("shape changed")
        }
        XCTAssertEqual(outer, 0.3)
        XCTAssertEqual(innerFraction, 0.5, "only the addressed split changes")
        guard case .split(_, let outer2, _, let inner2) = tree.resizing([true], to: 0.99), case .split(_, let innerFraction2, _, _) = inner2 else {
            return XCTFail("shape changed")
        }
        XCTAssertEqual(outer2, 0.5)
        XCTAssertEqual(innerFraction2, 0.85, "clamped so neither half can vanish")
        XCTAssertEqual(tree.resizing([false], to: 0.2), tree, "a leaf has nothing to resize")
        XCTAssertEqual(tree.resizing([], to: 0.3).ids, tree.ids)
    }

    func testNeighbourAcrossASplit() {
        let sideBySide = PaneLayout.split(axis: .horizontal, first: .session(a), second: .session(b))
        XCTAssertEqual(sideBySide.neighbour(of: a, toward: .trailing), b)
        XCTAssertEqual(sideBySide.neighbour(of: b, toward: .leading), a)
        XCTAssertNil(sideBySide.neighbour(of: a, toward: .leading), "nothing beyond the layout's edge")
        XCTAssertNil(sideBySide.neighbour(of: a, toward: .top))
        XCTAssertNil(sideBySide.neighbour(of: b, toward: .bottom))

        let stacked = PaneLayout.split(axis: .vertical, fraction: 0.3, first: .session(a), second: .session(b))
        XCTAssertEqual(stacked.neighbour(of: a, toward: .bottom), b)
        XCTAssertEqual(stacked.neighbour(of: b, toward: .top), a)
        XCTAssertNil(stacked.neighbour(of: a, toward: .trailing))

        XCTAssertNil(PaneLayout.session(a).neighbour(of: a, toward: .trailing), "one pane has no neighbour")
        XCTAssertNil(sideBySide.neighbour(of: c, toward: .trailing), "a session that isn't a pane")
    }

    func testNeighbourPrefersTheLongestSharedSide() {
        // a | (b over c): from a, the taller of b and c; a tie goes to the first in reading order.
        let even = PaneLayout.split(axis: .horizontal, first: .session(a),
                                    second: .split(axis: .vertical, first: .session(b), second: .session(c)))
        XCTAssertEqual(even.neighbour(of: a, toward: .trailing), b)
        XCTAssertEqual(even.neighbour(of: b, toward: .leading), a)
        XCTAssertEqual(even.neighbour(of: c, toward: .leading), a)
        XCTAssertEqual(even.neighbour(of: b, toward: .bottom), c)
        XCTAssertEqual(even.neighbour(of: c, toward: .top), b)
        let shortTop = PaneLayout.split(axis: .horizontal, fraction: 0.6, first: .session(a),
                                        second: .split(axis: .vertical, fraction: 0.3, first: .session(b), second: .session(c)))
        XCTAssertEqual(shortTop.neighbour(of: a, toward: .trailing), c)

        // (a | b) over c, with a narrow a: going up from c lands on b.
        let wideBottom = PaneLayout.split(axis: .vertical, first: .split(axis: .horizontal, fraction: 0.3, first: .session(a), second: .session(b)),
                                          second: .session(c))
        XCTAssertEqual(wideBottom.neighbour(of: c, toward: .top), b)
        XCTAssertEqual(wideBottom.neighbour(of: a, toward: .bottom), c)
        XCTAssertNil(wideBottom.neighbour(of: b, toward: .trailing))
    }

    func testNeighbourInAGridWithUnevenRows() {
        // (a over b) | (c over d), the left column halved and the right one split at 0.8.
        let grid = PaneLayout.split(axis: .horizontal, fraction: 0.4,
                                    first: .split(axis: .vertical, first: .session(a), second: .session(b)),
                                    second: .split(axis: .vertical, fraction: 0.8, first: .session(c), second: .session(d)))
        XCTAssertEqual(grid.neighbour(of: a, toward: .trailing), c)
        XCTAssertEqual(grid.neighbour(of: b, toward: .trailing), c, "b shares 0.3 with c and 0.2 with d")
        XCTAssertEqual(grid.neighbour(of: d, toward: .leading), b)
        XCTAssertEqual(grid.neighbour(of: c, toward: .leading), a)
        XCTAssertEqual(grid.neighbour(of: a, toward: .bottom), b)
        XCTAssertEqual(grid.neighbour(of: d, toward: .top), c)
        XCTAssertNil(grid.neighbour(of: d, toward: .trailing))
        XCTAssertNil(grid.neighbour(of: b, toward: .bottom))
    }
}

private struct AnyEncodable: Encodable {
    let value: Encodable
    init(_ value: Encodable) { self.value = value }
    func encode(to encoder: Encoder) throws { try value.encode(to: encoder) }
}

#if DEBUG
extension PaneLayoutTests {
    @MainActor
    func testRemovingTheSelectedPaneKeepsTheSurvivingPanesVisible() {
        let one = TabItem(name: "one"), two = TabItem(name: "two"), three = TabItem(name: "three")
        let group = TabGroup(name: "Studio", tabs: [one, two, three])
        let store = Store(testing: [group])
        store.splitPane(one.id, with: two.id, axis: .horizontal)
        store.splitPane(two.id, with: three.id, axis: .vertical)
        XCTAssertEqual(store.selectedTabID, three.id)
        store.removeFromSplit(three.id)
        XCTAssertEqual(store.selectedTabID, one.id)
        XCTAssertEqual(store.shownIDs, [one.id, two.id])

        store.maximize(one.id)
        store.toggleSplit(one.id)
        XCTAssertNil(store.maximizedID)
        XCTAssertNil(store.layouts[group.id])
        XCTAssertEqual(store.selectedTabID, two.id)
        XCTAssertEqual(store.shownIDs, [two.id])
        XCTAssertEqual(store.groups[0].tabs.count, 3)
    }

    @MainActor
    func testALateClickDoesNotBringBackARemovedPane() {
        let one = TabItem(name: "one"), two = TabItem(name: "two")
        let store = Store(testing: [TabGroup(name: "Studio", tabs: [one, two])])
        store.splitPane(one.id, with: two.id, axis: .vertical)
        store.selectPane(one.id)
        XCTAssertEqual(store.selectedTabID, one.id)
        store.selectPane(two.id)
        XCTAssertEqual(store.selectedTabID, two.id)

        store.removeFromSplit(two.id)
        store.selectPane(two.id)
        XCTAssertEqual(store.selectedTabID, one.id)
        XCTAssertEqual(store.shownIDs, [one.id])
    }

    @MainActor
    func testRemovingBackgroundPaneAndStandaloneSessionPreservesHome() {
        let one = TabItem(name: "one"), two = TabItem(name: "two"), single = TabItem(name: "single")
        let group = TabGroup(name: "Studio", tabs: [one, two, single])
        let home = HomeState()
        let store = Store(testing: [group], home: home)
        store.splitPane(one.id, with: two.id, axis: .horizontal)
        store.selectedTabID = single.id
        home.page = .hq
        home.shown = true

        store.removeFromSplit(single.id)
        XCTAssertEqual(store.selectedTabID, single.id)
        XCTAssertEqual(store.splitIDs, [one.id, two.id])
        XCTAssertTrue(store.viewingHQ)
        store.removeFromSplit(two.id)
        XCTAssertEqual(store.selectedTabID, single.id)
        XCTAssertTrue(store.splitIDs.isEmpty)
        XCTAssertTrue(store.viewingHQ)
    }

    @MainActor
    func testRemovingSelectedPaneBehindHomeDoesNotNavigate() {
        let one = TabItem(name: "one"), two = TabItem(name: "two")
        let group = TabGroup(name: "Studio", tabs: [one, two])
        let home = HomeState()
        let store = Store(testing: [group], home: home)
        store.splitPane(one.id, with: two.id, axis: .horizontal)
        home.shown = true
        store.removeFromSplit(two.id)
        XCTAssertTrue(home.shown)
        XCTAssertEqual(store.selectedTabID, one.id)
        XCTAssertNil(store.visibleSelection)
        store.selectedTabID = one.id
        XCTAssertFalse(home.shown)
        XCTAssertEqual(store.visibleSelection?.tab, one.id)
    }

    @MainActor
    func testBackgroundReplacementKeepsStatsAndMovingVisibleSessionUpdatesProject() {
        let one = TabItem(name: "one"), two = TabItem(name: "two")
        let from = TabGroup(name: "Studio", tabs: [one, two]), to = TabGroup(name: "API", tabs: [])
        let store = Store(testing: [from, to])
        store.splitPane(one.id, with: two.id, axis: .horizontal)
        store.showStats = true
        XCTAssertNil(store.visibleSelection)
        store.removeFromSplit(two.id)
        XCTAssertTrue(store.showStats)
        XCTAssertNil(store.visibleSelection)
        XCTAssertEqual(store.selectedTabID, one.id)
        store.selectedTabID = one.id
        XCTAssertFalse(store.showStats)
        XCTAssertEqual(store.visibleSelection, .init(tab: one.id, project: from.id))
        store.moveTab(one.id, toGroup: to.id)
        XCTAssertEqual(store.visibleSelection, .init(tab: one.id, project: to.id))
    }

    @MainActor
    func testRestoreDropsForeignAndStalePanesAndCollapsesSingles() {
        let one = TabItem(name: "one"), two = TabItem(name: "two"), moved = TabItem(name: "moved")
        let from = TabGroup(name: "from", tabs: [one, two]), to = TabGroup(name: "to", tabs: [moved])
        let stale = PaneLayout.session(one.id).splitting(one.id, with: moved.id, axis: .horizontal)
            .splitting(moved.id, with: two.id, axis: .vertical)
            .splitting(two.id, with: UUID(), axis: .horizontal)
        let store = Store(testing: [from, to], layouts: [
            from.id.uuidString: stale, to.id.uuidString: stale, UUID().uuidString: stale
        ])
        XCTAssertEqual(store.layouts.count, 1)
        XCTAssertEqual(store.layouts[from.id]?.ids, [one.id, two.id])
        XCTAssertNil(store.layout(near: moved.id))
        // Even a stale in-memory layout must never show the other project's session.
        store.layouts[from.id] = stale
        store.selectedTabID = one.id
        XCTAssertEqual(store.splitIDs, [one.id, two.id])
        XCTAssertEqual(store.shownIDs, [one.id, two.id])
    }

    @MainActor
    func testSessionMovedToAnotherProjectLeavesItsPanes() {
        let one = TabItem(name: "one"), two = TabItem(name: "two"), three = TabItem(name: "three")
        let four = TabItem(name: "four"), five = TabItem(name: "five")
        let from = TabGroup(name: "from", tabs: [one, two, three]), to = TabGroup(name: "to", tabs: [four, five])
        for drag in [false, true] {
            let home = HomeState()
            let store = Store(testing: [from, to], home: home)
            store.splitPane(four.id, with: five.id, axis: .horizontal)
            store.splitPane(one.id, with: three.id, axis: .horizontal)
            store.splitPane(one.id, with: two.id, axis: .vertical)
            home.shown = true
            if drag {
                let rows: [SidebarRow] = [.group(from), .tab(one, groupID: from.id), .tab(two, groupID: from.id),
                                          .tab(three, groupID: from.id), .group(to), .tab(four, groupID: to.id),
                                          .tab(five, groupID: to.id)]
                store.moveRows(rows, from: IndexSet(integer: 2), to: rows.count)
            } else {
                store.moveTab(two.id, toGroup: to.id)
            }
            XCTAssertEqual(store.groups[1].tabs.map(\.id), [four.id, five.id, two.id])
            XCTAssertEqual(store.layouts[from.id]?.ids, [one.id, three.id])
            XCTAssertEqual(store.layouts[to.id]?.ids, [four.id, five.id])
            XCTAssertEqual(store.selectedTabID, two.id)
            XCTAssertEqual(store.shownIDs, [two.id])
            XCTAssertTrue(home.shown)
        }
    }

    @MainActor
    func testMovingBackgroundPaneKeepsAnotherProjectsMaximizedPane() {
        let one = TabItem(name: "one"), two = TabItem(name: "two")
        let three = TabItem(name: "three"), four = TabItem(name: "four")
        let from = TabGroup(name: "from", tabs: [one, two]), to = TabGroup(name: "to", tabs: [three, four])
        let store = Store(testing: [from, to])
        store.splitPane(one.id, with: two.id, axis: .horizontal)
        store.splitPane(three.id, with: four.id, axis: .horizontal)
        store.maximize(four.id)
        store.moveTab(two.id, toGroup: to.id)
        XCTAssertNil(store.layouts[from.id])
        XCTAssertEqual(store.selectedTabID, four.id)
        XCTAssertEqual(store.maximizedID, four.id)
        XCTAssertTrue(store.isMaximized)
    }
}
#endif
