import AppKit
import SwiftTerm
import XCTest
@testable import omux

final class ClipboardGuardTests: XCTestCase {
    /// SwiftTerm answers an OSC 52 query with the clipboard. Whatever prints to a session, on
    /// another machine too, could read a copied password that way.
    @MainActor
    func testProgramsCannotReadTheClipboard() throws {
        let out = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: out) }
        let view = TermView(tabID: UUID())
        XCTAssertNil(view.terminalDelegate?.clipboardRead(source: view))
        // The cursor question after it is answered, so replies do reach the program.
        let script = #"stty raw -echo min 0 time 10; printf '\033]52;c;?\007\033[6n'; dd bs=4096 count=1 2>/dev/null > "$1.part"; dd bs=4096 count=1 2>/dev/null >> "$1.part"; mv "$1.part" "$1""#
        view.startProcess(executable: "/bin/sh", args: ["-c", script, "sh", out.path], environment: ["PATH=/usr/bin:/bin"], execName: nil)
        let end = Date().addingTimeInterval(10)
        while !FileManager.default.fileExists(atPath: out.path), Date() < end { RunLoop.main.run(until: Date().addingTimeInterval(0.05)) }
        let reply = try String(contentsOf: out, encoding: .utf8)
        XCTAssertTrue(reply.hasPrefix("\u{1b}[") && reply.hasSuffix("R"), "got \(reply.utf8.count) bytes")
        XCTAssertFalse(reply.contains("]52;"), "the clipboard was sent")
    }

    /// The view still gets everything else.
    @MainActor
    func testOtherRequestsReachTheView() throws {
        let view = TermView(tabID: UUID())
        var links: [URL] = []
        view.onEvent = { if case .openLink(let url) = $0 { links.append(url) } }
        try XCTUnwrap(view.terminalDelegate).requestOpenLink(source: view, link: "https://example.com", params: [:])
        XCTAssertEqual(links.map(\.absoluteString), ["https://example.com"])
    }
}
