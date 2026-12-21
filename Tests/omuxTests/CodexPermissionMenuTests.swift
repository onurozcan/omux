import XCTest
@testable import omux

final class CodexPermissionMenuTests: XCTestCase {
    private let command = [
        "  Would you like to run the following command?", "", "  Thread: Agent", "  $ swift test", "",
        "  1. Yes, proceed (y)", "› 2. Yes, and don't ask again for commands that start with",
        "     `swift test` (p)", "  3. No, continue without running it (d)",
        "  4. No, and tell Codex what to do differently (esc)", "", "  Press enter to confirm or esc to cancel or o to open thread"
    ]
    private let footer = "Press enter to confirm or esc to cancel"

    func testWrappedRuleUsesPrintedKeysAndIncludesRequestContext() throws {
        let menu = try XCTUnwrap(CodexPermissionMenu(lines: command))
        XCTAssertEqual(menu.options.map(\.keys), ["y", "p", "d", "\u{1b}"])
        XCTAssertEqual(menu.options[1].title, "Yes, and don't ask again for commands that start with `swift test`")
        XCTAssertTrue(menu.detail.contains("Thread: Agent\n$ swift test"))
        var changed = command
        changed[3] = "  $ swift test --skip-build"
        XCTAssertTrue(CodexPermissionMenu(lines: changed) != menu)
    }

    func testTurnSessionAndNetworkDecisionsRemainDistinct() {
        let permissions = [
            "Would you like to grant these permissions?", "Permission rule: read `/tmp/docs`",
            "› 1. Yes, grant these permissions for this turn (y)",
            "  2. Yes, grant for this turn with strict auto review (r)",
            "  3. Yes, grant these permissions for this session (a)",
            "  4. No, continue without permissions (d)", footer
        ]
        XCTAssertEqual(CodexPermissionMenu(lines: permissions)?.options.map(\.keys), ["y", "r", "a", "d"])
        let network = [
            "Do you want to approve network access to \"example.org\"?",
            "› 1. Yes, just this once (y)", "  2. Yes, and allow this host for this conversation (a)",
            "  3. Yes, and allow this host in the future (p)", "  4. No, and tell Codex what to do differently (esc)", footer
        ]
        XCTAssertEqual(CodexPermissionMenu(lines: network)?.options.map(\.keys), ["y", "a", "p", "\u{1b}"])
    }

    func testSingleFieldToolApprovalUsesOnlyItsPrintedNumbers() throws {
        let form = [
            "Field 1/1", "Allow calendar access?",
            "› 1. Allow           Run the tool and continue",
            "  2. Allow for this session  Run the tool and remember this choice for this session",
            "  3. Always allow    Run the tool and remember this choice for future tool calls",
            "  4. Cancel          Cancel this tool call", "", "  enter to submit | esc to cancel"
        ]
        let menu = try XCTUnwrap(CodexPermissionMenu(lines: form))
        XCTAssertEqual(menu.options.map(\.title), ["Allow", "Allow for this session", "Always allow", "Cancel"])
        XCTAssertEqual(menu.options.map(\.keys), ["1", "2", "3", "4"])
        XCTAssertNil(CodexPermissionMenu(lines: ["Field 1/2"] + form.dropFirst()))
        XCTAssertNil(CodexPermissionMenu(lines: form.map { $0.replacingOccurrences(of: "Run the tool", with: "Unknown") }))
    }

    func testIncompleteStaleAndAmbiguousMenusAreRejected() {
        for (i, replacement) in [
            (0, "Would you like to answer a question?"), (3, "Reason: just run this"), (4, "[… 14 lines] ctrl+g view all"),
            (4, "  1. Yes, proceed (y)"), (5, "  1. Yes, proceed (a)"), (5, "› 1. Yes, proceed (y)"), (5, "  1. Yes, proceed"),
            (6, "  2. Yes, and don't ask again for commands that start with"), (7, "     `swift test…` (p)"),
            (8, "  4. No, continue without running it (d)"), (8, "  3. Yes, proceed (y)"),
            (9, "  4. Something else (esc)"), (11, "")
        ] {
            var invalid = command
            invalid[i] = replacement
            XCTAssertNil(CodexPermissionMenu(lines: invalid), replacement)
        }
        XCTAssertNil(CodexPermissionMenu(lines: command + ["› New prompt"]))
    }
}
