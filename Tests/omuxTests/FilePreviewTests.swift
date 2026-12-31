import PDFKit
import SwiftUI
import XCTest
@testable import omux
@testable import OmuxCore

final class FilePreviewTests: XCTestCase {
    /// Whether the preview built for `url` holds `marker`, i.e. shows the file as text.
    @MainActor
    private func shows(_ marker: String, for url: URL) -> Bool {
        var out = ""
        dump(FilePreview(url: url).content(editingMarkdown: false), to: &out, maxDepth: 60)
        return out.contains(marker)
    }

    /// A symlink is a few bytes itself; read through it, a big log froze the window for seconds.
    @MainActor
    func testTextLimitAppliesToWhatALinkPointsAt() throws {
        let fm = FileManager.default
        let dir = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try fm.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: dir) }
        let small = dir.appendingPathComponent("small.log"), big = dir.appendingPathComponent("big.log")
        try "small-marker\n".write(to: small, atomically: true, encoding: .utf8)
        try ("big-marker\n" + String(repeating: "x", count: 1_100_000)).write(to: big, atomically: true, encoding: .utf8)
        let smallLink = dir.appendingPathComponent("small-link.log"), bigLink = dir.appendingPathComponent("big-link.log")
        try fm.createSymbolicLink(at: smallLink, withDestinationURL: small)
        try fm.createSymbolicLink(at: bigLink, withDestinationURL: big)

        // Small text opens in the editor, which reads the file when shown, not when built.
        XCTAssertTrue(FilePreview.previewsAsText(small))
        XCTAssertTrue(FilePreview.previewsAsText(smallLink))
        XCTAssertFalse(FilePreview.previewsAsText(big))
        XCTAssertFalse(FilePreview.previewsAsText(bigLink))
        XCTAssertFalse(shows("big-marker", for: big))
        XCTAssertFalse(shows("big-marker", for: bigLink))
    }

    /// Typing that isn't saved is found in the editor, also when the file has grown too large for
    /// it since, or is gone.
    @MainActor
    func testAFileWithTypingInItStaysInTheEditor() throws {
        let file = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".md")
        try "small".write(to: file, atomically: true, encoding: .utf8)
        defer { try? FileManager.default.removeItem(at: file) }
        FileDocument(url: file).edited("typed")
        try String(repeating: "x", count: 1_100_000).write(to: file, atomically: true, encoding: .utf8)
        XCTAssertTrue(shows("- wrap: ", for: file))
        try FileManager.default.removeItem(at: file)
        XCTAssertTrue(shows("- wrap: ", for: file))
        FileDocument(url: file).revert()
        XCTAssertFalse(shows("- wrap: ", for: file))
    }

    /// What the preview of `url` is made of, in a window that is never shown.
    @MainActor
    private func open(_ url: URL) -> NSWindow {
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 300, height: 400), styleMask: [.borderless], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = NSHostingView(rootView: FilePreview(url: url))
        window.contentView?.layoutSubtreeIfNeeded()
        return window
    }

    @MainActor
    private func find<T: NSView>(_ kind: T.Type, in view: NSView?) -> T? {
        view as? T ?? view?.subviews.lazy.compactMap { self.find(kind, in: $0) }.first
    }

    private func pdf(pages: Int) -> Data {
        let data = NSMutableData()
        var box = CGRect(x: 0, y: 0, width: 400, height: 600)
        let context = CGContext(consumer: CGDataConsumer(data: data)!, mediaBox: &box, nil)!
        for _ in 0..<pages { context.beginPDFPage(nil); context.endPDFPage() }
        context.closePDF()
        return data as Data
    }

    /// The preview kept the old document until the file was closed and opened again.
    @MainActor
    func testAPDFWrittenAnewIsShownAtTheSamePlace() async throws {
        let file = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".pdf")
        defer { try? FileManager.default.removeItem(at: file) }
        try pdf(pages: 9).write(to: file)
        let window = open(file)
        defer { window.close() }
        let view = try XCTUnwrap(find(PDFView.self, in: window.contentView))
        let first = try XCTUnwrap(view.document)
        XCTAssertEqual(first.pageCount, 9)
        view.go(to: PDFDestination(page: try XCTUnwrap(first.page(at: 4)), at: CGPoint(x: 0, y: 430)))
        // Past the first look: what is there on opening isn't a change.
        try await Task.sleep(for: .milliseconds(500))
        XCTAssertIdentical(view.document, first)

        try pdf(pages: 8).write(to: file)
        try await waitUntil("still the old one") { view.document?.pageCount == 8 }
        let place = try XCTUnwrap(view.currentDestination), page = try XCTUnwrap(place.page)
        XCTAssertEqual(view.document?.index(for: page), 4)
        XCTAssertEqual(place.point.y, 430, accuracy: 2)

        // One that can't be read leaves the last one that could, and so does none at all.
        let good = view.document
        try Data("%PDF-1.4".utf8).write(to: file)
        try await Task.sleep(for: .seconds(3))
        XCTAssertIdentical(view.document, good)
        try FileManager.default.removeItem(at: file)
        try await Task.sleep(for: .seconds(3))
        XCTAssertIdentical(view.document, good)
        // It got shorter than the place in it.
        try pdf(pages: 2).write(to: file)
        try await waitUntil("not read again") { view.document?.pageCount == 2 }
        XCTAssertEqual(view.currentDestination?.page.flatMap { view.document?.index(for: $0) }, 1)
    }

    /// Changed in another app, a copy of a file on another machine wouldn't get back there.
    @MainActor
    func testACopyIsNotOfferedToOtherApps() throws {
        let file = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".pdf")
        try pdf(pages: 1).write(to: file)
        defer { try? FileManager.default.removeItem(at: file) }
        func offers(_ name: String) -> Bool {
            var out = ""
            dump(FilePreview(url: file) {}.body, to: &out)
            return out.contains(name)
        }
        for name in ["Open with Default App", "Reveal in Finder", "Close the file"] { XCTAssertTrue(offers(name), name) }
        RemoteFiles.remember(file, host: "elsewhere", path: "/a.pdf", stamp: "")
        for name in ["Open with Default App", "Reveal in Finder"] { XCTAssertFalse(offers(name), name) }
        XCTAssertTrue(offers("Close the file"))
    }

    /// Markdown had no limit: a 2 MB changelog froze the window for 45 s.
    @MainActor
    func testMarkdownHasTheTextLimit() throws {
        let fm = FileManager.default
        let dir = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try fm.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: dir) }
        let small = dir.appendingPathComponent("README.md"), big = dir.appendingPathComponent("CHANGELOG.md")
        try "# small-marker\n".write(to: small, atomically: true, encoding: .utf8)
        try ("# big-marker\n" + String(repeating: "- item\n", count: 160_000)).write(to: big, atomically: true, encoding: .utf8)

        // Read when it is shown, off the main thread, so what is built holds the file, not its text.
        XCTAssertTrue(FilePreview.previewsAsMarkdown(small))
        XCTAssertFalse(FilePreview.previewsAsMarkdown(big))
        XCTAssertFalse(shows("big-marker", for: big))
    }
}
