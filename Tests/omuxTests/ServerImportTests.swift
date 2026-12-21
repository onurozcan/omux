import AppKit
import OmuxCore
import XCTest
@testable import omux

final class ServerImportTests: XCTestCase {
    func testServerNamesStartWithALetterDigitOrUnderscore() {
        for name in ["docs", "3d-tools", "_local.1", "örnek", String(repeating: "a", count: 64)] {
            XCTAssertTrue(AgentConfig.validName(name), name)
        }
        for name in ["", "-local", ".local", "two words", "tools\n", String(repeating: "a", count: 65)] {
            XCTAssertFalse(AgentConfig.validName(name), name)
        }
    }

    func testCommandPreservesQuotedEscapedAndEmptyArguments() throws {
        let input = #""/Applications/My Tools/server" --root 'my folder' "two \"words\"" file\ name '' $HOME"#
        let words = try XCTUnwrap(AgentConfig.mcpCommand(input))
        XCTAssertEqual(words, ["/Applications/My Tools/server", "--root", "my folder", "two \"words\"", "file name", "", "$HOME"])
        let arguments = words + ["reader's docs", #"C:\data"#, "a\"b", "αβ"]
        XCTAssertEqual(AgentConfig.mcpCommand(AgentConfig.mcpCommandPreview(arguments)), arguments)
        XCTAssertNil(AgentConfig.mcpCommand("server '${CONFIG}'"))
        XCTAssertFalse(MCPImportPlan.validAddress("https://docs.example/${CONFIG}"))
        for bad in ["", "  ", "''", "-tool", "tool \\", "tool 'folder", "tool \"x", "tool\nx", "tool\0x"] {
            XCTAssertNil(AgentConfig.mcpCommand(bad))
        }
    }

    func testImportFreezesCommandsAndSkipsPrivateValues() throws {
        let plan = MCPImportPlan([
            ("local", ["command": "/opt/My Tools/server", "args": ["--dir", "docs folder"], "env": [String: String]()]),
            ("web", ["url": "https://docs.example/mcp"]),
            ("private", ["command": "server", "env": ["ACCESS_KEY": "private-value"]]),
            ("headers", ["url": "https://docs.example/mcp", "headers": ["Authorization": "private-value"]]),
            ("-bad-name", ["command": "server"]),
            ("broken", ["command": "server", "args": "not an array"]),
            ("bad-url", ["url": "https://user:private-value@docs.example/mcp"])
        ])
        XCTAssertEqual(plan.entries.map(\.name), ["local", "web"])
        XCTAssertEqual(plan.skipped.count, 5)
        XCTAssertEqual(plan.entries.first?.arguments, ["mcp", "add", "local", "--", "/opt/My Tools/server", "--dir", "docs folder"])
        XCTAssertEqual(plan.entries.last?.arguments, ["mcp", "add", "web", "--url", "https://docs.example/mcp"])
        XCTAssertTrue(plan.review.contains("'/opt/My Tools/server' --dir 'docs folder'"))
        XCTAssertTrue(plan.review.contains("https://docs.example/mcp"))
        XCTAssertFalse(plan.review.contains("private-value"))
        XCTAssertFalse(plan.entries.flatMap(\.arguments).joined().contains("private-value"))
    }

    @MainActor
    func testNativeConfirmationRequiresAnExplicitChoiceAndEligibleServers() {
        let plan = MCPImportPlan([("tools", ["command": "tool", "args": ["two words"]])])
        let cancelled = TranscriptPanel.confirmImport(plan) { alert in
            XCTAssertEqual(alert.buttons.map(\.title), ["Copy Server", "Cancel"])
            XCTAssertEqual(alert.buttons.first?.keyEquivalent, "")
            let scroll = alert.accessoryView as? NSScrollView
            XCTAssertEqual((scroll?.documentView as? NSTextView)?.string, plan.review)
            return .alertSecondButtonReturn
        }
        XCTAssertFalse(cancelled)
        XCTAssertTrue(TranscriptPanel.confirmImport(plan) { _ in .alertFirstButtonReturn })
        XCTAssertFalse(TranscriptPanel.confirmImport(MCPImportPlan([])) { _ in .alertFirstButtonReturn })
    }
}
