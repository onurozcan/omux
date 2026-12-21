import XCTest
@testable import OmuxCore

final class ProjectHistoryTests: XCTestCase {
    private let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    private var history: ProjectHistory {
        ProjectHistory(claude: root.appendingPathComponent("claude"), codex: root.appendingPathComponent("codex"),
                       gemini: root.appendingPathComponent("gemini"))
    }

    override func tearDownWithError() throws {
        if FileManager.default.fileExists(atPath: root.path) { try FileManager.default.removeItem(at: root) }
    }

    private func write(_ path: String, _ content: String) throws {
        let file = root.appendingPathComponent(path)
        try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data(content.utf8).write(to: file, options: .atomic)
    }

    func testClaudeScopesByCwdAndRefreshesSubagents() async throws {
        let project = "/studio/a-b", directory = "claude/" + ClaudePaths.projectFolder(for: project)
        try write(directory + "/other.jsonl", """
        {"type":"user","cwd":"/studio/a/b","timestamp":"2026-10-01T12:00:00Z"}
        """)
        try write(directory + "/main.jsonl", """
        {"type":"user","cwd":"/studio/a-b","timestamp":"2026-10-01T12:00:00Z"}
        {"type":"assistant","timestamp":"2026-10-01T12:04:00Z","message":{"id":"a","usage":{"input_tokens":10,"output_tokens":4}}}
        {"type":"assistant","timestamp":"2026-10-01T12:04:00Z","message":{"id":"a","usage":{"input_tokens":10,"output_tokens":4}}}
        """)
        let reader = history
        let sessions = try await reader.sessions(in: project + "/")
        XCTAssertEqual(sessions.map(\.id), ["main"])
        XCTAssertEqual(sessions.first?.spans.first?.duration, 240)
        XCTAssertEqual(sessions.first?.tokens.first?.tokens.total, 14)
        try write(directory + "/main/subagents/child.jsonl", """
        {"type":"assistant","timestamp":"2026-10-01T12:01:00Z","message":{"id":"b","usage":{"cache_read_input_tokens":3}}}
        """)
        let updated = try await reader.sessions(in: project)
        XCTAssertEqual(updated.first?.tokens.first?.tokens.total, 17)
        let other = try await reader.sessions(in: "/studio/a/b")
        XCTAssertEqual(other.map(\.id), ["other"])
    }

    func testCodexCountsCumulativeDeltasAndCompactionOnce() async throws {
        try write("codex/sessions/2026/10/01/rollout.jsonl", """
        {"type":"session_meta","payload":{"id":"c","cwd":"/studio"}}
        {"type":"event_msg","timestamp":"2026-10-01T12:00:00.000Z","payload":{"type":"task_started"}}
        {"type":"event_msg","timestamp":"2026-10-01T12:05:00Z","payload":{"type":"token_count","info":{"total_token_usage":{"input_tokens":10,"cached_input_tokens":4,"output_tokens":6,"reasoning_output_tokens":3,"total_tokens":16}}}}
        {"type":"event_msg","timestamp":"2026-10-01T12:05:00Z","payload":{"type":"token_count","info":{"total_token_usage":{"input_tokens":10,"cached_input_tokens":4,"output_tokens":6,"total_tokens":16}}}}
        {"type":"event_msg","timestamp":"2026-10-03T12:00:00Z","payload":{"type":"token_count","info":{"total_token_usage":{"input_tokens":20,"cached_input_tokens":9,"output_tokens":9,"total_tokens":29}}}}
        {"type":"event_msg","timestamp":"2026-10-03T12:01:00Z","payload":{"type":"token_count","info":{"total_token_usage":{"total_tokens":5},"last_token_usage":{"input_tokens":2,"output_tokens":1}}}}
        """)
        try write("codex/archived_sessions/other.jsonl", """
        {"type":"session_meta","payload":{"id":"other","cwd":"/studio/sub"}}
        {"type":"response_item","timestamp":"2026-10-01T12:00:00Z","payload":{"type":"message","role":"user"}}
        """)
        let reader = history
        let sessions = try await reader.sessions(in: "/studio")
        XCTAssertEqual(sessions.map(\.id), ["c"])
        XCTAssertEqual(sessions.first?.spans.map(\.duration), [300, 60])
        XCTAssertEqual(sessions.first?.tokens.map(\.tokens.total), [16, 16])
        XCTAssertEqual(sessions.first?.tokens.first?.tokens, WorkTokens(input: 6, output: 6, cacheRead: 4))
        let sub = try await reader.sessions(in: "/studio/sub")
        XCTAssertEqual(sub.map(\.id), ["other"])
        XCTAssertEqual(sub.first?.tokens.isEmpty, true)
        try write("codex/sessions/2026/10/01/rollout.jsonl", """
        {"type":"session_meta","payload":{"id":"c","cwd":"/studio"}}
        {"type":"event_msg","timestamp":"2026-10-01T12:00:00Z","payload":{"type":"token_count","info":{"total_token_usage":{"total_tokens":10}}}}
        """)
        let refreshed = try await reader.sessions(in: "/studio")
        XCTAssertEqual(refreshed.first?.tokens.first?.tokens.total, 10)
    }

