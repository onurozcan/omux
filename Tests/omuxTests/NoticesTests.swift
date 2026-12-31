import XCTest
@testable import omux
@testable import OmuxCore

@MainActor
final class NoticesTests: XCTestCase {
    func testResultsGoAwayAndErrorsStay() async throws {
        let notices = Notices(resultLifetime: .milliseconds(50))
        notices.post("Pushed", detail: "", isError: false)
        notices.post("Couldn't push", detail: "rejected\n", isError: true)
        XCTAssertEqual(notices.list.count, 2)
        XCTAssertEqual(notices.list.last?.detail, "rejected")
        try await Task.sleep(for: .milliseconds(300))
        XCTAssertEqual(notices.list.map(\.title), ["Couldn't push"])
    }

    /// A fourth notice pushed the oldest out of view, also when that was an error.
    func testErrorsAreShownBeforeResults() {
        let notices = Notices()
        for (title, isError) in [("a", true), ("b", false), ("c", false), ("d", false), ("e", true), ("f", false)] {
            notices.post(title, detail: "", isError: isError)
        }
        XCTAssertEqual(notices.shown.map(\.title), ["a", "e", "f"])
        for title in ["g", "h"] { notices.post(title, detail: "", isError: true) }
        XCTAssertEqual(notices.shown.map(\.title), ["e", "g", "h"])
        notices.dismiss(notices.shown[0])
        XCTAssertEqual(notices.shown.map(\.title), ["a", "g", "h"], "the one that waited comes back")
        notices.list.filter(\.isError).forEach(notices.dismiss)
        XCTAssertEqual(notices.shown.map(\.title), ["c", "d", "f"])
    }

    func testSameErrorDoesNotStack() {
        let notices = Notices()
        notices.post("Couldn't push", detail: "rejected", isError: true)
        notices.post("Couldn't push", detail: "rejected", isError: true)
        XCTAssertEqual(notices.list.count, 1)
        notices.dismiss(notices.list[0])
        XCTAssertTrue(notices.list.isEmpty)
    }
}
