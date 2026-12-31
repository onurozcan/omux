import XCTest

extension XCTestCase {
    /// Waits until `condition` holds, at most ten seconds: the Mac can have more to do than this test.
    @MainActor
    func waitUntil(_ what: String = "Timed out", file: StaticString = #filePath, line: UInt = #line,
                   _ condition: () async -> Bool) async throws {
        let end = ContinuousClock.now + .seconds(10)
        while await !condition() {
            guard ContinuousClock.now < end else { return XCTFail(what, file: file, line: line) }
            try await Task.sleep(for: .milliseconds(20))
        }
    }
}
