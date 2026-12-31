import WebKit
import XCTest
@testable import omux

/// The file editor's Save path against the real editor page, in a web view that is never put in
/// a window.
final class CodeEditorSaveTests: XCTestCase {
    /// Passes the page's messages to the coordinator, keeping the dirty reports it sends.
    private final class Recorder: NSObject, WKScriptMessageHandler {
        let coordinator: CodeEditorView.Coordinator
        var dirty: [Bool] = []
        init(_ coordinator: CodeEditorView.Coordinator) { self.coordinator = coordinator }

        func userContentController(_ controller: WKUserContentController, didReceive message: WKScriptMessage) {
            if let body = message.body as? [String: Any], body["type"] as? String == "dirty" {
                dirty.append(body["dirty"] as? Bool ?? false)
            }
            coordinator.userContentController(controller, didReceive: message)
        }
    }

    private var dir: URL!
    private var file: URL { dir.appendingPathComponent("notes.txt") }
    private var disk: String? { try? String(contentsOf: file, encoding: .utf8) }

    override func setUpWithError() throws {
        dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        try write("one")
    }

    override func tearDown() { try? FileManager.default.removeItem(at: dir) }

    private func write(_ text: String, to name: String = "notes.txt") throws {
        try text.write(to: dir.appendingPathComponent(name), atomically: true, encoding: .utf8)
    }

    /// As CodeEditorView.makeNSView wires it, with the page from the source tree.
    @MainActor
    private func page(for document: FileDocument, theme: Theme = .dark) -> (view: WKWebView, recorder: Recorder) {
        let coordinator = CodeEditorView.Coordinator(document: document)
        let recorder = Recorder(coordinator)
        let config = WKWebViewConfiguration()
        config.userContentController.add(recorder, name: "omux")
        // After the page's own script and before Swift answers it.
        config.userContentController.addUserScript(WKUserScript(source: """
            window.themes = [];
            const set = editor.setTheme;
            editor.setTheme = (theme) => { themes.push(theme.bg); set(theme); };
            """, injectionTime: .atDocumentEnd, forMainFrameOnly: true))
        let view = WKWebView(frame: NSRect(x: 0, y: 0, width: 400, height: 300), configuration: config)
        view.navigationDelegate = coordinator
        coordinator.webView = view
        document.editor = coordinator
        let pages = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
            .appendingPathComponent("../../Resources/transcript", isDirectory: true).standardizedFileURL
        view.loadFileURL(pages.appendingPathComponent("editor.html"), allowingReadAccessTo: pages)
        // updateNSView: held until the page says it's ready, then loaded.
        coordinator.update(text: document.text, generation: document.generation, language: nil, wrap: false, theme: theme)
        return (view, recorder)
    }

    /// Save writes what the page holds when it's clicked, also text typed after the last ⌘S.
    @MainActor
    func testSaveWritesWhatThePageHoldsNow() async throws {
        let document = FileDocument(url: file)
        let (view, recorder) = page(for: document)
        try await waitUntil { (try? await self.pageText(view)) == "one" }

        try await type("one two", in: view)
        try await waitUntil { document.dirty }

        // The Save button.
        document.saveEditorText()
        try await waitUntil { self.disk == "one two" }
        XCTAssertFalse(document.dirty)
        try await waitUntil { recorder.dirty.last == false }
        XCTAssertEqual(recorder.dirty.last, false, "the page reports clean after markSaved")

        // Typed again, no ⌘S: Save must write this, not the text from the last ⌘S.
        try await type("one two three", in: view)
        try await waitUntil { document.dirty && recorder.dirty.last == true }
        document.saveEditorText()
        try await waitUntil { self.disk == "one two three" }
        XCTAssertFalse(document.dirty)
        try await waitUntil { recorder.dirty.last == false }
        XCTAssertEqual(recorder.dirty.last, false)
    }

    /// Every file flashed dark in a light theme.
    @MainActor
    func testAFileOpensInItsTheme() async throws {
        let (view, _) = page(for: FileDocument(url: file), theme: .light)
        try await waitUntil { (try? await self.pageText(view)) == "one" }
        let themes = try await view.evaluateJavaScript("themes") as? [String]
        XCTAssertEqual(themes, [Theme.light.surfaceHex])
    }

    /// "Store.swift:120" in a terminal or a chat, for a file that opens and for the one on show.
    @MainActor
    func testANamedLineIsShownOnce() async throws {
        try write((1...200).map { "line \($0)" }.joined(separator: "\n"))
        FileDocument.name(120, in: file.path)
        let other = FileDocument(url: dir.appendingPathComponent("other.txt"))
        XCTAssertNil(other.takeLine(), "another file's")
        let document = FileDocument(url: file)
        let (view, _) = page(for: document)
        func caret() async -> String? {
            try? await view.evaluateJavaScript("(() => { const i = document.getElementById('input'); return i.value.slice(i.selectionStart).split('\\n')[0] })()") as? String
        }
        try await waitUntil { await caret() == "line 120" }
        XCTAssertNil(document.takeLine(), "it goes there once")

        var told = 0
        let sink = document.objectWillChange.sink { told += 1 }
        defer { sink.cancel() }
        FileDocument.name(7, in: file.path)
        XCTAssertEqual(told, 1, "open already, it is drawn again")
        (document.editor as CodeEditorView.Coordinator?)?.update(text: document.text, generation: document.generation, language: nil, wrap: false, theme: .dark)
        try await waitUntil { await caret() == "line 7" }
        FileDocument.name(9, in: file.path)
        FileDocument.name(0, in: other.url.path)
        XCTAssertNil(document.takeLine(), "nobody asks for it any more")
    }

