import XCTest
@testable import omux
@testable import OmuxCore

final class FontSizeTests: XCTestCase {
    func testBiggerKey() {
        XCTAssertTrue(Fonts.isBiggerKey("=", .command))
        XCTAssertTrue(Fonts.isBiggerKey("=", [.command, .shift]))
        XCTAssertFalse(Fonts.isBiggerKey("=", []))
        XCTAssertFalse(Fonts.isBiggerKey("=", [.command, .option]))
        XCTAssertFalse(Fonts.isBiggerKey("-", .command))
    }

    func testSizeStaysInRange() {
        let stored = UserDefaults.standard.object(forKey: Prefs.fontSize)
        defer { UserDefaults.standard.set(stored, forKey: Prefs.fontSize) }
        Fonts.adjustSize(by: nil)
        XCTAssertEqual(Fonts.size, Fonts.defaultSize)
        Fonts.adjustSize(by: 100)
        XCTAssertEqual(Fonts.size, Fonts.sizes.upperBound)
        Fonts.adjustSize(by: -100)
        XCTAssertEqual(Fonts.size, Fonts.sizes.lowerBound)
    }

    /// ⌘+ in a chat made the hidden terminal's text bigger and changed nothing in sight.
    @MainActor func testBiggerChangesTheTextOnShow() {
        let d = UserDefaults.standard, stored = [Prefs.fontSize, Prefs.transcriptSize].map { ($0, d.object(forKey: $0)) }
        defer { for (key, value) in stored { d.set(value, forKey: key) } }
        for (key, _) in stored { d.removeObject(forKey: key) }
        let agent = TabItem(name: "Agent", command: "claude"), shell = TabItem(name: "Shell", command: "")
        var project = TabGroup(name: "p", tabs: [agent, shell])
        project.sessionView = "transcript"
        let store = Store(testing: [project])

        store.selectedTabID = agent.id
        Fonts.adjustShown(by: 1, store: store)
        XCTAssertEqual(d.double(forKey: Prefs.transcriptSize), 13)
        XCTAssertEqual(Fonts.size, Fonts.defaultSize, "The terminal behind the chat keeps its size")
        Fonts.adjustShown(by: 100, store: store)
        XCTAssertEqual(d.double(forKey: Prefs.transcriptSize), Appearance.transcriptSizes.upperBound)
        Fonts.adjustShown(by: nil, store: store)
        XCTAssertEqual(d.double(forKey: Prefs.transcriptSize), 12)

        store.selectedTabID = shell.id
        Fonts.adjustShown(by: 1, store: store)
        XCTAssertEqual(Fonts.size, Fonts.defaultSize + 1)
        XCTAssertEqual(d.double(forKey: Prefs.transcriptSize), 12)
    }
}
