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

    /// As Claude Code 2.1.358 draws it: the keys changed places, and Allow went missing.
    func testKeysUnderTheChoicesComeInAnyOrder() {
        let prompt = [
            " Bash command", " Clear the test folder", "╌╌╌╌╌╌╌╌", " rm -f drive/*", "╌╌╌╌╌╌╌╌",
            " │ *, ? and square brackets count as wildcards, so what this may change or delete can't be checked. A path without them can be.",
            "", " Do you want to proceed?", " ❯ 1. Yes",
            "   2. Yes, and always allow access to /tmp/project/drive from this project",
            "   3. Yes, and switch to auto mode · auto mode handles these prompts for you", "   4. No", "",
        ]
        for keys in [" tab to amend · esc to cancel", " Esc to cancel · Tab to amend", " esc to cancel · tab to amend · ctrl+e to explain", " esc to cancel"] {
            XCTAssertEqual(ClaudePermissionMenu.once(prompt + [keys]), "1", keys)
            XCTAssertEqual(ClaudePermissionMenu.additional(prompt + [keys]).map(\.title),
                           ["Yes, and always allow access to /tmp/project/drive from this project"], keys)
        }
        for other in [" tab to amend · anything else", " some other line", " ❯ esc to cancel"] {
            XCTAssertNil(ClaudePermissionMenu.once(prompt + [other]), other)
        }
        XCTAssertNil(ClaudePermissionMenu.once(prompt + [" tab to amend · esc to cancel", " ❯ New prompt"]))
    }

    /// Auto mode asks with "No" first, without numbers; "y" does nothing there.
    func testAnUnnumberedChoiceIsMovedToAndTaken() {
        let prompt = [" Bash command", " curl -s http://127.0.0.1:9/", "╌╌╌╌╌╌╌╌",
                      " Auto mode can't check actions in this session, so this one needs your approval", "", " Do you want to proceed?"]
        let keys = ["", " tab to amend · esc to cancel"]
        XCTAssertEqual(ClaudePermissionMenu.once(prompt + [" ❯ No", "   Yes"] + keys), "\u{1b}[B\r")
        XCTAssertEqual(ClaudePermissionMenu.once(prompt + ["   No", " ❯ Yes"] + keys), "\r")
        XCTAssertEqual(ClaudePermissionMenu.once(prompt + ["   Yes", " ❯ No"] + keys), "\u{1b}[A\r")
        XCTAssertEqual(ClaudePermissionMenu.once(prompt + [" ❯ Yes", "   No"] + keys), "\r")
        XCTAssertTrue(ClaudePermissionMenu.additional(prompt + [" ❯ No", "   Yes"] + keys).isEmpty)
        for rows in [["   No", "   Yes"], [" ❯ No", " ❯ Yes"], [" ❯ Yes", "   Yes"], [" ❯ No", "   Yes, and don't ask again"], [" ❯ No", "   Yes", "   Always allow"], [" ❯ No"]] {
            XCTAssertNil(ClaudePermissionMenu.once(prompt + rows + keys), "\(rows)")
        }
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

    func testFindsTheMCPDialogInOldAndNewWording() {
        let list = ["  MCP servers", "  1 server", "", "  ❯ ✘ demo", "", "  enter to view · esc to close"]
        let server = ["  demo", "  MCP server", "  Status:  ✘ failed", "  ❯ Authenticate", "    Back", "", "  ↑/↓ to navigate · enter to select · esc to go back"]
        XCTAssertTrue(ClaudeMCPDialog.listsServers(list))
        XCTAssertTrue(ClaudeMCPDialog.listsServers(["│ Manage MCP servers │", "│ ❯ demo │"]))
        XCTAssertTrue(ClaudeMCPDialog.showsServer(server))
        XCTAssertTrue(ClaudeMCPDialog.showsServer(["❯ 1. Authenticate", "Esc to back"]))
        XCTAssertFalse(ClaudeMCPDialog.showsServer(list))
        XCTAssertFalse(ClaudeMCPDialog.listsServers(server))
        for other in [["✻ Working… (esc to interrupt)"], menu, ["2 MCP servers need authentication · /mcp"]] {
            XCTAssertFalse(ClaudeMCPDialog.listsServers(other) || ClaudeMCPDialog.showsServer(other), "\(other)")
        }
    }
}
