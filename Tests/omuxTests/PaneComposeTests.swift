import XCTest
@testable import omux

/// The box under the panes.
@MainActor
final class PaneComposeTests: XCTestCase {
    func testAPaneBuiltAnewKeepsWritingToItsConversation() {
        let compose = PaneCompose(), id = UUID(), before = UUID(), after = UUID()
        func show(_ owner: UUID) {
            compose.set(.init(owner: owner, provider: .claude,
                              model: SessionTranscript(tabID: id, provider: .claude, claudeFile: { nil }, codexThread: { nil }),
                              notice: .constant(nil), send: { _, _, _ in true }, queue: { _, _ in true }), for: id)
        }
        show(before)
        // Its neighbour was split or closed: the next view is there before the old one goes.
        show(after)
        compose.remove(id, by: before)
        XCTAssertEqual(compose.routes[id]?.owner, after)
        compose.remove(id, by: after)
        XCTAssertNil(compose.routes[id])
    }

    func testTheBoxSaysWhyALineCannotGo() {
        let tab = TabItem(name: "shell"), store = Store(testing: [TabGroup(name: "p", tabs: [tab])])
        XCTAssertEqual(store.typingObstacle(tab.id), "This session has ended")
        store.terminals[tab.id] = TermView(tabID: tab.id)
        store.update(tab.id) { $0.provider = .shell; $0.busy = true }
        XCTAssertNil(store.typingObstacle(tab.id))
        store.update(tab.id) { $0.provider = .claude; $0.statusState = .blocked }
        XCTAssertEqual(store.typingObstacle(tab.id), "Answer the open question first")
        store.update(tab.id) { $0.exited = true }
        XCTAssertEqual(store.typingObstacle(tab.id), "This session has ended")
    }

    /// Also while it waits for an answer, which only the buttons of the request would end.
    func testStopWorksWhereverThereIsATurn() {
        let tab = TabItem(name: "claude"), store = Store(testing: [TabGroup(name: "p", tabs: [tab])]), view = TermView(tabID: tab.id)
        store.terminals[tab.id] = view
        for (state, stops) in [(.working, true), (.blocked, true), (.idle, false), (.done, false)] as [(TabRuntime.StatusState, Bool)] {
            store.update(tab.id) { $0.provider = .claude; $0.statusState = state; $0.statusKind = nil }
            let before = view.interruptGeneration
            store.interruptTurn(tab.id)
            XCTAssertEqual(view.interruptGeneration != before, stops, "\(state)")
            XCTAssertEqual(store.runtime[tab.id]?.statusKind, state == .working ? "interrupting" : nil, "a request is not the reply that was stopped")
        }
    }
}
