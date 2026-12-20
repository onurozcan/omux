import XCTest
@testable import omux
@testable import OmuxCore

/// Timing harnesses, skipped unless pointed at data: OMUX_PROFILE=<transcript.jsonl> swift test
/// -c release -Xswiftc -enable-testing --filter ProfileTests
final class ProfileTests: XCTestCase {
    /// How long a long conversation takes to load: the 4 MB tail is parsed off the main thread,
    /// then applied and encoded on it. 441 MB and 110 MB transcripts took 60 and 125 ms in all.
    @MainActor
    func testLoadOfALargeTranscript() async throws {
        guard let path = ProcessInfo.processInfo.environment["OMUX_PROFILE"] else { throw XCTSkip("set OMUX_PROFILE to a transcript path") }
        let url = URL(fileURLWithPath: path)
        let start = ContinuousClock.now
        let model = SessionTranscript(tab: TabItem(name: "profile"), provider: .claude, claudeFile: { url }, codexThread: { nil })
        var interval = Duration.zero, previous = start
        while !model.loaded && ContinuousClock.now - start < .seconds(30) {
            try await Task.sleep(for: .milliseconds(2))
            let now = ContinuousClock.now
            interval = max(interval, now - previous)
            previous = now
        }
        XCTAssertTrue(model.loaded)
        print("PROFILE total until loaded=\(ContinuousClock.now - start) blocks=\(model.blocks.count) longestMainActorInterval=\(interval)")
    }
}

extension ProfileTests {
    /// Opt in explicitly. Report timings and totals only, never paths or messages.
    func testLocalHistorySearch() async throws {
        guard ProcessInfo.processInfo.environment["OMUX_SEARCH_PROFILE"] == "1" else { throw XCTSkip("set OMUX_SEARCH_PROFILE=1") }
        let service = ConversationIndex()
        var usage = rusage()
        getrusage(RUSAGE_SELF, &usage)
        let initial = usage.ru_maxrss
        for query in [UUID().uuidString, UUID().uuidString, "project", "test"] {
            let start = ContinuousClock.now
            let progress = try await service.search(query)
            getrusage(RUSAGE_SELF, &usage)
            print("PROFILE search files=\(progress.checked) hits=\(progress.results.count) skipped=\(progress.skipped) time=\(ContinuousClock.now - start) peakGrowthMiB=\((usage.ru_maxrss - initial) >> 20)")
        }
    }
}
