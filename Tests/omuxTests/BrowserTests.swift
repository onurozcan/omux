import Network
import WebKit
import XCTest
@testable import omux

/// The panel's browser with real pages, in a window that is never shown.
@MainActor
final class BrowserTests: XCTestCase {
    private var folder: URL!
    private var browser: BrowserSession!
    private var window: NSWindow!

    override func setUp() async throws {
        folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        browser = BrowserSession(tabID: UUID())
        browser.openOutside = { XCTFail("opened \($0)") }
        window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 400, height: 300), styleMask: [.borderless], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
    }

    override func tearDown() async throws {
        browser.close()
        window.close()
        try? FileManager.default.removeItem(at: folder)
    }

    private func open(_ html: String, named name: String = "a.html") throws {
        try html.write(to: folder.appendingPathComponent(name), atomically: true, encoding: .utf8)
        browser.load(file: folder.appendingPathComponent(name), within: folder)
    }

    @discardableResult
    private func run(_ script: String) async -> String? { try? await browser.webView.evaluateJavaScript(script) as? String }

    /// Out of an answer the address comes without the marks around it.
    func testServersAreFoundInWhatAnAgentWrites() {
        XCTAssertEqual(TermView.mentionedLocalURLs(in: "  ➜  Local:   http://localhost:5173/\nIt runs at `http://127.0.0.1:3000/a`, **http://localhost:8080/b**, and [here](http://localhost:4000/c). Not https://example.com."),
                       ["http://localhost:5173/", "http://127.0.0.1:3000/a", "http://localhost:8080/b", "http://localhost:4000/c"])
    }

    /// The menu's ⌘R renames the session and ⇧⌘R restarts it: with the page in focus they are the page's.
    func testReloadKeysAreThePagesWhileItHasTheKeyboard() async throws {
        window.contentView?.addSubview(browser.webView)
        let field = NSTextField(frame: NSRect(x: 0, y: 0, width: 50, height: 20))
        window.contentView?.addSubview(field)
        try open("<title>a</title>")
        try await waitUntil("not loaded") { await self.run("document.title") == "a" && !self.browser.webView.isLoading }
        func press(_ key: String, _ flags: NSEvent.ModifierFlags) throws -> Bool {
            let event = try XCTUnwrap(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: flags, timestamp: 0, windowNumber: window.windowNumber,
                                                       context: nil, characters: key, charactersIgnoringModifiers: key, isARepeat: false, keyCode: 15))
            XCTAssertIdentical(event.window, window)
            return BrowserSession.handle(event, in: [BrowserSession(tabID: UUID()), browser])
        }
        window.makeFirstResponder(browser.webView)
        for (key, flags) in [("r", .command), ("R", [.command, .shift])] as [(String, NSEvent.ModifierFlags)] {
            await run("document.title = 'old'")
            XCTAssertTrue(try press(key, flags))
            try await waitUntil("not loaded again") { await self.run("document.title") == "a" }
        }
        XCTAssertFalse(try press("r", [.command, .option]))
        XCTAssertFalse(try press("t", .command))
        window.makeFirstResponder(field)
        XCTAssertFalse(try press("r", .command), "outside the page the menu has the key")
    }

    /// Without tabs, what asks for one opens in place; a page can't do so by itself.
    func testALinkForANewTabOpensInPlace() async throws {
        try "<title>b</title>".write(to: folder.appendingPathComponent("b.html"), atomically: true, encoding: .utf8)
        let page = "<title>a</title><a id=link target=_blank href=b.html>b</a><script>window.open('b.html')</script>"
        for script in ["document.getElementById('link').click()", "window.open('b.html') && 0"] {
            try open(page)
            try await waitUntil("not loaded") { await self.run("document.title") == "a" && !self.browser.webView.isLoading }
            try await Task.sleep(for: .milliseconds(200))
            let title = await run("document.title")
            XCTAssertEqual(title, "a", "a page opened another by itself")
            await run("window.open('about:blank') && 0")
            await run(script)
            try await waitUntil("the link did nothing: \(script)") { await self.run("document.title") == "b" }
        }
    }

    /// A page an agent opened reads its folder only, and so does what a link in it opens.
    func testALinkForANewTabReadsNoMoreThanThePage() async throws {
        let outside = folder.appendingPathExtension("html")
        defer { try? FileManager.default.removeItem(at: outside) }
        try "<title>outside</title>".write(to: outside, atomically: true, encoding: .utf8)
        try open("<title>a</title><a id=link target=_blank href='../\(outside.lastPathComponent)'>b</a>")
        try await waitUntil("not loaded") { await self.run("document.title") == "a" && !self.browser.webView.isLoading }
        await run("document.getElementById('link').click()")
        try await waitUntil("no error") { self.browser.error != nil }
        let title = await run("document.title")
        XCTAssertNotEqual(title, "outside")
    }

    /// Nobody would answer: a page out of sight, or one an agent is reading, isn't held up.
    func testDialogsNobodySeesAreAnswered() async throws {
        let page = "<body><script>alert('hi'); document.title = [confirm('sure?'), prompt('name?', 'x')].join()</script>"
        try open(page)
        try await waitUntil("the page waits") { await self.run("document.title") == "false," }

        window.contentView?.addSubview(browser.webView)
        try open(page, named: "b.html")
        try await browser.settle()
        let title = await browser.contents(limit: 10)["title"] as? String
        XCTAssertEqual(title, "false,")
        XCTAssertNil(window.attachedSheet)
    }

    /// One that was open before, with nobody at the Mac, held the agent up until it was answered.
    func testADialogThatIsOpenDoesNotHoldUpTheAgent() async throws {
        window.contentView?.addSubview(browser.webView)
        for look in [{ _ = await self.browser.contents(limit: 10) }, { _ = await self.browser.picture() }] as [() async -> Void] {
            try open("<body><script>setTimeout(() => { document.title = [confirm('sure?')].join() }, 300)</script>")
            try await waitUntil("no dialog") { self.window.attachedSheet != nil }
            var looked = false
            Task { await look(); looked = true }
            try await waitUntil("the agent waits") { looked }
            try await waitUntil("not answered") { await self.run("document.title") == "false" }
            XCTAssertNil(window.attachedSheet)
        }
    }

    func testAStoppedPageIsNoError() async throws {
        let server = try await Server()
        defer { server.stop() }
        try open("<title>a</title>")
        try await waitUntil("not loaded") { await self.run("document.title") == "a" && !self.browser.webView.isLoading }
        browser.load(server.address + "/slow")
        try await waitUntil("not asked") { server.asked.contains("/slow") }
        browser.webView.stopLoading()
        try await waitUntil("still loading") { !self.browser.isLoading }
        try await Task.sleep(for: .milliseconds(200))
        XCTAssertNil(browser.error)
        let title = await run("document.title")
        XCTAssertEqual(title, "a", "the page stays")

        // One asked for while another is on its way.
        browser.load(server.address + "/slow")
        browser.load(server.address + "/page")
        try await waitUntil("not loaded") { await self.run("document.title") == "served" }
        XCTAssertNil(browser.error)
    }

    /// WebKit has nothing to reload then, and nothing happened.
    func testTheFirstPageCanBeAskedForAgainOnceStopped() async throws {
        let server = try await Server()
        defer { server.stop() }
        browser.load(server.address + "/slow")
        try await waitUntil("not asked") { server.asked == ["/slow"] }
        browser.webView.stopLoading()
        try await waitUntil("still loading") { !self.browser.isLoading }
        browser.reload()
        try await waitUntil("not asked again") { server.asked == ["/slow", "/slow"] }
    }

    /// "Frame load interrupted" is what WebKit has to say about a download.
    func testADownloadGoesToTheDefaultBrowser() async throws {
        let server = try await Server()
        defer { server.stop() }
        var opened: [URL] = []
        browser.openOutside = { opened.append($0) }
        browser.load(server.address + "/file.zip")
        try await waitUntil("not opened") { !opened.isEmpty }
        XCTAssertEqual(opened.map(\.path), ["/file.zip"])
        XCTAssertNil(browser.error)

        // A link that says it is one never gets as far as failing to load.
        try open("<title>a</title><a id=link download href='\(server.address)/marked.zip'>b</a>")
        try await waitUntil("not loaded") { await self.run("document.title") == "a" && !self.browser.webView.isLoading }
        await run("document.getElementById('link').click()")
        try await waitUntil("not opened") { opened.count == 2 }
        XCTAssertEqual(opened.last?.path, "/marked.zip")
        XCTAssertNil(browser.error)
        opened.removeLast()

        // An agent that opens one gets to know that it can't be shown, and nothing opens.
        browser.load(server.address + "/file.zip")
        try await browser.settle()
        XCTAssertNotNil(browser.error)
        XCTAssertEqual(opened.count, 1)

        // Nothing on this Mac is opened by a page.
        try Data([0x50, 0x4B, 3, 4]).write(to: folder.appendingPathComponent("local.zip"))
        browser.load(file: folder.appendingPathComponent("local.zip"), within: folder)
        try await waitUntil("no error") { self.browser.error != nil }
        XCTAssertEqual(opened.count, 1)

        // Nobody answers there any more. (Not a port like 1, which WebKit refuses by itself: before
        // macOS 27 it shows an empty page then and reports nothing.)
        let address = server.address
        server.stop()
        browser.load(address)
        try await waitUntil("no error") { self.browser.error != nil }
        XCTAssertEqual(opened.count, 1)
    }

    /// Pages for the browser from this Mac alone: one that never comes, one to show, and a download.
    private final class Server: @unchecked Sendable {
        private let listener: NWListener
        private let queue = DispatchQueue(label: "server")
        private var paths: [String] = []
        private var open: [NWConnection] = []
        var asked: [String] { queue.sync { paths } }
        var address: String { "http://127.0.0.1:\(listener.port?.rawValue ?? 0)" }

        init() async throws {
            let parameters = NWParameters.tcp
            parameters.requiredLocalEndpoint = .hostPort(host: "127.0.0.1", port: .any)
            listener = try NWListener(using: parameters)
            listener.newConnectionHandler = { [weak self] in self?.answer($0) }
            listener.start(queue: queue)
            for _ in 0..<100 where listener.port == nil || listener.port == 0 { try await Task.sleep(for: .milliseconds(20)) }
        }

        func stop() { listener.cancel(); queue.sync { open.forEach { $0.cancel() } } }

        private func answer(_ connection: NWConnection) {
            open.append(connection)
            connection.start(queue: queue)
            connection.receive(minimumIncompleteLength: 1, maximumLength: 65_536) { [weak self] data, _, _, _ in
                let path = String(decoding: data ?? Data(), as: UTF8.self).split(separator: " ").dropFirst().first.map(String.init) ?? ""
                self?.paths.append(path)
                guard path != "/slow" else { return }
                let zip = path.hasSuffix(".zip"), body = zip ? "PK" : "<title>served</title>"
                let head = "HTTP/1.1 200 OK\r\nContent-Type: \(zip ? "application/zip" : "text/html")\r\nContent-Length: \(body.utf8.count)\r\nConnection: close\r\n\r\n"
                connection.send(content: Data((head + body).utf8), completion: .contentProcessed { _ in connection.cancel() })
            }
        }
    }
}
