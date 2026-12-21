import XCTest
@testable import omux

final class ClaudePermissionMenuTests: XCTestCase {
    private let menu = [
        "Do you want to proceed?", "❯ 1. Yes",
        "  2. Yes, allow all edits during this session",
        "  3. Yes, and don’t ask again for", "     swift test in this project",
        "  4. No", "Esc to cancel · Tab to amend"
    ]

    func testKeepsAllScopesAndRevalidatesTheEntireMenu() {
        let choices = ClaudePermissionMenu.additional(menu)
        XCTAssertEqual(choices.map(\.title), [
            "Yes, allow all edits during this session",
            "Yes, and don’t ask again for swift test in this project"
        ])
        XCTAssertEqual(choices.compactMap { ClaudePermissionMenu.keys(for: $0.id, in: menu) }, ["2", "3"])
        var changed = menu
        changed[4] = "     swift build in this project"
        for choice in choices {
            XCTAssertNil(ClaudePermissionMenu.keys(for: choice.id, in: changed))
            XCTAssertNil(ClaudePermissionMenu.keys(for: choice.id, in: menu + ["❯ 1. Yes", "  2. No"]))
        }
        XCTAssertNil(ClaudePermissionMenu.keys(for: "2", in: menu))
    }

    func testOnceOnlyAppliesToCurrentDialog() {
        XCTAssertEqual(ClaudePermissionMenu.once(menu), "1")
        XCTAssertEqual(ClaudePermissionMenu.once(["❯ 1. Yes", "2. No"]), "1")
        XCTAssertNil(ClaudePermissionMenu.once(["1. Yes", "2. No", "❯ New prompt"]))
        XCTAssertNil(ClaudePermissionMenu.once(["❯ Yes", "No", "New prompt"]))
        XCTAssertNil(ClaudePermissionMenu.once(["❯ 1. Yes", " 2. No", "❯ 1. Always allow", "2. No"]))
    }

    func testHighlightedTwoRowPrompt() {
        let choice = "Yes, allow all edits during this session"
        XCTAssertEqual(ClaudePermissionMenu.additional(["1. Yes", " ❯ 2. " + choice]).map(\.title), [choice])
        XCTAssertEqual(ClaudePermissionMenu.additional(["│ 1. Allow once │", "│ ❯ 2. Always allow │", "│ 3. Deny │"]).map(\.title), ["Always allow"])
    }

    func testRejectsUnrelatedListsRefusalsAndIncompleteScreens() {
        for lines in [
            ["1. Yes", "2. Always allow", "3. No"],
            ["❯ 1. Yes", "2. No, don’t ask again"],
            ["❯ 1. Yes", "2. Yes, keep planning", "3. No"],
            ["❯ 1. Yes", "3. Always allow", "4. No"],
            ["❯ 1. Yes", "❯ 2. Always allow", "3. No"],
            ["❯ 1. Yes", "2. Yes, allow all edits…", "3. No"],
            ["❯ 1. Other", "2. Yes, allow all edits", "3. No"],
            ["❯ 1. Yes", "2. Yes, allow all edits"],
            menu + ["❯ New prompt"],
            menu + ["  1. Yes", "  2. No"]
        ] {
            XCTAssertTrue(ClaudePermissionMenu.additional(lines).isEmpty, "\(lines)")
        }
    }
}