    /// ⌘S in the page, not the button.
    @MainActor
    func testTheSaveKeyWritesTheFile() async throws {
        let document = FileDocument(url: file)
        let (view, _) = page(for: document)
        try await waitUntil { (try? await self.pageText(view)) == "one" }
        try await type("one two", in: view)
        _ = try await view.evaluateJavaScript("""
            document.getElementById('input').dispatchEvent(new KeyboardEvent('keydown', { key: 's', metaKey: true })); true
            """)
        try await waitUntil { self.disk == "one two" }
        XCTAssertFalse(document.dirty)
    }

    // MARK: Typing that isn't saved

    /// WebKit starts a page over when its process went away. It stayed empty, and what was typed
    /// into it then took the place of the file.
    @MainActor
    func testAPageThatStartedOverHoldsTheFileAndTheTyping() async throws {
        let document = FileDocument(url: file)
        let (view, _) = page(for: document)
        func startOver() async throws {
            _ = try await view.evaluateJavaScript("window.old = true")
            view.reload()
            try await waitUntil { (try? await view.evaluateJavaScript("window.old === undefined") as? Bool) == true }
        }
        try await waitUntil { (try? await self.pageText(view)) == "one" }
        try await startOver()
        try await waitUntil { (try? await self.pageText(view)) == "one" }
        XCTAssertFalse(document.dirty)

        try await type("one two", in: view)
        try await waitUntil { document.dirty }
        try await startOver()
        try await waitUntil { (try? await self.pageText(view)) == "one two" }
        XCTAssertTrue(document.dirty)
        XCTAssertEqual(disk, "one")
    }

    /// The page goes with its view; the next one opens with what was typed, still to be saved.
    @MainActor
    func testAPageOpenedAgainHoldsWhatWasTyped() async throws {
        var first: (view: WKWebView, recorder: Recorder)? = page(for: FileDocument(url: file))
        try await waitUntil { (try? await self.pageText(first!.view)) == "one" }
        // The last keys are still on their way when the view goes.
        first!.view.evaluateJavaScript(try typing("one\ntyped"), completionHandler: nil)
        CodeEditorView.dismantleNSView(first!.view, coordinator: first!.recorder.coordinator)
        weak var gone = first?.view
        first = nil
        try await waitUntil { gone == nil }
        XCTAssertEqual(FileDocument.draft(of: file), "one\ntyped")

        let next = FileDocument(url: file)
        XCTAssertTrue(next.dirty)
        let (view, recorder) = page(for: next)
        try await waitUntil { (try? await self.pageText(view)) == "one\ntyped" }
        try await waitUntil { recorder.dirty.last == true }
        XCTAssertEqual(disk, "one", "nothing is written until it is saved")

        next.saveEditorText()
        try await waitUntil { self.disk == "one\ntyped" }
        XCTAssertNil(FileDocument.draft(of: file))
    }

    /// The page's field turns every line end into a plain one, which isn't an edit.
    @MainActor
    func testAFileWithOtherLineEndsOpensUnedited() async throws {
        try write("one\r\ntwo\r\n")
        let document = FileDocument(url: file)
        let (view, recorder) = page(for: document)
        try await waitUntil { recorder.dirty.last == false }
        try await type("one\ntwo\nthree", in: view)
        try await waitUntil { document.dirty }
        try await type("one\ntwo\n", in: view)
        try await waitUntil { !document.dirty }
        XCTAssertNil(FileDocument.draft(of: file), "typed back, there is nothing to keep")
    }

    @MainActor
    func testTypingIsKeptWhileOtherFilesAreShown() {
        var document: FileDocument? = FileDocument(url: file)
        XCTAssertNil(FileDocument.draft(of: file))
        document?.edited("one two")
        document = nil

        // The same file by another way of writing its path.
        let same = dir.appendingPathComponent("sub/../notes.txt")
        XCTAssertEqual(FileDocument.draft(of: same), "one two")
        XCTAssertTrue(FileDocument.unsaved.contains(file.path))

        let next = FileDocument(url: file)
        XCTAssertTrue(next.dirty)
        XCTAssertFalse(next.changedOnDisk)
        XCTAssertEqual(next.text, "one")
        XCTAssertTrue(next.save("one two"))
        XCTAssertFalse(next.dirty)
        XCTAssertFalse(FileDocument.unsaved.contains(file.path))
        XCTAssertFalse(FileDocument(url: file).dirty)

        next.edited("one two three")
        next.revert()
        XCTAssertFalse(next.dirty)
        XCTAssertNil(FileDocument.draft(of: file), "a revert drops it")
    }

