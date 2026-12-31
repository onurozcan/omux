import SwiftUI
import XCTest
@testable import omux
@testable import OmuxCore

final class WorktreeSetupTests: XCTestCase {
    func testSessionStartsOnlyAfterSetupSucceeds() {
        XCTAssertEqual(Store.afterSetup("npm install", "claude"), "npm install && claude")
        XCTAssertEqual(Store.afterSetup("npm install", nil), "npm install")
    }

    /// "x; && claude" and "x & && claude" are parse errors: neither the setup nor the session ran.
    func testTrailingSeparatorsStillParse() {
        XCTAssertEqual(Store.afterSetup("cp \"$OMUX_REPO/.env\" .;", "claude"), "cp \"$OMUX_REPO/.env\" . && claude")
        XCTAssertEqual(Store.afterSetup("npm i ; ; ", "claude"), "npm i && claude")
        XCTAssertEqual(Store.afterSetup("npm run dev &", "claude"), "npm run dev & claude")
        XCTAssertEqual(Store.afterSetup("a && b", "claude"), "a && b && claude")
        XCTAssertEqual(Store.afterSetup("find . -exec touch {} \\;", "claude"), "find . -exec touch {} \\; && claude")
    }

    /// Cancel then has nothing to take back: what is typed there reaches the project with Create.
    @MainActor
    func testTheWorktreeSheetLeavesTheProjectAloneUntilCreate() async throws {
        let repo = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString).path
        try FileManager.default.createDirectory(atPath: repo, withIntermediateDirectories: true)
        addTeardownBlock { try? FileManager.default.removeItem(atPath: repo) }
        XCTAssertTrue(Git.run(["init", "-q", "-b", "main"], in: repo).ok)
        let project = TabGroup(name: "Studio", directory: repo), store = Store(testing: [project])
        let host = NSHostingView(rootView: WorktreeSheet(groupID: project.id).environmentObject(store))
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 460, height: 500), styleMask: .borderless, backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        defer { window.close() }
        window.contentView = host

        func fields(_ view: NSView) -> [NSTextField] { (view as? NSTextField).map { [$0] } ?? view.subviews.flatMap(fields) }
        let end = Date().addingTimeInterval(5)
        while !fields(host).contains(where: { $0.stringValue == "Session 1" }), Date() < end { try await Task.sleep(for: .milliseconds(20)) }
        let setup = try XCTUnwrap(fields(host).last, "name, branch, setup")
        XCTAssertTrue(window.makeFirstResponder(setup))
        try XCTUnwrap(setup.currentEditor() as? NSTextView).insertText("npm install", replacementRange: NSRange(location: 0, length: 0))
        try await Task.sleep(for: .milliseconds(50))
        XCTAssertEqual(setup.stringValue, "npm install")
        XCTAssertEqual(store.groups, [project])
    }
}
