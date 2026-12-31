import XCTest
@testable import omux

@MainActor
final class CloseQuestionTests: XCTestCase {
    private func store() -> Store {
        Store(testing: [TabGroup(name: "p", tabs: [TabItem(name: "one"), TabItem(name: "two")])])
    }

    func testClosingWaitsForTheAnswerOnTheRow() {
        let store = store(), one = store.groups[0].tabs[0].id
        store.askToClose(one, onRow: true)
        XCTAssertEqual(store.closingID, one)
        XCTAssertNotNil(store.tab(one), "nothing closes before the answer")

        store.closeTab(one)
        XCTAssertNil(store.tab(one))
        XCTAssertNil(store.closingID)
    }

    func testAClosedSessionTakesItsHookLinkWithIt() {
        let store = store(), one = store.groups[0].tabs[0].id
        _ = ClaudeHooks.shared.link(one)
        store.closeTab(one)
        XCTAssertNil(ClaudeHooks.shared.existing(one))
    }

    func testAskingAgainCloses() {
        let store = store(), one = store.groups[0].tabs[0].id, two = store.groups[0].tabs[1].id
        store.askToClose(one, onRow: true)
        store.askToClose(two, onRow: true)
        XCTAssertEqual(store.closingID, two, "the question moves; the first session stays")
        XCTAssertNotNil(store.tab(one))
        store.askToClose(two, onRow: true)
        XCTAssertNil(store.tab(two))
    }

    /// Stays open until what waits for the main queue has run, as it does for the user's answer.
    private final class OpenQuestion: NSAlert {
        var queue = false, task = false
        override func runModal() -> NSApplication.ModalResponse {
            DispatchQueue.main.async { self.queue = true }
            Task { @MainActor in self.task = true }
            let end = Date().addingTimeInterval(2)
            while !(queue && task), Date() < end { RunLoop.main.run(mode: .default, before: Date().addingTimeInterval(0.02)) }
            return .alertSecondButtonReturn
        }
    }

    func testEverythingGoesOnBehindAQuestionAskedInATask() async {
        let question = OpenQuestion()
        let answer = await question.answer()
        XCTAssertEqual(answer, .alertSecondButtonReturn)
        XCTAssertTrue(question.queue, "statuses and hooks come in on the main queue")
        XCTAssertTrue(question.task)
    }

    /// A window that is never shown, and counts how often it was asked to close.
    private final class FrontWindow: NSWindow {
        var attached: NSWindow?
        var closed = 0
        override var attachedSheet: NSWindow? { attached }
        override func performClose(_ sender: Any?) { closed += 1 }
    }

    private func window(_ identifier: String?) -> FrontWindow {
        let window = FrontWindow(contentRect: .zero, styleMask: .borderless, backing: .buffered, defer: true)
        window.isReleasedWhenClosed = false
        window.identifier = identifier.map { NSUserInterfaceItemIdentifier($0) }
        return window
    }

    func testCommandWClosesASessionOnlyInTheWindowWithTheSessions() {
        var sessions = 0
        AppDelegate.closeFront(window("main-AppWindow-1")) { sessions += 1 }
        XCTAssertEqual(sessions, 1)

        let settings = window("com_apple_SwiftUI_Settings_window"), popover = window(nil)
        AppDelegate.closeFront(settings) { sessions += 1 }
        AppDelegate.closeFront(popover) { sessions += 1 }
        XCTAssertEqual(settings.closed, 1)
        XCTAssertEqual(popover.closed, 1)

        let main = window("main")
        main.attached = window(nil)
        AppDelegate.closeFront(main) { sessions += 1 }
        AppDelegate.closeFront(main.attached) { sessions += 1 }
        AppDelegate.closeFront(nil) { sessions += 1 }
        XCTAssertEqual(sessions, 1, "nothing behind Settings, a popover or a sheet is closed")
    }

    func testARowThatIsNotOnScreenIsNotAsked() {
        let row = NSView(frame: NSRect(x: 0, y: 0, width: 200, height: 24)), id = UUID()
        SessionRows.mark(row, id)
        XCTAssertFalse(SessionRows.isVisible(id), "in no window")
        XCTAssertFalse(SessionRows.isVisible(UUID()))
    }