    /// An agent's change is never written over unseen: not after a look at another file, not twice.
    @MainActor
    func testAFileChangedMeanwhileIsNotWrittenOver() throws {
        FileDocument(url: file).edited("mine")
        try write("theirs")
        for _ in 0..<2 {
            let next = FileDocument(url: file)
            XCTAssertTrue(next.changedOnDisk)
            XCTAssertFalse(next.save("mine"))
            XCTAssertEqual(disk, "theirs")
            next.edited("mine, and more")
        }
        let last = FileDocument(url: file)
        XCTAssertTrue(last.save("mine, and more", overwrite: true))
        XCTAssertEqual(disk, "mine, and more")
        XCTAssertFalse(last.changedOnDisk)
        XCTAssertNil(FileDocument.draft(of: file))
    }

    /// The change was made a moment ago and nothing has told of it yet.
    @MainActor
    func testSavingLooksAtTheFileFirst() throws {
        let document = FileDocument(url: file)
        document.edited("mine")
        try write("theirs")
        XCTAssertFalse(document.save("mine"))
        XCTAssertTrue(document.changedOnDisk)
        XCTAssertEqual(disk, "theirs")

        // Put back as it was, or the same as what was typed: there is nothing to ask.
        try write("one")
        XCTAssertTrue(document.save("mine"))
        document.edited("ours")
        try write("ours")
        XCTAssertTrue(document.save("ours"))
        XCTAssertFalse(document.changedOnDisk)
    }

    @MainActor
    func testTypedBackToWhereItBeganTheNewerFileShows() throws {
        let document = FileDocument(url: file)
        document.edited("mine")
        try write("theirs")
        XCTAssertFalse(document.save("mine"))
        document.edited(nil)
        XCTAssertFalse(document.changedOnDisk)
        XCTAssertEqual(document.text, "theirs")
    }

    @MainActor
    func testTypingOutlivesItsFile() async throws {
        let folder = FolderFiles(root: dir)
        folder.follow(true, byDate: false)
        defer { folder.follow(false, byDate: false) }
        try await waitUntil { folder.rows.map(\.name) == ["notes.txt"] }
        FileDocument(url: file).edited("mine")
        try FileManager.default.removeItem(at: file)
        try write("another", to: "other.txt")
        try await waitUntil { folder.rows.map(\.name) == ["other.txt", "notes.txt"] }

        let next = FileDocument(url: file)
        XCTAssertNotNil(next.error)
        XCTAssertTrue(next.dirty)
        XCTAssertTrue(next.save("mine"))
        XCTAssertEqual(disk, "mine")
        XCTAssertNil(next.error)

        // Watched again: what an agent does to the new file is seen.
        try write("theirs")
        try await waitUntil { next.text == "theirs" }

        next.edited("mine")
        try FileManager.default.removeItem(at: file)
        next.revert()
        XCTAssertFalse(next.dirty)
        XCTAssertEqual(next.text, "")
    }

    @MainActor
    func testAFileThatIsNoTextIsNotWrittenOver() throws {
        let bytes = Data([0xFF, 0xFE, 0x00, 0xC3, 0x28])
        try bytes.write(to: file)
        let document = FileDocument(url: file)
        XCTAssertEqual(document.error, "Not a UTF-8 text file")
        document.edited("typed")
        XCTAssertFalse(document.save("typed"))
        XCTAssertEqual(try Data(contentsOf: file), bytes)
    }

    /// A file on another machine that can't be reached: nothing is saved, and nothing is lost.
    @MainActor
    func testAFileThatDidNotGetToItsMachineIsStillUnsaved() async throws {
        // Not a name ssh is ever started with.
        RemoteFiles.remember(file, host: "no host", path: "/srv/notes.txt", stamp: "")
        let document = FileDocument(url: file)
        document.edited("mine")
        XCTAssertFalse(document.save("mine"))
        XCTAssertTrue(document.saving)
        try await waitUntil { !document.saving }
        XCTAssertTrue(document.dirty)
        XCTAssertEqual(FileDocument.draft(of: file), "mine")
        XCTAssertEqual(disk, "one", "the copy stays what the machine has")
        let notice = try XCTUnwrap(Notices.shared.list.last { $0.title == "Couldn't save notes.txt on no host" })
        Notices.shared.dismiss(notice)
    }

    @MainActor
    private func type(_ text: String, in view: WKWebView) async throws {
        _ = try await view.evaluateJavaScript(try typing(text))
    }

    private func typing(_ text: String) throws -> String {
        let literal = String(decoding: try JSONSerialization.data(withJSONObject: [text]), as: UTF8.self)
        return """
            (function () { const input = document.getElementById('input');
              input.value = \(literal)[0]; input.dispatchEvent(new Event('input')); return true; })()
            """
    }

    @MainActor
    private func pageText(_ view: WKWebView) async throws -> String? {
        try await view.evaluateJavaScript("window.editor ? editor.text() : null") as? String
    }
}
