import WebKit
import XCTest
@testable import omux

/// How the editor's page draws Markdown: the coloured copy behind the field must hold the very
/// same text and break it at the same places, or the caret stands beside what it edits.
@MainActor
final class MarkdownEditorTests: XCTestCase {
    private let view = WKWebView(frame: NSRect(x: 0, y: 0, width: 360, height: 400))

    override func setUp() async throws {
        let pages = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("Resources/transcript", isDirectory: true)
        view.loadFileURL(pages.appendingPathComponent("editor.html"), allowingReadAccessTo: pages)
        let end = Date().addingTimeInterval(15)
        while await run("typeof window.editor") != "object" {
            guard Date() < end else { throw XCTSkip("WebKit didn't bring the page up here") }
            try await Task.sleep(for: .milliseconds(20))
        }
    }

    private func run(_ script: String) async -> String {
        await withCheckedContinuation { done in
            view.evaluateJavaScript("String(\(script))") { result, error in done.resume(returning: result as? String ?? "failed: \(String(describing: error))") }
        }
    }

    private func load(_ text: String, wrap: Bool = true, line: Int = 0) async {
        let doc = String(decoding: try! JSONSerialization.data(withJSONObject: ["text": text, "language": "markdown", "wrap": wrap, "line": line]), as: UTF8.self)
        _ = await run("editor.load(\(doc))")
    }

    private static let sample = """
    ---
    name: guide
    tools: Bash(npm test:*)
    ---
    # A *title* with `code`
    A * alone, **bold with `code` in it**, _slanted_, ~~gone~~, snake_case_name and [a link](docs/a.md) in a line long enough to go on in a second one.
    > - [ ] a quoted task with a [wide word](https://example.com/a/very/long/path/that/no/line/of/this/narrow/panel/can/hold)
    <b onclick="window.ran = 1">html</b> <!-- a comment --> <img src=x onerror="window.ran = 2">
    ```swift
    let a = "<img src=x onerror='window.ran = 3'>" // * not a mark
    ```
    | a | `b` |
    ~~~
    never closed * here
    """

    func testColoredTextIsTheTextAndBreaksWhereItDoes() async throws {
        await load(Self.sample)
        let same = await run("document.getElementById('code').textContent === editor.text()")
        XCTAssertEqual(same, "true")
        for width in [220.0, 317, 360, 512] {
            view.setFrameSize(NSSize(width: width, height: 400))
            await load(Self.sample)
            let heights = await run("document.getElementById('input').offsetHeight - 24 + ' ' + Math.round(document.getElementById('code').getBoundingClientRect().height)")
            let pair = heights.split(separator: " ")
            XCTAssertEqual(pair.first, pair.last, "\(width)")
        }
        let ran = await run("window.ran + ' ' + document.querySelectorAll('#code img, #code b').length")
        XCTAssertEqual(ran, "undefined 0")
    }

    /// One star in a line made everything after it bold and blue.
    func testAMarkEndsWithItsLine() async throws {
        await load("tools: *\n\nplain * words\n\n**open\n\nplain too")
        let marked = await run("document.querySelectorAll('#code span').length")
        XCTAssertEqual(marked, "0")
        await load(Self.sample)
        let bold = await run("Array.from(document.querySelectorAll('#code .strong'), node => node.textContent).join('|')")
        XCTAssertEqual(bold, " A *title* with `code`|**bold with `code` in it**")
        let code = await run("document.querySelectorAll('#code .hljs-keyword').length")
        XCTAssertEqual(code, "1")
    }

    /// The field's own letters are never seen: a character the patterns don't take left the page empty.
    func testDrawsEveryCharacter() async throws {
        for text in ["A line\u{2028}in two, and\u{2029}more.", "# Head\u{2028}ing", "a mark \u{FEFF} of its own"] {
            await load(text)
            let drawn = await run("document.getElementById('code').textContent.length > 0 && document.getElementById('code').textContent === editor.text()")
            XCTAssertEqual(drawn, "true", text.debugDescription)
        }
    }

    /// Enter on a line set in and Tab made all that was typed before them final.
    func testUndoGoesBackBeyondEnterAndTab() async throws {
        // Without a window there is nothing that keeps what can be undone.
        let window = NSWindow(contentRect: NSRect(x: -4000, y: -4000, width: 360, height: 400), styleMask: [.borderless], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = view
        window.orderBack(nil)
        defer { window.orderOut(nil) }
        for key in ["Enter", "Tab"] {
            await load("- one\n  - two")
            _ = await run("""
            (() => {
              const input = document.getElementById('input');
              input.focus();
              input.setSelectionRange(13, 13);
              document.execCommand('insertText', false, 'ab');
              input.dispatchEvent(new KeyboardEvent('keydown', { key: '\(key)', bubbles: true, cancelable: true }));
            })()
            """)
            let typed = await run("JSON.stringify(editor.text())")
            XCTAssertEqual(typed, key == "Tab" ? #""- one\n  - twoab  ""# : #""- one\n  - twoab\n  ""#)
            _ = await run("[1, 2, 3].forEach(() => document.execCommand('undo'))")
            let back = await run("JSON.stringify(editor.text())")
            XCTAssertEqual(back, #""- one\n  - two""#)
        }
    }

    /// Left at a line, a file opens at that line, and stays there when lines break elsewhere.
    func testOpensAtItsLineAndKeepsIt() async throws {
        let text = (1...300).map { "Line \($0) with enough words in it to need a second one here" }.joined(separator: "\n")
        for wrap in [true, false] {
            view.setFrameSize(NSSize(width: 360, height: 400))
            await load(text, wrap: wrap, line: 180)
            let opened = await run("editor.place()")
            XCTAssertEqual(opened, "180")
            _ = await run("editor.setWrap(\(!wrap))")
            let wrapped = await run("editor.place()")
            XCTAssertEqual(wrapped, "180")
        }
        // Shorter, it takes no more room than it needs.
        await load("one\ntwo")
        let height = await run("document.getElementById('stack').offsetHeight < 80")
        XCTAssertEqual(height, "true")
    }
}