    func testGoingToAnotherSessionDropsTheQuestion() {
        let store = store(), one = store.groups[0].tabs[0].id, two = store.groups[0].tabs[1].id
        store.selectedTabID = one
        store.askToClose(one, onRow: true)
        store.selectedTabID = one
        XCTAssertEqual(store.closingID, one, "clicking the row itself keeps it")
        store.selectedTabID = two
        XCTAssertNil(store.closingID)
    }

    func testTheWarningNamesWhatWouldStop() {
        var live = TabRuntime()
        XCTAssertNil(Store.closeWarning(live, provider: .shell))
        live.busy = true
        XCTAssertEqual(Store.closeWarning(live, provider: .shell), "A program is still running")
        XCTAssertNil(Store.closeWarning(live, provider: .claude), "an agent waiting for its next message is not at work")
        live.statusState = .working
        XCTAssertEqual(Store.closeWarning(live, provider: .claude), "\(SessionProvider.claude.label) is still working")
        live.exited = true
        XCTAssertNil(Store.closeWarning(live, provider: .claude))
    }

    func testRestartAndKillAskOnlyWhileSomethingWouldStop() {
        let store = store(), one = store.groups[0].tabs[0].id
        var asked: [String] = []
        func confirms(_ answer: NSApplication.ModalResponse) -> Bool {
            store.confirmsStop(one, "Restart") { asked.append($0.messageText + " " + $0.informativeText); return answer }
        }
        store.update(one) { $0.provider = .claude; $0.statusState = .done }
        XCTAssertTrue(confirms(.alertSecondButtonReturn))
        store.update(one) { $0.statusState = .blocked }
        XCTAssertTrue(confirms(.alertSecondButtonReturn), "a question before the first turn")
        XCTAssertEqual(asked, [], "nothing would be lost, so nothing is asked")

        store.update(one) { $0.statusState = .working }
        XCTAssertFalse(confirms(.alertSecondButtonReturn))
        XCTAssertTrue(confirms(.alertFirstButtonReturn))
        store.update(one) { $0.statusState = .blocked }
        XCTAssertFalse(confirms(.alertSecondButtonReturn))
        store.update(one) { $0.provider = .shell; $0.statusState = nil; $0.busy = true }
        XCTAssertFalse(confirms(.alertSecondButtonReturn))
        let claude = SessionProvider.claude.label
        XCTAssertEqual(asked, [
            "Restart “one”? \(claude) is still working. This stops it.",
            "Restart “one”? \(claude) is still working. This stops it.",
            "Restart “one”? \(claude) is waiting for your answer. This stops it.",
            "Restart “one”? A program is still running. This stops it.",
        ])

        store.update(one) { $0.exited = true }
        XCTAssertTrue(confirms(.alertSecondButtonReturn), "an ended session is started again right away")
    }

    func testRestartAsksAboutACommandOfOnesOwnAndNotWhereTheSessionGoesOn() {
        func question(_ command: String, on host: String? = nil, _ state: (inout TabRuntime) -> Void) -> String? {
            let tab = TabItem(name: "one", command: command)
            var group = TabGroup(name: "p", tabs: [tab]), live = TabRuntime(), text: String?
            group.host = host
            state(&live)
            _ = Store(testing: [group], runtime: [tab.id: live]).confirmsStop(tab.id, "Restart") { text = $0.informativeText; return .alertSecondButtonReturn }
            return text
        }
        XCTAssertEqual(question("npm run dev") { $0.busy = true }, "A program is still running. This stops it.")
        XCTAssertNil(question("npm run dev") { _ in }, "it has ended, its shell is free")
        XCTAssertNil(question("claude", on: "devbox") { $0.statusState = .working }, "it goes on there and is joined again")
        XCTAssertEqual(question("codex", on: "devbox") { $0.statusState = .working }, "Codex is still working. This stops it.",
                       "its server there stops with the connection")
    }

    func testClosingIdleShellsClosesThemAll() {
        let store = store()
        store.closingID = store.groups[0].id
        store.closeIdleShells(store.groups[0].tabs)
        XCTAssertTrue(store.groups[0].tabs.isEmpty)
        XCTAssertNil(store.closingID)
    }
}