    func testAppendedCodexFileKeepsTheCapturedPrefixUntilRefresh() async throws {
        let path = "codex/sessions/active.jsonl"
        try write(path, """
        {"type":"session_meta","payload":{"id":"active","cwd":"/second"}}
        {"type":"event_msg","timestamp":"2026-10-01T12:00:00Z","payload":{"type":"token_count","info":{"total_token_usage":{"total_tokens":10}}}}

        """)
        let reader = history
        // Index the second project's file, then grow it before the body is read.
        _ = try await reader.sessions(in: "/first")
        let handle = try FileHandle(forWritingTo: root.appendingPathComponent(path))
        try handle.seekToEnd()
        try handle.write(contentsOf: Data("""
        {"type":"event_msg","timestamp":"2026-10-01T12:01:00Z","payload":{"type":"token_count","info":{"total_token_usage":{"total_tokens":20}}}}
        """.utf8))
        try handle.close()
        let snapshot = try await reader.sessions(in: "/second")
        XCTAssertEqual(snapshot.first?.tokens.first?.tokens.total, 10)
        let refreshed = try await reader.sessions(in: "/second")
        XCTAssertEqual(refreshed.first?.tokens.first?.tokens.total, 20)
        try FileManager.default.removeItem(at: root.appendingPathComponent(path))
        let removed = try await reader.sessions(in: "/second")
        XCTAssertTrue(removed.isEmpty)
    }

    func testCodexHeaderAcceptsOneMiBAndSkipsLongerLines() async throws {
        let suffix = #""}}"#
        for extra in [0, 1] {
            let prefix = #"{"type":"session_meta","payload":{"id":"c\#(extra)","cwd":"/studio","instructions":""#
            let count = 1024 * 1024 + extra - prefix.utf8.count - suffix.utf8.count
            let header = prefix + String(repeating: "x", count: count) + suffix
            try write("codex/sessions/large-\(extra).jsonl", """
            \(header)
            {"type":"event_msg","timestamp":"2026-10-01T12:00:00Z","payload":{"type":"token_count","info":{"total_token_usage":{"total_tokens":\(10 + extra)}}}}
            """)
        }
        let result = try await history.sessions(in: "/studio")
        XCTAssertEqual(result.compactMap { $0.tokens.first?.tokens.total }, [10])
    }

    func testGeminiRegistryAndBothChatFormats() async throws {
        try write("gemini/projects.json", #"{"projects":{"/studio":"studio","/other":"other"}}"#)
        try write("gemini/tmp/studio/chats/session-one.jsonl", """
        {"sessionId":"one"}
        {"type":"user","timestamp":"2026-10-01T12:00:00Z"}
        {"type":"gemini","id":"reply","timestamp":"2026-10-01T12:04:00Z","tokens":{"input":100,"cached":45,"output":12,"thoughts":3,"total":115}}
        {"type":"gemini","id":"reply","timestamp":"2026-10-01T12:04:00Z","tokens":{"input":100,"cached":45,"output":12,"thoughts":3,"total":115}}
        """)
        try write("gemini/tmp/studio/chats/session-two.json", """
        {"sessionId":"two","messages":[{"type":"gemini","timestamp":"2026-09-01T12:04:00Z","tokens":{"total":7}}]}
        """)
        let sessions = try await history.sessions(in: "/studio")
        XCTAssertEqual(sessions.map(\.id), ["one", "two"])
        XCTAssertEqual(sessions.compactMap { $0.tokens.first?.tokens.total }, [115, 7])
        XCTAssertEqual(sessions.first?.tokens.first?.tokens.cacheRead, 45)
    }

    func testIgnoresSymlinksAndUnattributedSessions() async throws {
        try write("outside.jsonl", """
        {"type":"session_meta","payload":{"id":"c","cwd":"/studio"}}
        {"type":"event_msg","timestamp":"2026-10-01T12:00:00Z","payload":{"type":"task_started"}}
        """)
        try write("codex/sessions/missing.jsonl", #"{"type":"session_meta","payload":{"id":"unknown"}}"#)
        try FileManager.default.createSymbolicLink(at: root.appendingPathComponent("codex/sessions/link.jsonl"),
                                                  withDestinationURL: root.appendingPathComponent("outside.jsonl"))
        let sessions = try await history.sessions(in: "/studio")
        XCTAssertTrue(sessions.isEmpty)
    }
}
