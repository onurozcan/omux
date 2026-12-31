import XCTest
@testable import omux
@testable import OmuxCore

final class SessionViewTests: XCTestCase {
    /// "Show agent sessions as Transcript" is about agents. A new shell opened as a message box.
    @MainActor
    func testAShellIsItsTerminalWhenAgentsShowAsTranscripts() {
        let shell = TabItem(name: "Shell", command: ""), agent = TabItem(name: "Agent", command: "claude")
        let custom = TabItem(name: "Tool", command: "aider")
        var project = TabGroup(name: "Studio", tabs: [shell, agent, custom])
        func shown(_ tab: TabItem, _ store: Store, _ setting: String) -> Bool {
            SessionViewMode.showsTranscript(tab.id, store: store, setting: setting)
        }
        let store = Store(testing: [project])
        XCTAssertFalse(shown(shell, store, "transcript"))
        XCTAssertTrue(shown(agent, store, "transcript"))
        XCTAssertTrue(shown(custom, store, "transcript"))
        XCTAssertFalse(shown(agent, store, "terminal"))

        store.composerSessions.insert(shell.id)
        XCTAssertTrue(shown(shell, store, "transcript"), "The composer was opened for it")

        let started = Store(testing: [project])
        started.groups[0].tabs[0].provider = .claude
        XCTAssertTrue(shown(shell, started, "transcript"), "▶ made it an agent session")

        project.sessionView = "transcript"
        let own = Store(testing: [project])
        XCTAssertFalse(shown(shell, own, "terminal"))
        XCTAssertTrue(shown(agent, own, "terminal"))
    }
}
