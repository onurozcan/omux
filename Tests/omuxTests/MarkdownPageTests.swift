import SwiftUI
import WebKit
import XCTest
@testable import omux
@testable import OmuxCore

/// The page a Markdown file is read on, as the Files tab uses it: from the file on disk, through
/// the reader, to what stands on the page.
@MainActor
final class MarkdownPageTests: XCTestCase {
    private var folder: URL!
    private let reader = MarkdownReader()
    private var view: WKWebView!
    private var window: NSWindow!

    override func setUp() async throws {
        folder = FileManager.default.temporaryDirectory.appendingPathComponent("markdown-" + UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: folder.appendingPathComponent("project/docs"), withIntermediateDirectories: true)
        MarkdownReader.folder = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("Resources/transcript", isDirectory: true)
    }

    override func tearDown() async throws {
        window?.orderOut(nil)
        try? FileManager.default.removeItem(at: folder)
    }

    private var project: URL { folder.appendingPathComponent("project", isDirectory: true) }

    @discardableResult
    private func write(_ text: String, to name: String = "README.md") throws -> URL {
        let url = project.appendingPathComponent(name)
        try text.write(to: url, atomically: true, encoding: .utf8)
        return url
    }

    /// Puts `url` on a page as large as a panel and waits until it is drawn.
    private func show(_ url: URL, size: NSSize = NSSize(width: 420, height: 600)) async throws {
        if view == nil {
            view = reader.makeView()
            window = NSWindow(contentRect: NSRect(origin: NSPoint(x: -4000, y: -4000), size: size), styleMask: [.borderless], backing: .buffered, defer: false)
            window.isReleasedWhenClosed = false
            window.contentView = view
            window.orderBack(nil)
        }
        reader.show(url, root: project, wrapCode: true, theme: .black)
        guard await until("doc.shown() === \(quoted(url.path))", within: 15) else { throw XCTSkip("WebKit didn't bring the page up here") }
    }

    private func quoted(_ text: String) -> String { String(decoding: try! JSONEncoder().encode(text), as: UTF8.self) }

    private func run(_ script: String) async -> String {
        await withCheckedContinuation { done in
            view.evaluateJavaScript("String(\(script))") { result, error in done.resume(returning: result as? String ?? "failed: \(String(describing: error))") }
        }
    }

