import Foundation
import XCTest
@testable import omux
import OmuxCore

final class ProjectMetricsTests: XCTestCase {
    func testOverlappingWorkCountsOnceAndDatesRespectProjectPeriods() throws {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(secondsFromGMT: 0)!
        calendar.firstWeekday = 2
        let today = calendar.date(from: DateComponents(year: 2026, month: 12, day: 16))!
        let yesterday = today.addingTimeInterval(-86400)
        let earlier = today.addingTimeInterval(-10 * 86400)
        let old = today.addingTimeInterval(-60 * 86400)
        func log(_ agent: String, _ start: TimeInterval, _ end: TimeInterval, _ day: Date, _ tokens: Int?) -> ProjectHistorySession {
            let span = WorkSpan(start: day.addingTimeInterval(start), end: day.addingTimeInterval(end))
            var usage = WorkTokens()
            usage.input = tokens ?? 0
            return ProjectHistorySession(id: UUID().uuidString, provider: agent, spans: [span],
                                         tokens: tokens == nil ? [] : [WorkTokenDay(day: day, tokens: usage)])
        }
        let logs = [log("claude", 0, 3600, today, 100), log("codex", 1800, 5400, today, 120),
                    log("codex", 10, 1810, today, 50), log("gemini", 0, 600, yesterday, nil),
                    log("gemini", 0, 60, earlier, nil), log("claude", 0, 60, old, 80)]
        let history = [ProjectGitDay(date: yesterday, commits: 1, added: 20, deleted: 3),
                       ProjectGitDay(date: old, commits: 2, added: 5, deleted: 1)]
        let metrics = ProjectMetrics(sessions: logs, git: history, now: today.addingTimeInterval(7000), calendar: calendar)
        let day = try XCTUnwrap(metrics.periods[.today])
        XCTAssertEqual(day.usage.seconds, 5400)
        XCTAssertEqual(day.usage.sessions, 3)
        XCTAssertEqual(day.usage.tokens, 270)
        XCTAssertEqual(day.providers["codex"]?.seconds, 5390)
        XCTAssertEqual(day.commits, 0)
        let week = try XCTUnwrap(metrics.periods[.week])
        XCTAssertEqual(week.usage.seconds, 6000)
        XCTAssertEqual(week.commits, 1)
        XCTAssertEqual(week.added, 20)
        XCTAssertEqual(week.deleted, 3)
        XCTAssertNil(week.providers["gemini"]?.tokens)
        XCTAssertEqual(metrics.periods[.month]?.usage.seconds, 6060)
        XCTAssertEqual(metrics.periods[.recent]?.days, 3)
        XCTAssertEqual(metrics.periods[.all]?.usage.seconds, 6120)
        XCTAssertEqual(metrics.periods[.all]?.usage.tokens, 350)
        XCTAssertEqual(metrics.periods[.all]?.commits, 3)
        XCTAssertEqual(metrics.calendarDays.count, 365)
        XCTAssertEqual(metrics.calendarDays.last?.seconds, 5400)
    }

    func testMidnightDoesNotDuplicateTimeOrDropAnActiveSession() {
        let today = Calendar.current.startOfDay(for: Date())
        let span = WorkSpan(start: today.addingTimeInterval(-120), end: today.addingTimeInterval(180))
        let log = ProjectHistorySession(id: "a", provider: "gemini", spans: [span], tokens: [])
        let snapshot = ProjectMetrics(sessions: [log], git: nil, now: today.addingTimeInterval(3600))
        XCTAssertFalse(snapshot.hasGit)
        XCTAssertTrue(snapshot.hasHistory)
        XCTAssertEqual(snapshot.periods[.today]?.usage.seconds, 180)
        XCTAssertEqual(snapshot.periods[.today]?.usage.sessions, 1)
        XCTAssertNil(snapshot.periods[.today]?.usage.tokens)
        XCTAssertEqual(snapshot.periods[.all]?.usage.seconds, 300)
        XCTAssertEqual(snapshot.periods[.all]?.days, 2)
    }

    private actor Requests {
        var folders = [String]()
        func fetch(_ path: String, at time: Date) -> ProjectMetrics {
            folders.append(path)
            return ProjectMetrics(sessions: [], git: [], now: time)
        }
    }

    func testProjectSwitchesReuseSnapshotsAndCancelBeforeReading() async throws {
        let now = Calendar.current.startOfDay(for: Date()).addingTimeInterval(4000)
        let requests = Requests()
        let cache = ProjectMetricsCache { path in await requests.fetch(path, at: now) }
        let cancelled = Task { try await cache.snapshot(in: "passing", now: now) }
        cancelled.cancel()
        do { _ = try await cancelled.value; XCTFail("Cancelled request completed") } catch is CancellationError {}
        _ = try await cache.snapshot(in: "one", now: now)
        _ = try await cache.snapshot(in: "two", now: now)
        let start = ContinuousClock.now
        for i in 0..<100 {
            _ = try await cache.snapshot(in: i.isMultiple(of: 2) ? "one" : "two", now: now)
        }
        print("100 cached project switches in \(ContinuousClock.now - start)")
        _ = try await cache.snapshot(in: "one", now: now.addingTimeInterval(100))
        _ = try await cache.snapshot(in: "two", refresh: true, now: now)
        let folders = await requests.folders
        XCTAssertEqual(folders, ["one", "two", "one", "two"])
    }

    func testConcurrentRefreshesShareOneScan() async throws {
        let requests = Requests()
        let cache = ProjectMetricsCache { path in
            try await Task.sleep(for: .milliseconds(100))
            return await requests.fetch(path, at: Date())
        }
        async let overview = cache.snapshot(in: "studio", refresh: true)
        async let activity = cache.snapshot(in: "studio", refresh: true)
        let results = try await (overview, activity)
        XCTAssertEqual(results.0.updated, results.1.updated)
        let folders = await requests.folders
        XCTAssertEqual(folders, ["studio"])
    }

    func testAggregatingExtremeTokenCountsDoesNotWrap() {
        var usage = ProjectMetrics.Usage()
        usage.addTokens(Int.max)
        usage.addTokens(1)
        XCTAssertEqual(usage.tokens, Int.max)
    }

    func testNotePreviewIsBoundedAndDoesNotFollowSymlinks() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let url = root.appendingPathComponent("note")
        let link = root.appendingPathComponent("alias")
        try String(repeating: "a", count: 10000).write(to: url, atomically: true, encoding: .utf8)
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: url)
        let preview = await ProjectNoteExcerpt.read(url)
        XCTAssertEqual(preview.count, 280)
        let skipped = await ProjectNoteExcerpt.read(link)
        XCTAssertEqual(skipped, "")
    }
}
