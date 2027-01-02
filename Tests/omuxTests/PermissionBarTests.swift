import SwiftUI
import XCTest
@testable import omux
@testable import OmuxCore

/// The bar above the message box: a short request and its choices share a line, and whatever
/// doesn't fit in one is shown in full on more. A request is never cut to look tidy.
@MainActor
final class PermissionBarTests: XCTestCase {
    private func request(_ detail: String, rules: [String] = ["Always"]) -> PermissionRequest {
        .claude(detail: detail, snapshot: .init(terminal: ObjectIdentifier(self), generation: 0, stamp: nil), once: "1",
                extended: rules.enumerated().map { (String($0.offset), $0.element) })
    }

    private func height(_ request: PermissionRequest, width: CGFloat, pending: ToolRow? = nil, reason: String? = nil, timeLeft: String? = nil) -> CGFloat {
        let view = NSHostingView(rootView: PermissionPanel(source: "Claude Code", request: request, pending: pending, reason: reason, timeLeft: timeLeft) { _ in } inspect: {}
            .frame(width: width).fixedSize(horizontal: false, vertical: true))
        view.frame = NSRect(x: 0, y: 0, width: width, height: 600)
        // The parts that scroll learn their height from a first layout.
        for _ in 0..<4 { view.layoutSubtreeIfNeeded(); RunLoop.main.run(until: Date().addingTimeInterval(0.02)) }
        return view.fittingSize.height
    }

    func testThePurposeStandsApartFromTheCommand() throws {
        func ask(_ description: String?) throws -> PermissionRequest {
            var input = ["command": "curl -s localhost ; echo done"]
            input["description"] = description
            return .claudeCode(try XCTUnwrap(ClaudeRequest(["tool_name": "Bash", "tool_input": input])))
        }
        let told = try ask("Check the server")
        XCTAssertEqual(told.heading, "Check the server")
        XCTAssertEqual(told.subject, "curl -s localhost ; echo done")
        XCTAssertLessThan(height(told, width: 640), 60)
        let bare = try ask(nil)
        XCTAssertNil(bare.heading)
        XCTAssertEqual(bare.subject, "curl -s localhost ; echo done")
        // Written over several lines it could pass for a command of its own, above the real one.
        let odd = try ask("Check\n\n ls\r")
        XCTAssertEqual(odd.heading, "Check ls")
        XCTAssertEqual(odd.subject, "curl -s localhost ; echo done")
        XCTAssertNil(try ask(" \n").heading)
    }

    func testAShortRequestIsOneLineAndALongOneIsShownInFull() {
        let short = request("git push origin fix/login-jump")
        let line = height(short, width: 640)
        XCTAssertLessThan(line, 50)
        // Why it is asked and how long there is to answer stand with it, and push nothing out.
        XCTAssertGreaterThan(height(short, width: 640, reason: "Rule Bash(git push *) says to ask."), line)
        XCTAssertGreaterThan(height(short, width: 640, timeLeft: "1:52"), line + 30)
        // The same request in a narrow pane: the choices move under it.
        let narrow = height(short, width: 330)
        XCTAssertGreaterThan(narrow, line + 15)
        // A long command wraps instead of ending in dots.
        let long = request("rsync -av --delete --exclude node_modules --exclude .git ./build/ deploy@example.com:/var/www/site/releases/2026-12-28/ && ssh deploy@example.com ln -sfn /var/www/site/releases/2026-12-28 /var/www/site/current")
        XCTAssertGreaterThan(height(long, width: 640), 85)
        // So does a rule, which says what else it allows.
        let rule = request("npm test", rules: ["Yes, and don't ask again for npm test commands in /Users/me/Projects/a-rather-long-project-name/packages/web"])
        XCTAssertGreaterThan(height(rule, width: 420), 90)
        // The way ahead is the last of the choices, so none of them is out of sight.
        let access = "Allow access to /Users/me/Projects/a-rather-long-project-name for this session", edits = "Allow all edits for this session"
        XCTAssertGreaterThan(height(request("touch a", rules: [access, edits]), width: 330), height(request("touch a", rules: [access]), width: 330) + 25)
        // Two commands on two lines are never drawn as one.
        XCTAssertGreaterThan(height(request("cd web\nrm -rf dist"), width: 640), 80)
    }
}