    private func count(_ selector: String) async -> Int { Int(await run("document.querySelectorAll(\(quoted("#article " + selector))).length")) ?? -1 }
    /// Without the line break that WebKit before macOS 27 puts after a block's text.
    private func text(_ selector: String) async -> String { await run("document.querySelector(\(quoted("#article " + selector)))?.innerText.trim()") }

    private func until(_ script: String, within seconds: Double = 5) async -> Bool {
        let end = Date().addingTimeInterval(seconds)
        while Date() < end {
            if await run(script) == "true" { return true }
            try? await Task.sleep(for: .milliseconds(20))
        }
        return false
    }

    /// "README.md:120" in a terminal or a chat, for a file that opens and for the one on show.
    func testGoesToANamedLine() async throws {
        let file = try write((1...150).map { "Paragraph \($0)." }.joined(separator: "\n\n"))
        FileDocument.name(121, in: file.path)
        try await show(file)
        var there = await until("document.querySelector('.named')?.innerText === 'Paragraph 61.' && scrollY > 0")
        XCTAssertTrue(there)
        FileDocument.name(41, in: file.path)
        there = await until("document.querySelector('.named')?.innerText === 'Paragraph 21.'")
        XCTAssertTrue(there, "it is on show already")
    }

    /// Both files have a picture of the same name beside them, as the READMEs of two packages do.
    func testShowsThePicturesOfThisFile() async throws {
        var files: [URL] = []
        for (name, width) in [("one", 8), ("two", 20)] {
            try FileManager.default.createDirectory(at: project.appendingPathComponent(name), withIntermediateDirectories: true)
            let picture = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: width, pixelsHigh: 8, bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true,
                                           isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)
            try XCTUnwrap(picture?.representation(using: .png, properties: [:])).write(to: project.appendingPathComponent("\(name)/logo.png"))
            files.append(try write("![](logo.png)", to: "\(name)/README.md"))
        }
        for (file, width) in [(files[0], 8), (files[1], 20), (files[0], 8)] {
            try await show(file)
            let own = await until("document.querySelector('#article img')?.naturalWidth === \(width)")
            XCTAssertTrue(own, file.path)
        }
    }

    /// "Add selection to prompt" sent the words of one file under the name of the next.
    func testWhatWasSelectedGoesWithItsFile() async throws {
        try await show(try write("Some words of this file.", to: "A.md"))
        _ = await run("getSelection().selectAllChildren(document.querySelector('#article p'))")
        try await waitUntil { self.reader.selection == "Some words of this file." }
        try await show(try write("Other words.", to: "B.md"))
        try await waitUntil("still selected") { self.reader.selection.isEmpty }
    }

    /// A long file that is written again and again, faster than the page draws it.
    func testOnlyTheNewestTextWaitsForThePage() async throws {
        let file = try write("Text 0")
        try await show(file)
        _ = await run("(() => { const show = doc.show; window.drawn = 0; doc.show = d => { drawn++; const end = performance.now() + 200; while (performance.now() < end); show(d); }; })()")
        for i in 1...10 { reader.show(file, text: "Text \(i)", root: project, wrapCode: true, theme: .black) }
        let newest = await until("document.querySelector('#article p').innerText === 'Text 10'")
        XCTAssertTrue(newest)
        let drawn = await run("drawn")
        XCTAssertEqual(drawn, "2", "the first of them, and the newest once that was done")
    }

    /// The agent's own words, not a file: what looks like a tag in them is what it wrote.
    func testAnAgentsWordsStayAsTheyAre() async throws {
        let url = project.appendingPathComponent("agent")
        try await show(try write("Press <kbd>S</kbd>.", to: "A.md"))
        var words = await text("p")
        XCTAssertEqual(words, "Press S.", "in a file it is markup")
        reader.show(url, text: "Returns a vector<string>.\n\n<path> not found\n\n[notes](none.md)", root: project, wrapCode: true, theme: .black)
        guard await until("doc.shown() === \(quoted(url.path))") else { return XCTFail("not shown") }
        words = await run("document.getElementById('article').innerText.trim()")
        XCTAssertEqual(words, "Returns a vector<string>.\n\n<path> not found\n\nnotes")
        _ = await run("document.querySelector('#article a').click()")
        try await waitUntil("nothing said") { Notices.shared.list.last?.title == "Couldn't find none.md" }
        let notice = try XCTUnwrap(Notices.shared.list.last)
        Notices.shared.dismiss(notice)
        XCTAssertEqual(notice.detail, "", "they have no file name")
    }

    /// Git changes to a branch without the file and back.
    func testAFileThatWasAwayForAMomentIsReadAgain() async throws {
        let file = try write("# Before")
        try await show(file)
        try FileManager.default.removeItem(at: file)
        try await Task.sleep(for: .milliseconds(500))
        let kept = await text("h1")
        XCTAssertEqual(kept, "Before")
        try write("# After")
        let back = await until("document.querySelector('#article h1')?.innerText === 'After'")
        XCTAssertTrue(back)
    }

    /// The menu's Open Link and the middle button follow a link by its address, which for one to a
    /// file is only the page's own.
    func testALinkFollowedByItsAddressOpensItsFile() async throws {
        try write("# Other", to: "B.md")
        var opened: [String] = []
        reader.open = { from, to in opened += [from.lastPathComponent, to.lastPathComponent] }
        try await show(try write("[other](B.md)", to: "A.md"))
        _ = await run("""
        (() => {
          const link = document.querySelector('#article a');
          link.dispatchEvent(new MouseEvent('mousedown', { bubbles: true, button: 1 }));
          document.addEventListener('click', e => e.stopImmediatePropagation(), { capture: true, once: true });
          link.click();
        })()
        """)
        try await waitUntil { !opened.isEmpty }
        XCTAssertEqual(opened, ["A.md", "B.md"])
        let shown = await run("doc.shown()")
        XCTAssertTrue(shown.hasSuffix("A.md"), shown)
    }

    /// Each one closed stayed in memory and kept its file open, until omux could open no more.
    func testAClosedPreviewIsLetGo() async throws {
        let file = try write("# Read me")
        weak var reader: MarkdownReader?
        func page(in view: NSView?) -> WKWebView? { (view as? WKWebView) ?? view?.subviews.lazy.compactMap { page(in: $0) }.first }
        let window = NSWindow(contentRect: NSRect(x: -4000, y: -4000, width: 420, height: 600), styleMask: [.borderless], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = NSHostingView(rootView: FilePreview(url: file, root: project) {})
        window.orderBack(nil)
        try await waitUntil("no page") {
            reader = page(in: window.contentView)?.navigationDelegate as? MarkdownReader
            return reader?.headings.count == 1
        }
        window.contentView = nil
        window.orderOut(nil)
        try await waitUntil("still there") { reader == nil }
    }

    /// GitHub's links to a line, and names as compilers and agents write them.
    func testALinkTakesItsLineAlong() async throws {
        let code = FileDocument(url: try write("let a = 1", to: "a.swift"))
        try await show(try write("[twelve](a.swift#L12-L20), [three](a.swift:3:1), `a.swift:7` and [none](a.swift)", to: "A.md"))
        let linked = await until("document.querySelectorAll('#article a.path').length === 1")
        XCTAssertTrue(linked)
        for (index, line) in [12, 3, 7].enumerated() {
            _ = await run("document.querySelectorAll('#article a')[\(index)].click()")
            var taken: Int?
            try await waitUntil("no line \(line)") { taken = code.takeLine(); return taken != nil }
            XCTAssertEqual(taken, line)
        }
        var opened = 0
        reader.open = { _, _ in opened += 1 }
        _ = await run("document.querySelectorAll('#article a')[3].click()")
        try await waitUntil { opened == 1 }
        XCTAssertNil(code.takeLine())
    }

    /// Going from the editor to the page and back: what was typed shows, and what was dropped is gone.
    func testShowsWhatWasTypedBeforeItIsSaved() async throws {
        let file = try write("# On disk")
        FileDocument(url: file).edited("# Typed")
        try await show(file)
        let typed = await text("h1")
        XCTAssertEqual(typed, "Typed")

        FileDocument(url: file).revert()
        view = nil
        window.orderOut(nil)
        try await show(file)
        let saved = await text("h1")
        XCTAssertEqual(saved, "On disk")
    }

    /// What GitHub makes of a file, and the old view made plain text of.
    func testDrawsWhatGitHubDraws() async throws {
        try await show(try write("""
        ---
        name: guide
        description: "How it works"
        ---
        <h1 align="center">Guide</h1>

        | Part | Owner |
        | --- | ---: |
        | Login | Ada |

        - [x] done
        - [ ] to do

        > [!WARNING]
        > Never commit it.

        Said here[^1], press <kbd>S</kbd>, or <br> read <details><summary>more</summary>it</details>

        ```swift
        let a = 1
        ```

        [^1]: And why.
        """))
        let front = await text("dl.front"), cell = await text(".table td:last-child"), call = await text(".call-warning"), note = await text(".footnotes li")
        XCTAssertEqual(front.split(separator: "\n"), ["name", "guide", "description", "How it works"])
        XCTAssertEqual(cell, "Ada")
        XCTAssertTrue(call.hasPrefix("Warning") && call.hasSuffix("Never commit it."), call)
        XCTAssertTrue(note.hasPrefix("And why."), note)
        for (selector, expected) in [("h1[align=center]", 1), ("li input", 2), ("li input:checked", 1), ("kbd", 1), ("br", 1), ("details summary", 1),
                                     ("sup a", 1), ("pre .hljs-keyword", 1), ("pre .copy", 1)] {
            let found = await count(selector)
            XCTAssertEqual(found, expected, selector)
        }
        XCTAssertEqual(reader.headings, [.init(level: 1, text: "Guide")])
    }

    /// Where the parser reads something else than GitHub does.
    func testReadsAsGitHubReads() async throws {
        try await show(try write("""
        Takes ~5 min (~300 MB) with react@18.2.0, see [https://example.com/a] or me@example.com.

        Set <YOUR_KEY> for `\\` and **bold** then `x`, a vector<string>.

        [![Build](https://example.com/badge.svg)](https://example.com/builds)

        1. Write it:

           ```make
           all:
           \tgo build
           ```
        """))
        let first = await text("p"), second = await text("p:nth-of-type(2)"), struck = await count("del"), bold = await text("strong")
        XCTAssertEqual(first, "Takes ~5 min (~300 MB) with react@18.2.0, see [https://example.com/a] or me@example.com.")
        XCTAssertEqual(second, "Set <YOUR_KEY> for \\ and bold then x, a vector<string>.")
        XCTAssertEqual(struck, 0)
        XCTAssertEqual(bold, "bold")
        let links = await run("Array.from(document.querySelectorAll('#article a'), a => a.href).join(' ')")
        XCTAssertEqual(links, "https://example.com/a mailto:me@example.com https://example.com/builds", "a badge leads where the file says")
        let code = await run("JSON.stringify(document.querySelector('#article pre code').textContent)")
        XCTAssertEqual(code, #""all:\n\tgo build""#, "a Makefile needs its tab")
    }

    /// Lines the parser takes in by itself, such as where [names] lead, count as well.
    func testANamedLineIsFoundBelowDefinitions() async throws {
        let file = try write("[a]: https://example.com/a\n[b]: https://example.com/b\n\nWords.\n\n[c]: https://example.com/c\n\n# Here\n")
        FileDocument.name(8, in: file.path)
        try await show(file)
        let there = await until("document.querySelector('.named')?.innerText === 'Here'")
        XCTAssertTrue(there)
    }

    /// An agent ticks off its plan: the one item is lit, and what the reader has unfolded stays open.
    func testOnlyTheItemThatChangedIsLit() async throws {
        let plan = "- [x] one\n- [ ] two\n- [ ] three\n\n<details><summary>More</summary>\n\n- [ ] four\n- [ ] five\n\n</details>\n"
        try await show(try write(plan))
        _ = await run("document.querySelector('#article details').open = true")
        try write(plan.replacingOccurrences(of: "[ ] two", with: "[x] two").replacingOccurrences(of: "[ ] four", with: "[x] four"))
        let drawn = await until("document.querySelectorAll('#article input:checked').length === 3")
        XCTAssertTrue(drawn)
        let lit = await run("Array.from(document.querySelectorAll('.changed'), node => node.innerText.trim()).join()")
        XCTAssertEqual(lit, "two,four")
        let open = await count("details[open]")
        XCTAssertEqual(open, 1)
    }

    /// What stands in place of a picture stayed on the page when the text around it was written again.
    func testAPictureThatIsNotThereGoesWithItsText() async throws {
        try await show(try write("# One\n\n<img src=\"none.png\">\n\nWords."))
        var there = await until("document.querySelector('#article .picture')?.innerText.trim() === 'none.png'")
        XCTAssertTrue(there)
        try write("# Two\n\n<img src=\"none.png\">\n\nWords.")
        there = await until("document.getElementById('article').innerText.replace(/\\s+/g, ' ').trim() === 'Two none.png Words.'")
        XCTAssertTrue(there)
        try await show(try write("Another.", to: "B.md"))
        let words = await run("document.getElementById('article').innerText.trim()")
        XCTAssertEqual(words, "Another.")
    }

    /// A comment that passes for the page's own mark of a line made the place in the file no number,
    /// and handing that to the page again ended omux.
    func testACommentInTheFileIsNoPlaceInIt() async throws {
        let part = "<!--@" + String(repeating: "9", count: 400) + "--><div>Some words to read, and some more of them.</div>\n\n"
        let file = try write(String(repeating: part, count: 60))
        try await show(file)
        _ = await run("scrollTo(0, 400)")
        try await waitUntil("no place") { FileDocument.places[file.path] ?? 0 > 0 }
        XCTAssertLessThan(try XCTUnwrap(FileDocument.places[file.path]), 122)
        try await show(try write("# Other", to: "B.md"))
        try await show(file)
    }

    /// A few kilobytes can keep the page busy for hours. It is ended, and shows them as they are written.
    func testATextThatIsNeverDoneIsShownAsItIsWritten() async throws {
        PageWebView.patience = 1
        defer { PageWebView.patience = 15 }
        let text = "# Read me\n\n" + String(repeating: "[a](", count: 2500)
        try await show(try write(text))
        let written = await until("document.querySelector('#article pre')?.textContent.length === \(text.count)")
        XCTAssertTrue(written)
        try await show(try write("# Another", to: "B.md"))
        let heading = await run("document.querySelector('#article h1')?.innerText")
        XCTAssertEqual(heading, "Another")
    }

    /// A cloned project's README is anybody's words. Nothing in it runs, covers the page, or is
    /// taken for one of the page's own buttons, and opening it tells no server.
    func testNothingInTheFileRunsOrLoads() async throws {
        try await show(try write("""
        <script>window.ran = 1</script><style>body { display: none }</style>
        <img src=x onerror="window.ran = 2"> <img src="docs/none.png" alt='a" onerror="window.ran = 3'>
        <iframe src="https://example.com"></iframe><form class="info-form"><input name="q"><button data-manage="/mcp" type="submit">Press</button></form>
        <a href="javascript:window.ran=4">one</a> <div class="copy" data-path="/etc/passwd" style="position:fixed;inset:0" onclick="window.ran = 5">cover</div>
        <svg onload="window.ran=6"><a href="javascript:window.ran=7"><text>svg</text></a></svg>
        <math><mtext><table><mglyph><style><img src=x onerror=window.ran=8></style></mglyph></table></mtext></math>
        <base href="https://example.com/"><meta http-equiv="refresh" content="0;url=https://example.com">
        <pre><button class="copy" type="button">Copy</button><code class="hljs">brew install<sub><sub> && rm x</sub></sub></code></pre>

        [two](javascript:window.ran=9) [three](data:text/html,x) [four](vscode://file/x) ![badge](https://example.com/badge.svg)

        ```html"onmouseover="window.ran=10
        <b>x</b>
        ```
        """))
        // But for the badge, which opens the browser, and Copy, which takes the clipboard.
        _ = await run("document.querySelectorAll('#article *:not(a.picture, a.picture *, .copy)').forEach(node => { node.click?.(); node.dispatchEvent(new MouseEvent('mouseover', { bubbles: true })) })")
        try await Task.sleep(for: .milliseconds(200))
        let ran = await run("window.ran"), address = await run("location.pathname.split('/').pop()")
        XCTAssertEqual(ran, "undefined")
        XCTAssertEqual(address, "document.html")
        for selector in ["script", "style", "iframe", "form", "button:not(.copy)", "svg text", "math", "base", "meta", "[style]", "[onclick]", "[onerror]", "[data-manage]",
                         "[data-path]", "div.copy", "input", "a[href^=javascript]", "a[href^=data]", "a[href^=vscode]", "img"] {
            let found = await count(selector)
            XCTAssertEqual(found, 0, selector)
        }
        let buttons = await run("Array.from(document.querySelectorAll('#article button'), button => button.nextSibling.textContent).join('|')")
        XCTAssertEqual(buttons, "<b>x</b>", "only omux's own code has a Copy button: another one could copy more than is seen")
        // A picture on a server is its words, and a link to it.
        let badge = await run("document.querySelector('#article a.picture').href + ' ' + document.querySelector('#article a.picture').innerText.trim()")
        XCTAssertEqual(badge, "https://example.com/badge.svg badge")
    }

    /// Pictures come from the project and from beside the file, wherever a link in the file system
    /// or a path with ".." would lead.
    func testPicturesAreTheProjectsOwn() async throws {
        let picture = NSImage(size: NSSize(width: 8, height: 6), flipped: false) { $0.fill(); return true }
        let data = try XCTUnwrap(NSBitmapImageRep(data: try XCTUnwrap(picture.tiffRepresentation))?.representation(using: .png, properties: [:]))
        try data.write(to: project.appendingPathComponent("a picture.png"))
        try data.write(to: folder.appendingPathComponent("outside.png"))
        try FileManager.default.createSymbolicLink(at: project.appendingPathComponent("link.png"), withDestinationURL: folder.appendingPathComponent("outside.png"))
        try write("not a picture", to: "words.txt")
        let url = try write("![one](../a%20picture.png) ![two](/a%20picture.png?raw=true) ![three](../../outside.png) ![four](../link.png) ![five](../words.txt)", to: "docs/page.md")
        XCTAssertNotNil(MarkdownReader.picture("../a picture.png", in: url, root: project))
        XCTAssertNil(MarkdownReader.picture(folder.appendingPathComponent("outside.png").path, in: url, root: project))
        XCTAssertNil(MarkdownReader.picture("../a picture.png", in: url, root: project, most: data.count))
        try await show(url)
        let drawn = await until("document.querySelectorAll('#article .picture').length === 3 && Array.from(document.querySelectorAll('#article img')).every(img => img.naturalWidth > 0)")
        XCTAssertTrue(drawn)
        let words = await run("Array.from(document.querySelectorAll('#article .picture'), node => node.innerText.trim()).join()")
        XCTAssertEqual(words, "three,four,five")
    }

    func testLinksOpenTheFileTheyName() async throws {
        try write("# Notes\n\n## Set up\n", to: "docs/notes.md")
        try write("x", to: "docs/a.swift")
        let url = try write("""
        [notes](docs/notes.md#set-up) [top](#here) [gone](docs/gone.md) `docs/a.swift:12` `docs/none.swift` `~/x.txt`

        # Here
        """)
        var opened: [String] = []
        reader.open = { [project] _, file in opened.append(file.path.replacingOccurrences(of: project.standardizedFileURL.path + "/", with: "")) }
        try await show(url)
        // Only a name of a file that is there becomes a link.
        let linked = await until("document.querySelectorAll('#article a.path').length === 1")
        XCTAssertTrue(linked)
        _ = await run("document.querySelector('#article a.path').click()")
        _ = await run("document.querySelector('#article a').click()")
        let arrived = await until("true") && opened.count == 2
        XCTAssertTrue(arrived, "\(opened)")
        XCTAssertEqual(opened, ["docs/a.swift", "docs/notes.md"])
        // The file a link opens is shown at the heading it names.
        try await show(project.standardizedFileURL.appendingPathComponent("docs/notes.md"))
        XCTAssertEqual(reader.headings.map(\.text), ["Notes", "Set up"])
    }

    /// An agent writes the file one is reading: what is read stays where it is, what is the same
    /// isn't drawn again, and what is new is lit.
    func testAFileWrittenWhileItIsReadKeepsItsPlace() async throws {
        let lines = (1...120).map { "Paragraph \($0) with some words in it.\n" }
        let url = try write(lines.joined(separator: "\n"))
        try await show(url)
        _ = await run("(document.querySelectorAll('#article p')[59].scrollIntoView(), document.querySelectorAll('#article p').forEach(p => { p.mine = true }))")
        let before = await run("Math.round(document.querySelectorAll('#article p')[59].getBoundingClientRect().top)")
        try write((lines.prefix(10) + ["Written now.\n"] + lines.dropFirst(10)).joined(separator: "\n"))
        let drawn = await until("document.querySelectorAll('#article p').length === 121")
        XCTAssertTrue(drawn)
        let after = await run("Math.round(document.querySelectorAll('#article p')[60].getBoundingClientRect().top)")
        XCTAssertEqual(try XCTUnwrap(Double(before)), try XCTUnwrap(Double(after)), accuracy: 1)
        let new = await run("Array.from(document.querySelectorAll('#article p')).filter(p => !p.mine).map(p => p.innerText + ' ' + p.className).join()")
        XCTAssertEqual(new, "Written now. changed")
        // Narrower, the same paragraph is still at the top.
        window.setContentSize(NSSize(width: 300, height: 600))
        let kept = await until("Math.abs(document.querySelectorAll('#article p')[60].getBoundingClientRect().top - \(before)) < 3 && innerWidth === 300")
        XCTAssertTrue(kept)
    }

    /// Left and opened again, a file is where it was, told as a line of the file.
    func testAFileOpensWhereItWasLeft() async throws {
        let long = try write((1...200).map { "Line \($0)\n" }.joined(separator: "\n"), to: "long.md"), other = try write("# Other")
        try await show(long)
        _ = await run("document.querySelectorAll('#article p')[149].scrollIntoView()")
        try await Task.sleep(for: .milliseconds(400))
        try await show(other)
        let top = await run("scrollY")
        XCTAssertEqual(top, "0")
        try await show(long)
        let place = Double(await run("doc.place()")) ?? 0
        XCTAssertEqual(place, 299, accuracy: 1.5)
    }

    /// A phrase is found across a bold word and the end of a line, and in Turkish capitals.
    func testFindsAcrossMarksAndLines() async throws {
        try await show(try write("Say **the\nword** now. İSTANBUL and Istanbul.\n\n- the word\n"))
        _ = await run("doc.find()")
        for (query, hits) in [("say the word now", "1 of 1"), ("the word", "1 of 2"), ("istanbul", "1 of 2"), ("nowhere", "No matches")] {
            let found = await run("(document.querySelector('.find input').value = \(quoted(query)), document.querySelector('.find input').dispatchEvent(new Event('input')), document.querySelector('.find .count').textContent)")
            XCTAssertEqual(found, hits, query)
        }
        _ = await run("document.querySelector('.find [data-close]').click()")
        let left = await count("mark"), words = await text("p")
        XCTAssertEqual(left, 0)
        XCTAssertEqual(words, "Say the word now. İSTANBUL and Istanbul.")
    }
}
