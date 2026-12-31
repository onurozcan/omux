import WebKit
import XCTest
@testable import omux
@testable import OmuxCore

/// The chat's page as a pane holds it: loaded, given a conversation, and given it again when the
/// page starts over.
@MainActor
final class ChatPageTests: XCTestCase {
    /// When memory ran short, macOS ended the page's process. WebKit brought the page back empty,
    /// and omux, which had sent the conversation once, left it so.
    func testAPageThatStartsOverIsDrawnAgain() async throws {
        let folder = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("Resources/transcript", isDirectory: true)
        let model = SessionTranscript(tab: TabItem(name: "t"), provider: .claude, claudeFile: { nil }, codexThread: { nil })
        model.ingest([["type": "user", "uuid": "1", "message": ["role": "user", "content": "Is the page back?"]]])

        let coordinator = TranscriptWebView.Coordinator { _ in }
        let view = PageWebView(frame: NSRect(x: 0, y: 0, width: 600, height: 400))
        let window = NSWindow(contentRect: NSRect(x: -4000, y: -4000, width: 600, height: 400), styleMask: [.borderless], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = view
        window.orderBack(nil)
        defer { window.orderOut(nil) }
        view.configuration.userContentController.add(coordinator, name: "omux")
        view.navigationDelegate = coordinator
        let page = TranscriptPages.Page(webView: view)
        coordinator.page = page
        page.owner = coordinator
        view.loadFileURL(folder.appendingPathComponent("transcript.html"), allowingReadAccessTo: folder)
        coordinator.update(model: model, envelope: #"{"name":"t","truncated":false,"agents":[],"git":false,"status":null}"#, theme: .black, style: .current)

        func drawn(within seconds: Double) async -> Bool {
            let end = Date().addingTimeInterval(seconds)
            while Date() < end {
                if (try? await view.evaluateJavaScript("document.body.innerText.includes('Is the page back?')")) as? Bool == true { return true }
                try? await Task.sleep(for: .milliseconds(20))
            }
            return false
        }
        guard await drawn(within: 20) else { throw XCTSkip("WebKit didn't bring the page up here") }

        _ = try? await view.evaluateJavaScript("location.reload()")
        try await Task.sleep(for: .milliseconds(300))
        let reloaded = await drawn(within: 10)
        XCTAssertTrue(reloaded, "after a reload")

        let process = try XCTUnwrap(view.value(forKey: "_webProcessIdentifier") as? Int32)
        XCTAssertGreaterThan(process, 0)
        kill(process, SIGKILL)
        try await Task.sleep(for: .milliseconds(300))
        let back = await drawn(within: 10)
        XCTAssertTrue(back, "after the end of its process")
    }

    /// Between two panes nobody was told, and the next one drew into a page that was gone.
    func testAPageThatNoPaneShowsIsLoadedAgain() async throws {
        let folder = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("Resources/transcript", isDirectory: true)
        let page = TranscriptPages.Page(webView: PageWebView(frame: NSRect(x: 0, y: 0, width: 600, height: 400)))
        page.webView.navigationDelegate = page
        func process() -> Int32 { page.webView.value(forKey: "_webProcessIdentifier") as? Int32 ?? 0 }
        _ = page.webView.loadFileURL(folder.appendingPathComponent("transcript.html"), allowingReadAccessTo: folder)
        // Ended before it was first there, when there is nothing yet to load again.
        try await waitUntil("no process") { process() > 0 }
        page.themeJSON = "{}"
        kill(process(), SIGKILL)
        try await waitUntil("not loaded") { page.loaded }
        XCTAssertNil(page.themeJSON, "the next pane has to tell it its look")

        page.session = UUID()
        let first = Date()
        while Date().timeIntervalSince(first) < 0.2 { try await Task.sleep(for: .milliseconds(20)) }
        kill(process(), SIGKILL)
        try await waitUntil("it doesn't know") { !page.loaded }
        XCTAssertNotNil(page.session)
    }
}
