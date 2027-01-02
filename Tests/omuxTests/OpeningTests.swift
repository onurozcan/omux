import XCTest
@testable import omux
@testable import OmuxCore

/// A session opens at its newest words, however long its conversation is and however much was
/// written since it was last on the screen.
@MainActor
final class OpeningTests: XCTestCase {
    private var file = FileManager.default.temporaryDirectory

    override func setUp() async throws { file = FileManager.default.temporaryDirectory.appendingPathComponent("opening-\(UUID().uuidString).jsonl") }
    override func tearDown() async throws { try? FileManager.default.removeItem(at: file) }

    private func says(_ text: String) -> String {
        #"{"type":"assistant","timestamp":"2027-01-02T10:00:00.000Z","message":{"id":"\#(UUID().uuidString)","role":"assistant","content":[{"type":"text","text":"\#(text)"}]}}"#
    }

    /// A screenshot, as Claude Code puts one into its record: one line of megabytes.
    private func picture(_ megabytes: Double) -> String {
        #"{"type":"user","timestamp":"2027-01-02T10:00:00.000Z","message":{"role":"user","content":[{"type":"tool_result","tool_use_id":"t","content":[{"type":"image","source":{"type":"base64","media_type":"image/png","data":"\#(String(repeating: "A", count: Int(megabytes * 1_048_576)))"}}]}]}}"#
    }

    private func many(_ name: String, _ kilobytes: Int) -> [String] { (0..<kilobytes).map { says("\(name) \($0) " + String(repeating: "word ", count: 170)) } }

    private func write(_ lines: [String]) throws {
        let data = Data((lines.joined(separator: "\n") + "\n").utf8)
        guard FileManager.default.fileExists(atPath: file.path) else { return try data.write(to: file) }
        let handle = try FileHandle(forWritingTo: file)
        try handle.seekToEnd()
        try handle.write(contentsOf: data)
        try handle.close()
    }

    private func model() -> SessionTranscript { SessionTranscript(tab: TabItem(name: "t"), provider: .claude, claudeFile: { [file] in file }, codexThread: { nil }) }

    /// The place to begin at can lie inside a screenshot's record. No other record began within a
    /// megabyte, and the whole file was read from its first one: seconds, and then the oldest words.
    func testALongConversationIsReadFromNearItsEnd() async throws {
        let old = many("old", 2000), shot = picture(3), new = [picture(2.4)] + many("new", 20) + [says("the newest")]
        try write(old + [shot] + new)
        let before = UInt64(old.reduce(0) { $0 + $1.utf8.count + 1 })
        XCTAssertEqual(SessionTranscript.tailStart(file, keep: 4 << 20), before, "the record it lies in, from its beginning")
        XCTAssertEqual(SessionTranscript.tailStart(file, keep: 1 << 20), before + UInt64(shot.utf8.count) + 1)
        XCTAssertEqual(SessionTranscript.tailStart(file, keep: 64 << 20), 0, "a short one")
        let small = SessionTranscript.tailStart(file, keep: 6 << 20)
        XCTAssertTrue((1..<before).contains(small))
        let handle = try FileHandle(forReadingFrom: file)
        try handle.seek(toOffset: small - 1)
        XCTAssertEqual(try handle.read(upToCount: 2), Data("\n{".utf8), "a record begins there")
        try handle.close()

        let read = model()
        try await waitUntil { read.showsEnd }
        XCTAssertEqual(read.blocks.last?.text.contains("the newest"), true)
        XCTAssertFalse(read.blocks.contains { $0.text.contains("old 0 ") })
        XCTAssertTrue(read.truncated)
        read.pause()
        try Data(picture(5).utf8).write(to: file)
        XCTAssertEqual(SessionTranscript.tailStart(file, keep: 4 << 20), 0, "one record is all there is")
    }

    /// It was shown with its old end first, and then went down to the new one.
    func testWhatWasWrittenMeanwhileIsReadBeforeASessionIsShownAgain() async throws {
        try write(many("old", 10) + [says("the end")])
        let read = model()
        func end() -> String { read.blocks.last?.text.split(separator: "\n").last.map(String.init) ?? "" }
        try await waitUntil { read.showsEnd }
        XCTAssertEqual(end(), "the end")

        read.pause()
        try write([says("a little more")])
        read.resume()
        XCTAssertTrue(read.showsEnd, "a little is read at once")
        XCTAssertEqual(end(), "a little more")

        read.pause()
        try write(many("more", 600) + [says("much more")])
        read.resume()
        XCTAssertTrue(read.loaded)
        XCTAssertFalse(read.showsEnd, "what is there ends in the middle")
        try await waitUntil { read.showsEnd }
        XCTAssertEqual(end(), "much more")
        XCTAssertTrue(read.blocks.contains { $0.text.contains("old 0 ") })

        // So much that only its end is read.
        read.pause()
        try write(many("far", 5200) + [says("the newest")])
        let run = read.run, version = read.version
        read.resume()
        XCTAssertFalse(read.showsEnd)
        try await waitUntil { read.showsEnd }
        XCTAssertEqual(end(), "the newest")
        XCTAssertTrue(read.truncated)
        XCTAssertFalse(read.blocks.contains { $0.text.contains("old 0 ") })
        XCTAssertEqual(read.run, run)
        XCTAssertEqual(read.changes(since: version)?.full, true, "whoever has the words from before gets all of it")
        read.pause()
    }

    /// The pointer on a session's row: it is read by the time it is clicked, and not followed after that.
    func testASessionIsReadAheadAndThenLeftAlone() async throws {
        try write(many("old", 10) + [says("the end")])
        let tab = TabItem(name: "Fix login"), store = Store(testing: [TabGroup(name: "Studio", tabs: [tab])], runtime: [tab.id: TabRuntime(provider: .claude)])
        let read = TranscriptModels.shared.model(for: tab, provider: .claude, claudeFile: { [file] in file }, codexThread: { nil })
        read.pause()
        await TranscriptModels.shared.readAhead(tab.id, in: store)
        XCTAssertTrue(read.showsEnd)
        XCTAssertFalse(read.isCurrent, "nothing shows it")
        // Opened while it is being read, it stays open.
        try write(many("more", 600) + [says("much more")])
        let ahead = Task { await TranscriptModels.shared.readAhead(tab.id, in: store) }
        await Task.yield()
        TranscriptModels.shared.show(read)
        await ahead.value
        try await waitUntil { read.isCurrent }
        XCTAssertEqual(read.blocks.last?.text.contains("much more"), true)
        TranscriptModels.shared.hide(read)
        XCTAssertFalse(read.isCurrent)
    }
}
