import Foundation
import XCTest
@testable import OmuxCore

final class ToolWordsTests: XCTestCase {
    /// What an agent is told, by Claude Code 2.1.358. Who it was comes after that.
    private let agentDenied = "Permission for this tool use was denied. The tool use was rejected (eg. if it was a file edit, the new_string was NOT written to the file). "

    func testResultsAreAFewWordsAndNeverRawData() {
        func outcome(_ text: String, _ name: String = "Bash", error: Bool = false, images: Int = 0) -> String {
            ToolWords.outcome(of: name, text: text, error: error, images: images)
        }
        XCTAssertEqual(outcome(""), "Done")
        XCTAssertEqual(outcome("(Bash completed with no output)"), "Done")
        XCTAssertEqual(outcome("1\thi\n2\tthere\n3\t", "Read"), "2 lines")
        XCTAssertEqual(outcome("1\tnotes\n2\t", "Read"), "1 line")
        XCTAssertEqual(outcome("build exit 0\n"), "build exit 0")
        XCTAssertEqual(outcome("a\n\nb\nc"), "3 lines")
        XCTAssertEqual(outcome(String(repeating: "x\n", count: 1200)), "1,200 lines")
        XCTAssertEqual(outcome(String(repeating: "x", count: 90)).count, 61)
        XCTAssertEqual(outcome(#"{"message":"Successfully stopped task: b91 (cd /Users/me/x)"}"#, "TaskStop"), "Stopped")
        XCTAssertEqual(outcome(#"{"message":"Message queued","success":true}"#, "SendMessage"), "Message queued")
        XCTAssertEqual(outcome(#"{"tasks":[{"id":1}]}"#, "mcp__wiro__list_tasks"), "Done")
        XCTAssertEqual(outcome("{\n \"found\": true"), "Done", "cut off, so not data anyone can read")
        XCTAssertEqual(outcome("", "Read", images: 1), "1 image")
        XCTAssertEqual(outcome("\u{1b}[32mok\u{1b}[0m"), "ok")
        XCTAssertEqual(outcome("Exit code 127\nzsh: command not found: foo", error: true), "Exit 127")
        XCTAssertEqual(outcome("The user doesn't want to proceed with this tool use.", error: true), "Declined")
        XCTAssertEqual(outcome(agentDenied + "The user declined it.", error: true), "Declined")
        for refusal in ["Permission for this action was denied by the Claude Code auto mode classifier. Reason: [Data Exfiltration].",
                        "Permission for this command was denied by a built-in Claude Code safety check, not by the user.", agentDenied,
                        "Permission to use Read has been denied.", "Auto mode could not evaluate this action and is blocking it for safety"] {
            XCTAssertEqual(outcome(refusal, error: true), "Not allowed")
        }
        XCTAssertEqual(outcome("<tool_use_error>String to replace not found in file.</tool_use_error>", "Edit", error: true), "Failed")
    }

    func testAFailureIsToldByTheLineThatSaysWhy() {
        XCTAssertEqual(ToolWords.trouble(in: "Exit code 1\n[1/9] Compiling\nA.swift:3:5: error: cannot find 'x' in scope\nnote: did you mean 'y'?\n** BUILD FAILED **"),
                       "A.swift:3:5: error: cannot find 'x' in scope")
        XCTAssertEqual(ToolWords.trouble(in: "Exit code 127\nstarting\nzsh: command not found: foo"), "zsh: command not found: foo")
        XCTAssertEqual(ToolWords.trouble(in: "Traceback (most recent call last):\n  File \"a.py\"\nValueError: bad value"), "ValueError: bad value")
        XCTAssertEqual(ToolWords.trouble(in: "<tool_use_error>String to replace not found in file.</tool_use_error>"), "String to replace not found in file.")
        XCTAssertNil(ToolWords.trouble(in: "Exit code 1\n=== menus ===\nApple, File, Edit"), "a search that found nothing isn't a reason")
        XCTAssertNil(ToolWords.trouble(in: "Exit code 1\nran 12 tests\n0 failures\ndone"))
        XCTAssertNil(ToolWords.trouble(in: "Exit code 1"))
        XCTAssertEqual(ToolWords.trouble(in: "error: " + String(repeating: "x", count: 400))?.count, 201)
        // As Claude Code 2.1.358 tells the agent; what follows is only for that.
        XCTAssertEqual(ToolWords.trouble(in: "Permission for this action was denied by the Claude Code auto mode classifier. Reason: [Data Exfiltration]. If you have other tasks that don't depend on this action, continue working on those. IMPORTANT: If another way does not do what was denied, take it."),
                       "Auto mode refused this (Data Exfiltration)")
        XCTAssertNil(ToolWords.trouble(in: agentDenied + "The user declined it."))
        XCTAssertEqual(ToolWords.trouble(in: agentDenied + "The user said:\nUse the other file"), "Use the other file")
    }

    /// Its own check against a removal that can go too far, after nobody answered in time.
    func testWhatClaudeCodeRefusesByItselfIsSaidToTheUser() {
        func refused(_ flagged: String) -> String? {
            ToolWords.trouble(in: "Permission for this command was denied by a built-in Claude Code safety check, not by the user. The check stops removals that can delete far more than intended: a system, home or workspace directory, or a target it cannot resolve. The command was NOT run; do not claim it succeeded." + flagged)
        }
        XCTAssertEqual(refused(" What was flagged: Dangerous rm operation detected in `rm -f $D/$l.png`. The target '$D/$l.png' is a shell variable expansion: when $D or $l is unset or empty it becomes `/`, `/*` or a top-level path. This requires explicit approval and cannot be auto-allowed by permission rules.\n\nThis check does not fire on a target that cannot expand to the filesystem root: rewrite it as `\"${D:?}\"/\"${l:?}\".png`, or use a literal absolute path."),
                       "Claude Code refused this by itself (Dangerous rm operation detected in `rm -f $D/$l.png`)")
        XCTAssertEqual(refused(" What was flagged: Dangerous rm operation detected in `rm -rf \\\n  . ..`. The target is a parent folder."),
                       "Claude Code refused this by itself (Dangerous rm operation detected in `rm -rf \\ . ..`)")
        XCTAssertEqual(refused(" What was flagged: The target cannot be checked."), "Claude Code refused this by itself (The target cannot be checked)")
        XCTAssertEqual(refused(""), "Claude Code refused this by itself")
    }

    func testACommandIsNamedByItsPurpose() {
        let row = TranscriptParser.tool(id: "1", name: "Bash", input: ["command": "cd /a &&\n ls", "description": " Check the\nserver "])
        XCTAssertEqual(row.title, "Check the server")
        XCTAssertEqual(row.command, "cd /a &&\n ls")
        XCTAssertNil(TranscriptParser.tool(id: "2", name: "Bash", input: ["command": "ls"]).title)
        XCTAssertNil(TranscriptParser.tool(id: "3", name: "Agent", input: ["description": "Look around", "prompt": "p"]).title)
    }

    func testCodexCommandsAreNamedByWhatTheyRead() {
        func title(_ actions: [[String: Any]]) -> String? { ToolWords.title(codexActions: actions) }
        let read = { (name: String) -> [String: Any] in ["type": "read", "name": name, "path": "/p/" + name, "command": "cat"] }
        XCTAssertEqual(title([read("a.swift")]), "Read a.swift")
        XCTAssertEqual(title([read("a"), read("b"), read("a")]), "Read a and b")
        XCTAssertEqual(title([read("a"), read("b"), read("c"), read("d")]), "Read a, b and 2 more")
        XCTAssertEqual(title([["type": "search", "query": "useTheme", "path": "src"]]), "Search for “useTheme” in src")
        XCTAssertEqual(title([["type": "listFiles", "path": "."]]), "List files")
        XCTAssertEqual(title([read("a"), ["type": "listFiles", "path": "src/app"]]), "Read a and list files in app")
        XCTAssertNil(title([read("a"), ["type": "unknown", "command": "rm b"]]), "a command that does more is shown as it is")
        XCTAssertNil(title([]))
    }

    func testAConversationsTitleIsTheNewestOneInItsFile() throws {
        let file = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".jsonl")
        defer { try? FileManager.default.removeItem(at: file) }
        func title(_ lines: [String]) throws -> String? {
            try lines.joined(separator: "\n").write(to: file, atomically: true, encoding: .utf8)
            return ConversationTitle.read(file, tail: 4096)
        }
        let old = #"{"type":"ai-title","aiTitle":"Old title"}"#, new = #"{"type":"ai-title","aiTitle":" Site  SEO title "}"#
        XCTAssertNil(try title([#"{"type":"user","message":{"content":"the word ai-title"}}"#]))
        XCTAssertEqual(try title([old, "{}", new, #"{"type":"assis"#]), "Site SEO title")
        XCTAssertEqual(try title([#"{"type":"custom-title","customTitle":"Mine"}"#, new]), "Mine", "one the user set goes first")
        XCTAssertNil(try title([old, String(repeating: "x", count: 5000)]), "only the end is read")
        XCTAssertNil(ConversationTitle.read(file.appendingPathExtension("gone")))
    }

    func testAMessageBecomesAShortName() {
        XCTAssertEqual(ConversationTitle.short("change site seo title to\nsomething better"), "Change site seo title")
        XCTAssertEqual(ConversationTitle.short("i want to create a"), "I want to create")
        XCTAssertEqual(ConversationTitle.short("check these links https://github.com/a/b and tell me"), "Check these links and tell me")
        XCTAssertEqual(ConversationTitle.short("Fix the login. Then the rest of it"), "Fix the login")
        XCTAssertEqual(ConversationTitle.short("/goal all tests pass"), "All tests pass")
        XCTAssertEqual(ConversationTitle.short("continue"), "Continue")
        XCTAssertNil(ConversationTitle.short(" \n "))
        XCTAssertLessThanOrEqual(ConversationTitle.short(String(repeating: "wonderful ", count: 20))!.count, 42)
    }

    /// Claude Code tells the model at length what a "No" means; none of it is news to whoever said it.
    func testADeclinedToolShowsOnlyWhatWasSaidAboutIt() {
        let no = "The user doesn't want to proceed with this tool use. The tool use was rejected (eg. if it was a file edit, the new_string was NOT written to the file). "
        XCTAssertEqual(ToolWords.outcome(of: "Bash", text: no + "STOP what you are doing and wait for the user to tell you how to proceed.", error: true), "Declined")
        XCTAssertNil(ToolWords.trouble(in: no + "STOP what you are doing and wait for the user to tell you how to proceed."))
        XCTAssertEqual(ToolWords.trouble(in: no + "To tell you how to proceed, the user said:\nuse the other port"), "use the other port")
    }
}
