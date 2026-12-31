import SwiftUI
import XCTest
@testable import omux

#if DEBUG
/// The session list: names, order and drags, and what the tabs and the shortcuts take from it.
@MainActor
final class SessionListTests: XCTestCase {
    /// Closing a session starts the agents' monitor, and that opens the shared store ten seconds later.
    /// In a long run it would be the user's own workspace.
    override nonisolated class func setUp() {
        setenv("OMUX_WORKSPACE_DIRECTORY", FileManager.default.temporaryDirectory.appendingPathComponent("omux-tests").path, 0)
    }

    /// Shows a view in a window past the edge of every screen: laid out and "visible", but seen by nobody.
    private func window(_ view: some View, store: Store, height: CGFloat = 600) -> NSWindow {
        let window = NSWindow(contentRect: NSRect(x: -20_000, y: -20_000, width: 300, height: height),
                              styleMask: .borderless, backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = NSHostingView(rootView: view.environmentObject(store))
        window.orderBack(nil)
        settle()
        return window
    }

    private func settle(_ time: TimeInterval = 0.1) { RunLoop.main.run(until: Date().addingTimeInterval(time)) }

    // MARK: - Names

    func testRenameOpensTheSheetWhenTheRowCannotBeSeen() {
        let session = TabItem(name: "one"), project = TabGroup(name: "p", tabs: [session])
        let store = Store(testing: [project]), sheets = Sheets.shared
        defer { sheets.editingTabID = nil; sheets.editingGroupID = nil }

        store.startRenaming(session.id)
        XCTAssertEqual(sheets.editingTabID, session.id)
        XCTAssertNil(sheets.editingGroupID)
        store.startRenaming(project.id)
        XCTAssertEqual(sheets.editingGroupID, project.id)
        XCTAssertNil(store.renamingID, "a field nobody sees would take the keyboard later")
    }

    func testRenameStaysOnTheRowThatCanBeSeenAndHasTheKeyboard() {
        let session = TabItem(name: "one"), project = TabGroup(name: "p", tabs: [session])
        let rows = [(AnyView(GroupHeader(group: project)), project.id, "p"), (AnyView(WorkspaceNavigation(group: project)), project.id, "p"),
                    (AnyView(SessionRow(tab: session, groupID: project.id)), session.id, "one")]
        for (row, id, name) in rows {
            let store = Store(testing: [project]), window = window(row.frame(width: 300), store: store)
            defer { window.close() }
            store.startRenaming(id)
            XCTAssertEqual(store.renamingID, id)
            XCTAssertNil(Sheets.shared.editingGroupID)
            XCTAssertNil(Sheets.shared.editingTabID)
            var typing: String? { ((window.firstResponder as? NSTextView)?.delegate as? NSTextField)?.stringValue }
            for _ in 0..<20 where typing == nil { settle() }
            XCTAssertEqual(typing, name)
            XCTAssertEqual(store.renamingID, id, "and it stays open")
        }
    }

    func testAFieldThatGoesAwayKeepsTheNameAndDoesNotComeBack() {
        let one = TabItem(name: "one"), two = TabItem(name: "two")
        let store = Store(testing: [TabGroup(name: "p", tabs: [one, two])])
        struct Rows: View {
            @EnvironmentObject var store: Store
            var body: some View {
                VStack { ForEach(store.groups[0].tabs) { if store.renamingID == $0.id { RenameField(id: $0.id, initial: $0.name + " more") } } }
            }
        }
        let window = window(Rows(), store: store)
        defer { window.close() }
        store.renamingID = one.id
        settle()
        store.renamingID = two.id
        settle()
        XCTAssertEqual(store.tab(one.id)?.name, "one more", "what was typed is kept")
        XCTAssertEqual(store.renamingID, two.id, "the field opened after it stays")
        window.contentView = nil
        settle()
        XCTAssertNil(store.renamingID)
        XCTAssertEqual(store.tab(two.id)?.name, "two more")
    }

    func testTheFieldAboveTheListNamesTheProjectItWasOpenedFor() {
        let a = TabGroup(name: "a", tabs: [TabItem(name: "one")]), b = TabGroup(name: "b", tabs: [TabItem(name: "two")])
        let store = Store(testing: [a, b])
        struct Header: View {
            @EnvironmentObject var store: Store
            var body: some View { VStack { WorkspaceNavigation(group: store.selectedGroup) } }
        }
        store.selectedTabID = a.tabs[0].id
        let window = window(Header(), store: store)
        defer { window.close() }
        store.renamingID = a.id
        settle()
        // Both at once, so the second field opens where the first one was.
        store.selectedTabID = b.tabs[0].id
        store.renamingID = b.id
        settle()
        XCTAssertEqual(store.renamingID, b.id)
        window.contentView = nil
        settle()
        XCTAssertEqual(store.groups.map(\.name), ["a", "b"])
    }

    // MARK: - Order

    /// A setting for this process alone: the other tests run beside it and share the saved ones.
    private func set(_ key: String, _ value: String?) {
        let defaults = UserDefaults.standard, domain = UserDefaults.argumentDomain
        var own = defaults.volatileDomain(forName: domain)
        own[key] = value
        defaults.removeVolatileDomain(forName: domain)
        defaults.setVolatileDomain(own, forName: domain)
    }

    func testTheListHasPinnedSessionsFirstAndArchivedOnesOnlyWhileOpen() {
        let tabs = ["a", "b", "c", "d"].map { TabItem(name: $0) }
        var layout = WorkspaceLayout()
        layout.togglePin(tabs[2].id)
        layout.toggleArchive(tabs[0].id)
        XCTAssertEqual(layout.listed(tabs, selected: nil).map(\.name), ["c", "b", "d"])
        XCTAssertEqual(layout.listed(tabs, selected: tabs[0].id).map(\.name), ["c", "b", "d", "a"])
    }

    func testShortcutsAndClosingFollowTheList() {
        let tabs = ["a", "b", "c", "d"].map { TabItem(name: $0) }, other = TabItem(name: "other")
        let settings = WorkspaceSettings.shared, saved = settings.layout
        defer { settings.layout = saved; set(Prefs.sidebarLayout, nil) }
        settings.layout.togglePin(tabs[2].id)
        settings.layout.toggleArchive(tabs[0].id)
        let store = Store(testing: [TabGroup(name: "p", tabs: tabs), TabGroup(name: "q", tabs: [other])])
        var selected: String? { store.selectedTab?.name }

        set(Prefs.sidebarLayout, "rail")
        store.selectedTabID = tabs[1].id
        store.selectIndex(0)
        XCTAssertEqual(selected, "c", "the pinned one is on top")
        store.selectIndex(3)
        XCTAssertEqual(selected, "c", "the archived one has no number")
        XCTAssertEqual((0..<4).compactMap { _ in store.selectRelative(1); return selected }, ["b", "d", "other", "c"])
        store.selectRelative(-1)
        XCTAssertEqual(selected, "other")

        store.selectedTabID = tabs[1].id
        store.closeTab(tabs[1].id)
        XCTAssertEqual(selected, "d", "the one that moves up into its place")
        store.closeTab(tabs[3].id)
        XCTAssertEqual(selected, "c", "the last one listed, not the archived one")

        // Listed all together, sessions stay where they are.
        set(Prefs.sidebarLayout, "list")
        store.selectIndex(0)
        XCTAssertEqual(selected, "a")
    }

    func testNextSessionGoesThroughTheProjectsAsListed() {
        func project(_ name: String, daysAgo: Double, pinned: Bool = false) -> TabGroup {
            var group = TabGroup(name: name, tabs: [TabItem(name: name)])
            group.lastActive = Date().addingTimeInterval(-daysAgo * 86_400)
            group.pinned = pinned
            return group
        }
        let store = Store(testing: [project("old", daysAgo: 20), project("older", daysAgo: 30), project("less old", daysAgo: 10),
                                    project("busy", daysAgo: 0), project("pinned", daysAgo: 40, pinned: true)])
        defer { set(Prefs.sidebarLayout, nil) }
        for (layout, order) in [("rail", ["busy", "old", "older", "less old", "pinned"]), ("list", ["busy", "less old", "old", "older", "pinned"])] {
            set(Prefs.sidebarLayout, layout)
            store.selectedTabID = store.groups[4].tabs[0].id
            XCTAssertEqual(order.compactMap { _ in store.selectRelative(1); return store.selectedTab?.name }, order, layout)
        }
    }

    // MARK: - Drags

    /// The names of a project's sessions in their stored order after a drag of the row at `from`.
    private func dragged(_ tabs: [TabItem], rows: (UUID) -> [SidebarRow], from: Int, to: Int) -> [String] {
        let project = TabGroup(name: "p", tabs: tabs), store = Store(testing: [project])
        store.moveRows([.group(project)] + rows(project.id), from: IndexSet(integer: from), to: to)
        return store.groups[0].tabs.map(\.name)
    }

    func testADragCountsSessionsThatHaveNoRowInTheList() {
        let tabs = ["pinned", "a", "archived", "b", "c"].map { TabItem(name: $0) }
        let listed = [tabs[1], tabs[3], tabs[4]]
        func drag(_ from: Int, _ to: Int) -> [String] {
            dragged(tabs, rows: { id in listed.map { .tab($0, groupID: id) } }, from: from, to: to)
        }
        XCTAssertEqual(drag(1, 4), ["pinned", "archived", "b", "c", "a"], "to the end")
        XCTAssertEqual(drag(1, 3), ["pinned", "archived", "b", "a", "c"], "one down")
        XCTAssertEqual(drag(3, 2), ["pinned", "a", "c", "archived", "b"], "one up")
        XCTAssertEqual(drag(3, 1), ["c", "pinned", "a", "archived", "b"], "to the top")
    }

    func testADragCountsTheShellsOfAStack() {
        // Drawn: the stack where its first shell is, then a and b. Unfolded it lists the last used first.
        let tabs = ["one", "a", "two", "b", "three"].map { TabItem(name: $0) }
        let shells = [tabs[4], tabs[2], tabs[0]]
        func drag(_ from: Int, _ to: Int, expanded: Bool = false) -> [String] {
            dragged(tabs, rows: { id in
                [.shells(groupID: id, tabs: shells, expanded: expanded)] + (expanded ? shells.map { .nested($0, groupID: id) } : [])
                    + [.tab(tabs[1], groupID: id), .tab(tabs[3], groupID: id)]
            }, from: from, to: to)
        }
        XCTAssertEqual(drag(3, 2), ["one", "b", "a", "two", "three"], "right under the folded stack")
        XCTAssertEqual(drag(6, 5, expanded: true), ["one", "b", "a", "two", "three"], "right under its last shell")
        XCTAssertEqual(drag(3, 1), ["b", "one", "a", "two", "three"], "above the stack")
        XCTAssertEqual(drag(2, 5, expanded: true), tabs.map(\.name), "a shell stays in its stack, and the stack in its place")
    }

    func testASessionDroppedAboveAllProjectsGoesIntoTheFirstOneListed() {
        // Stored first but idle, so it is listed last, or not at all while the idle ones are folded.
        let tabs = ["a", "b"].map { TabItem(name: $0) }
        let idle = TabGroup(name: "idle", tabs: [TabItem(name: "old")]), busy = TabGroup(name: "busy", tabs: tabs)
        let store = Store(testing: [idle, busy])
        store.moveRows([.group(busy), .tab(tabs[0], groupID: busy.id), .tab(tabs[1], groupID: busy.id), .projects(groups: [idle], expanded: false)],
                       from: IndexSet(integer: 2), to: 0)
        XCTAssertEqual(store.groups.map { $0.tabs.map(\.name) }, [["old"], ["b", "a"]])
    }

    func testASessionStaysOnItsMachine() {
        let tabs = ["a", "b", "c"].map { TabItem(name: $0) }
        let here = TabGroup(name: "here", tabs: [tabs[0]]), beside = TabGroup(name: "beside", tabs: [tabs[1]])
        var remote = TabGroup(name: "remote", tabs: [tabs[2]])
        remote.host = "box"
        let store = Store(testing: [here, beside, remote])
        func drag(_ from: Int, _ to: Int) -> [[String]] {
            let rows = store.groups.flatMap { group in [SidebarRow.group(group)] + group.tabs.map { .tab($0, groupID: group.id) } }
            store.moveRows(rows, from: IndexSet(integer: from), to: to)
            return store.groups.map { $0.tabs.map(\.name) }
        }
        XCTAssertEqual(drag(1, 5), [["a"], ["b"], ["c"]], "onto the other machine")
        XCTAssertEqual(drag(5, 1), [["a"], ["b"], ["c"]], "and back from it")
        XCTAssertEqual(drag(1, 3), [[], ["a", "b"], ["c"]], "to a project beside it")
    }

    func testADragKeepsWhatChangedInTheSessionMeanwhile() {
        let one = TabItem(name: "one"), two = TabItem(name: "two"), project = TabGroup(name: "p", tabs: [one, two])
        let store = Store(testing: [project])
        store.rename(one.id, to: "renamed")
        store.moveRows([.group(project), .tab(one, groupID: project.id), .tab(two, groupID: project.id)], from: IndexSet(integer: 1), to: 3)
        XCTAssertEqual(store.groups[0].tabs.map(\.name), ["two", "renamed"])
    }

    /// Its folder and its conversation are there.
    func testADragLeavesASessionOnItsMachine() {
        let one = TabItem(name: "one"), here = TabGroup(name: "here", tabs: [one])
        var there = TabGroup(name: "there", tabs: [TabItem(name: "two")])
        for host in ["studio", nil] {
            there.host = host
            let store = Store(testing: [here, there])
            store.moveRows([.group(here), .tab(one, groupID: here.id), .group(there), .tab(there.tabs[0], groupID: there.id)], from: IndexSet(integer: 1), to: 4)
            XCTAssertEqual(store.groups.map { $0.tabs.map(\.name) }, host == nil ? [[], ["two", "one"]] : [["one"], ["two"]])
        }
    }

    func testWhatCanBeDroppedOnAProjectOfTheStrip() {
        func project(_ name: String, daysAgo: Double = 0, host: String? = nil) -> TabGroup {
            var group = TabGroup(name: name, tabs: [TabItem(name: name + " session")])
            group.lastActive = Date().addingTimeInterval(-daysAgo * 86_400)
            group.host = host
            return group
        }
        let a = project("a"), b = project("b"), idle = project("idle", daysAgo: 30), remote = project("remote", host: "box")
        let store = Store(testing: [a, b, idle, remote]), session = a.tabs[0].id
        let settings = WorkspaceSettings.shared, saved = settings.layout
        defer { settings.layout = saved }
        settings.layout.order = []
        func drop(_ text: String, on group: TabGroup) -> (() -> Void)? { store.stripDrop(text, on: group.id) }
        func dragged(_ group: TabGroup) -> String { Store.projectDrag + group.id.uuidString }

        XCTAssertNil(drop(session.uuidString, on: a), "its own project")
        XCTAssertNil(drop(session.uuidString, on: remote), "its folder isn't on that machine")
        XCTAssertNil(drop(UUID().uuidString, on: b))
        XCTAssertNil(drop("some text", on: b))
        XCTAssertNil(drop(dragged(a), on: a))
        XCTAssertNil(drop(dragged(a), on: idle), "what a project is doing decides its part")
        XCTAssertEqual(store.groups, [a, b, idle, remote], "asking moves nothing")

        drop(session.uuidString, on: b)?()
        XCTAssertEqual(store.group(containing: session)?.name, "b")
        drop(dragged(b), on: a)?()
        XCTAssertEqual(store.stripProjects.busy.map(\.name), ["b", "a", "remote"])
    }

    // MARK: - Panes

    func testNoShellIsMadeWhenThePanesAreFull() {
        let tabs = (1...7).map { TabItem(name: "\($0)") }, project = TabGroup(name: "p", tabs: tabs)
        func panes(_ count: Int) -> PaneLayout {
            tabs[1..<count].reduce(PaneLayout.session(tabs[0].id)) { $0.splitting(tabs[0].id, with: $1.id, axis: .horizontal) }
        }
        defer { Notices.shared.list.forEach(Notices.shared.dismiss) }
        // The last one isn't among the panes: it would join them before its shell does.
        for (count, session) in [(PaneLayout.maxPanes, tabs[0]), (PaneLayout.maxPanes - 1, tabs[6])] {
            let store = Store(testing: [project], layouts: [project.id.uuidString: panes(count)])
            store.selectedTabID = session.id
            store.splitWithShell(session.id, axis: .vertical)
            XCTAssertEqual(store.groups[0].tabs.map(\.id), tabs.map(\.id), "\(count) panes")
            XCTAssertEqual(store.layout(near: session.id)?.ids.count, count)
            XCTAssertEqual(Notices.shared.list.last?.detail, "Close a pane first.")
        }
    }
}
#endif
