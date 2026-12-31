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
        for keys in [" tab to amend · esc to cancel", " Esc to cancel · Tab to amend", " esc to cancel · tab to amend · ctrl+e to explain", " esc to cancel",
                     // Under what a background agent asks.
                     " tab to amend · ctrl+x ctrl+k twice to stop background agents · esc to cancel"] {
            XCTAssertEqual(ClaudePermissionMenu.once(prompt + [keys]), "1", keys)
            XCTAssertEqual(ClaudePermissionMenu.additional(prompt + [keys]).map(\.title),
                           ["Yes, and always allow access to /tmp/project/drive from this project"], keys)
        }
        for other in [" tab to amend · anything else", " some other line", " ❯ esc to cancel"] {
            XCTAssertNil(ClaudePermissionMenu.once(prompt + [other]), other)
        }
        XCTAssertNil(ClaudePermissionMenu.once(prompt + [" tab to amend · esc to cancel", " ❯ New prompt"]))
    }

    /// A command taller than the terminal, as Claude Code 2.1.358 drew it at 80 columns.
    private func tall(left: String = "1:52", more: String = " ↑ 22 more lines", file: String = "a.png") -> [String] {
        [" │  $D/$l-reel.mp4 2>&1 | tail -1; done", " │ ffmpeg -v error -y -i $S/\(file) $S/all.png", String(repeating: "╌", count: 80),
         " │ Dangerous rm operation on possibly-empty variable path: $D/$l.png in `rm -f", " │ $D/$l.png` (use a literal path)",
         " ⚠ Claude Code will automatically block this request in \(left), to avoid holding", " up an unattended session", "", "",
         " Do you want to proceed?", " ❯ 1. Yes", "   2. No", more, " tab to amend · esc to cancel"]
    }

    func testARequestTallerThanTheScreenKeepsAllow() {
        XCTAssertEqual(ClaudePermissionMenu.once(tall()), "1")
        XCTAssertEqual(ClaudePermissionMenu.once(tall(more: " ↑ 1 more line")), "1")
        XCTAssertNil(ClaudePermissionMenu.once(tall(more: " ↓ 2 more lines")), "Choices may be hidden")
        XCTAssertNil(ClaudePermissionMenu.once(tall(more: " ↑ some more lines")))
        let rules = [" Do you want to proceed?", " ❯ 1. Yes", "   2. Yes, and don't ask again for mkdir -p out/part0, touch",
                     "      out/part0/file-0.txt commands in", "      /tmp/project",
                     "   3. Yes, and switch to auto mode · auto mode handles these prompts", "      for you", "   4. No",
                     " ↑ 42 more lines", " tab to amend · esc to cancel"]
        XCTAssertEqual(ClaudePermissionMenu.once(rules), "1")
        XCTAssertEqual(ClaudePermissionMenu.additional(rules).map(\.title),
                       ["Yes, and don't ask again for mkdir -p out/part0, touch out/part0/file-0.txt commands in /tmp/project"])
    }

    /// The time left changes every second. A click in between is still for the same request.
    func testACountdownIsNotANewRequest() {
        var snapshot = PermissionSnapshot(terminal: ObjectIdentifier(self), generation: 1, stamp: nil)
        XCTAssertTrue(snapshot.isCurrent(generation: 1, lines: []))
        XCTAssertFalse(snapshot.isCurrent(generation: 2, lines: tall()), "Nothing to compare with")
        snapshot.prompt = ClaudePermissionMenu.prompt(tall())
        XCTAssertTrue(snapshot.isCurrent(generation: 2, lines: tall(left: "1:51")))
        XCTAssertTrue(snapshot.isCurrent(generation: 2, lines: tall(left: "0:09")))
        XCTAssertFalse(snapshot.isCurrent(generation: 2, lines: tall(file: "b.png")), "Another command")
        XCTAssertFalse(snapshot.isCurrent(generation: 2, lines: tall(more: " ↑ 23 more lines")))
        XCTAssertFalse(snapshot.isCurrent(generation: 2, lines: ["❯ Try something"]), "Answered")

        // The conversation above may blink; the request below the line may not change.
        let line = String(repeating: "─", count: 80)
        snapshot.prompt = ClaudePermissionMenu.prompt(["⏺ Making a folder", line] + tall())
        XCTAssertTrue(snapshot.isCurrent(generation: 2, lines: ["  Making a folder", line] + tall()))
        XCTAssertFalse(snapshot.isCurrent(generation: 2, lines: ["⏺ Making a folder", line, " Other"] + tall()))
    }

    func testAGenericRequestSaysWhatItAsks() {
        let reason = "Dangerous rm operation on possibly-empty variable path: $D/$l.png in `rm -f $D/$l.png` (use a literal path)"
        XCTAssertEqual(ClaudePermissionMenu.request(tall()),
                       reason + "\n…\n$D/$l-reel.mp4 2>&1 | tail -1; done\nffmpeg -v error -y -i $S/a.png $S/all.png")
        let rule = String(repeating: "╌", count: 80)
        let short = [" Bash command", " Create a folder", rule, " mkdir -p out && touch out/a.txt", rule,
                     " Do you want to proceed?", " ❯ 1. Yes", "   2. No", "", " tab to amend · esc to cancel"]
        XCTAssertEqual(ClaudePermissionMenu.request(short), "mkdir -p out && touch out/a.txt")
        XCTAssertNil(ClaudePermissionMenu.request(["Do you want to proceed?", "❯ 1. Yes", "  2. No"]))

        var snapshot = PermissionSnapshot(terminal: ObjectIdentifier(self), generation: 1, stamp: nil)
        func text(_ detail: String?) -> String { PermissionRequest.claude(detail: detail, snapshot: snapshot, once: "1", extended: []).reviewText }
        XCTAssertEqual(text("permission prompt"), "permission prompt")
        snapshot.asks = "mkdir -p out"
        XCTAssertEqual(text("permission prompt"), "mkdir -p out")
        XCTAssertEqual(text("approve Bash: mkdir out"), "approve Bash: mkdir out")
    }

    /// As Claude Code 2.1.358 draws them. Its hook is told neither.
    func testWhyItAsksAndTheTimeLeftAreReadOffThePrompt() {
        XCTAssertEqual(ClaudePermissionMenu.reason(tall()),
                       "Dangerous rm operation on possibly-empty variable path: $D/$l.png in `rm -f $D/$l.png` (use a literal path)")
        XCTAssertEqual(ClaudePermissionMenu.timeLeft(tall()), "1:52")
        XCTAssertEqual(ClaudePermissionMenu.timeLeft(tall(left: "0:09")), "0:09")
        let rule = String(repeating: "╌", count: 30)
        func prompt(_ why: [String]) -> [String] {
            [" Bash command", " Run the command", "", rule, " echo hello there", rule, ""] + why
                + ["", " Do you want to proceed?", " ❯ 1. Yes", "   2. No", "", " tab to amend · esc to cancel"]
        }
        let asked = prompt([" Rule Bash(echo *) from user settings says to ask.", " /permissions to update rules"])
        XCTAssertEqual(ClaudePermissionMenu.reason(asked), "Rule Bash(echo *) from user settings says to ask.")
        XCTAssertNil(ClaudePermissionMenu.timeLeft(asked))
        XCTAssertNil(ClaudePermissionMenu.reason(prompt([])))
        // In a narrow terminal the time stands on the second line.
        let narrow = prompt([" │ Dangerous rm operation", " ⚠ Claude Code will automatically", " block this request in 2:00, to", " avoid holding up an", " unattended session"])
        XCTAssertEqual(ClaudePermissionMenu.reason(narrow), "Dangerous rm operation")
        XCTAssertEqual(ClaudePermissionMenu.timeLeft(narrow), "2:00")
        XCTAssertNil(ClaudePermissionMenu.timeLeft([" ⚠ Claude Code will automatically block this request in 1:52", "❯ Try something"]), "Not asked any more")
    }

    /// The status names no command of more than 786 characters. The end of one is on the screen.
    func testALongCommandIsKnownByItsLinesOnTheScreen() throws {
        func onScreen(_ command: String, _ lines: [String]) throws -> Bool {
            try XCTUnwrap(ClaudeRequest(["tool_name": "Bash", "tool_input": ["command": command]]))
                .isOnScreen("permission prompt", command: ClaudePermissionMenu.command(lines))
        }
        let start = "for l in one two; do\n" + String(repeating: "  echo \"$l\"\n", count: 80)
        let long = start + "ffmpeg -i $l.png  $D/$l-reel.mp4 2>&1 | tail -1; done\nffmpeg -v error -y -i $S/a.png \\\n\t$S/all.png"
        XCTAssertFalse(try onScreen(long, tall()), "a backslash more")
        XCTAssertTrue(try onScreen(long.replacingOccurrences(of: "\\", with: ""), tall()))
        XCTAssertFalse(try onScreen(long.replacingOccurrences(of: "\\", with: ""), tall(file: "b.png")), "another long one")
        for other in [start, "npm test"] { XCTAssertFalse(try onScreen(other, tall())) }
        XCTAssertFalse(try onScreen(long, ["❯ Try something"]))
        // All of it is there, with signs a terminal draws in its own way.
        let rule = String(repeating: "╌", count: 80)
        let whole = [rule, " │ cat > notes.md <<'EOF'", " │ | Größe | 你好   👩‍ ✔️ │ box |", " │ EOF", rule, " │ Dangerous rm operation", "",
                     " Do you want to proceed?", " ❯ 1. Yes", "   2. No", "", " tab to amend · esc to cancel"]
        XCTAssertTrue(try onScreen("cat > notes.md <<'EOF'\n| Größe | 你好 👩‍💻 ✔️ │ box |\nEOF", whole))
    }

    /// An MCP server's own words about its tool stand where a command has the reason.
    func testAToolsDescriptionIsntTheReason() throws {
        let rule = String(repeating: "╌", count: 80)
        let prompt = [" Tool use", " shop — Refund Order Tool: (MCP)", rule, " order: 1042", rule, " About the shop — Refund Order Tool:", " │ Refund an order", "",
                      " │ This tool: shop — Refund Order", " Do you want to proceed?", " ❯ 1. Yes", "   2. Yes, and don't ask again for this tool in this project", "   3. No",
                      "", " tab to amend · esc to cancel"]
        var snapshot = PermissionSnapshot(terminal: ObjectIdentifier(self), generation: 1, stamp: nil)
        snapshot.reason = ClaudePermissionMenu.reason(prompt)
        XCTAssertNotNil(snapshot.reason)
        XCTAssertNil(try XCTUnwrap(ClaudeRequest(["tool_name": "mcp__shop__refund_order", "tool_input": ["order": 1042]])).reason(on: snapshot))
        snapshot.reason = ClaudePermissionMenu.reason(tall())
        XCTAssertEqual(try XCTUnwrap(ClaudeRequest(["tool_name": "Bash", "tool_input": ["command": "rm -f $D/$l.png"]])).reason(on: snapshot), snapshot.reason)
        // Read off the screen, as for the second confirmation, a request goes by the words of its status.
        func reason(_ detail: String) -> String? { PermissionRequest.claude(detail: detail, snapshot: snapshot, once: "1", extended: []).reason }
        XCTAssertEqual(reason("approve Bash: rm -f $D/$l.png"), snapshot.reason)
        for other in ["approve shop - refund_order (MCP)", "permission prompt"] { XCTAssertNil(reason(other), other) }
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
}
