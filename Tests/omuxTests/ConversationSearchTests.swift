import XCTest
import OmuxCore
@testable import omux

final class ConversationSearchTests: XCTestCase {
    private let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    private var index: ConversationIndex {
        ConversationIndex(claude: root.appendingPathComponent("claude"), codex: root, gemini: root)
    }
    override func tearDownWithError() throws {
        if FileManager.default.fileExists(atPath: root.path) { try FileManager.default.removeItem(at: root) }
    }

    @discardableResult
    private func write(_ path: String, _ contents: String) throws -> URL {
        let file = root.appendingPathComponent(path)
        try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        try contents.write(to: file, atomically: true, encoding: .utf8)
        return file
    }

    func testHistory() {
        XCTAssertEqual(ConversationMessage(record: ["message": ["role": "user", "content": "abc"]])?.text, "abc")
        XCTAssertEqual(ConversationMessage(record: ["payload": ["role": "assistant", "content": [["text": "def"]]]])?.text, "def")
        XCTAssertNil(ConversationMessage(record: ["message": ["role": "system", "content": "private"]]))
    }

    func testProvidersAndExcludedContent() async throws {
        let service = index
        let id = UUID().uuidString
        try write("claude/p/\(id).jsonl", """
        {"cwd":"/tmp","type":"user","message":{"role":"user","content":"Ticket 28"}}
        {"type":"assistant","message":{"role":"assistant","content":[{"type":"thinking","text":"private"},{"type":"text","text":"Ticket 28 ready"}]}}
        {"type":"user","message":{"role":"user","content":[{"type":"tool_result","text":"private"}]}}
        {"type":"user","isMeta":true,"message":{"role":"user","content":"private"}}
        {"type":"user","isSidechain":true,"message":{"role":"user","content":"private"}}
        """)
        try write("sessions/2026/12/rollout.jsonl", """
        {"type":"session_meta","payload":{"id":"\(id)","cwd":"/tmp"}}
        {"type":"response_item","payload":{"type":"message","role":"user","content":[{"type":"input_text","text":"# AGENTS.md instructions private"}]}}
        {"type":"response_item","payload":{"type":"message","role":"assistant","content":[{"type":"output_text","text":"Ticket 28 done"}]}}
        {"type":"event_msg","payload":{"type":"message","role":"user","content":"private"}}
        """)
        try write("archived_sessions/old.jsonl", """
        {"type":"session_meta","payload":{"id":"\(UUID())","cwd":"/tmp"}}
        {"type":"response_item","payload":{"type":"message","role":"user","content":"ticket 28"}}
        """)
        try write("projects.json", #"{"projects":{"/tmp":"test"}}"#)
        try write("tmp/test/chats/session-one.jsonl", """
        {"sessionId":"\(id)"}
        {"type":"user","content":"[Function Response: private"}
        {"type":"gemini","content":[{"text":"Ticket 28"},{"text":"private","thought":true}]}
        """)
        try write("tmp/test/chats/session-two.json", """
        {"sessionId":"\(UUID())","messages":[{"type":"user","content":"Ticket 28"}]}
        """)
        let hits = try await service.search("tiCket 28").results
        XCTAssertEqual(hits.count, 5)
        XCTAssertEqual(Set(hits.map(\.id)).count, 5)
        XCTAssertTrue(hits.allSatisfy { $0.source.folder == "/tmp" && $0.source.messages.isEmpty })
        let claude = try XCTUnwrap(hits.first(where: { $0.source.provider == .claude }))
        XCTAssertEqual(claude.after, " ready")
        XCTAssertFalse(claude.user)
        XCTAssertEqual(hits.filter(\.source.archived).count, 1)
        let hidden = try await service.search("private")
        XCTAssertTrue(hidden.results.isEmpty)
    }

    func testLiveSessionDeduplicatesFilesAndJumpFindsTheRightBlock() async throws {
        let id = UUID().uuidString, tab = UUID()
        try write("claude/p/\(id).jsonl", #"{"message":{"role":"user","content":"Old answer"}}"#)
        let live = SearchConversation(provider: .claude, session: id.lowercased(), folder: "Project", tab: tab,
                                      title: "Sample", messages: [.init(user: false, text: "New answer")])
        let remote = SearchConversation(provider: .claude, folder: "Remote", tab: UUID(), messages: [.init(user: true, text: "answer")])
        let service = index
        let matches = try await service.search("answer", open: [live, remote]).results
        XCTAssertEqual(matches.count, 2)
        let match = try XCTUnwrap(matches.first)
        XCTAssertEqual(match.before, "New ")
        let jump = ConversationJump(tab: tab, hit: match)
        XCTAssertEqual(jump.block(in: [.init(id: 0, kind: .assistant, text: "New answer"),
                                       .init(id: 1, kind: .user, text: "New answer"),
                                       .init(id: 2, kind: .assistant, text: "Another answer")]), 0)
        let older = try await service.search("old", open: [live]).results
        XCTAssertEqual(older.first?.source.tab, tab)
        XCTAssertEqual(older.first?.source.title, "Sample")
    }

    func testJumpFromDiskUsesTheSameWhitespaceAndPromptBoundariesAsTheTranscript() async throws {
        try write("claude/p/\(UUID()).jsonl", """
        {"type":"user","message":{"role":"user","content":"<system-reminder>private</system-reminder>  Find it  "}}
        {"type":"assistant","message":{"role":"assistant","content":[{"type":"text","text":"  Fieldstone 3  \\n"}]}}
        """)
        let service = index
        let replies = try await service.search("stone")
        let hit = try XCTUnwrap(replies.results.first)
        XCTAssertEqual(hit.source.title, "Find it")
        let jump = ConversationJump(tab: UUID(), hit: hit)
        XCTAssertEqual(jump.block(in: [.init(id: 1, kind: .assistant, text: "Fieldstone 3")]), 1)
        let hidden = try await service.search("private")
        XCTAssertTrue(hidden.results.isEmpty)
    }

    func testChunkBoundaryIncompleteFileAndInvalidation() async throws {
        let service = index
        let path = "claude/p/\(UUID()).jsonl"
        let long = String(repeating: "x", count: 1024 * 1024 - 3)
        let one = #"{"message":{"role":"user","content":"İstanbul 🚀"}}"#
        let file = try write(path, long + "\n" + one + "\n" + String(repeating: "y", count: 5 * 1024 * 1024) + "\n{")
        let results = try await service.search("🚀")
        XCTAssertEqual(results.skipped, 1)
        XCTAssertEqual(results.results.first?.term, "🚀")
        try write(path, #"{"message":{"role":"assistant","content":"replaced"}}"#)
        let updated = try await service.search("replaced")
        XCTAssertEqual(updated.results.count, 1)
        try FileManager.default.removeItem(at: file)
        let deleted = try await service.search("replaced")
        XCTAssertTrue(deleted.results.isEmpty)
    }

    func testCancel() async throws {
        let service = index
        try write("claude/p/\(UUID()).jsonl", #"{"message":{"role":"user","content":"test"}}"#)
        let task = Task {
            withUnsafeCurrentTask { $0?.cancel() }
            return try await service.search("test")
        }
        do { _ = try await task.value; XCTFail("Ignored cancellation") } catch is CancellationError {}
    }
}
