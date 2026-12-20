import XCTest
@testable import omux

final class HomeLayoutTests: XCTestCase {
    func testMoveAcrossColumnsAndResize() throws {
        var layout = HomeLayout()
        layout.place(.today, in: .left, before: .working)
        layout.place(.waiting, in: .top)
        layout.place(.week, in: .bottom, before: .tools)
        layout.split = 0.42
        XCTAssertEqual(layout.zones[.left]?.first, .today)
        XCTAssertEqual(layout.zones[.bottom], [.week, .tools])
        XCTAssertEqual(layout.zones[.top], [.waiting])
        XCTAssertEqual(layout.zones.values.flatMap { $0 }.count, HomeWidget.allCases.count)
        XCTAssertEqual(HomeLayout.load(try JSONEncoder().encode(layout)), layout)
    }

    func testHideAndRestore() {
        var layout = HomeLayout()
        layout.place(.todos, in: nil)
        XCTAssertEqual(layout.hidden, [.todos])
        layout.place(.todos, in: .left, before: .workflows)
        XCTAssertEqual(layout, HomeLayout())
        layout.place(.todos, in: .left, before: .todos)
        XCTAssertEqual(layout, HomeLayout())
    }

    func testHitTesting() {
        let layout = HomeLayout()
        let zones: [HomeZone: CGRect] = [.right: CGRect(x: 320, y: 50, width: 300, height: 255),
                                         .top: CGRect(x: 0, y: 0, width: 620, height: 36)]
        let cards: [HomeWidget: CGRect] = [.today: CGRect(x: 320, y: 50, width: 300, height: 100),
                                           .week: CGRect(x: 320, y: 160, width: 300, height: 100)]
        XCTAssertEqual(layout.destination(CGPoint(x: 340, y: 126), zones: zones, cards: cards)?.1, .week)
        XCTAssertEqual(layout.destination(CGPoint(x: 330, y: 14), zones: zones, cards: cards)?.0, .top)
        XCTAssertNil(layout.destination(CGPoint(x: 820, y: 200), zones: zones, cards: cards))
    }

    func testInvalidLayoutFallsBack() throws {
        var layout = HomeLayout()
        layout.zones[.top] = [.todos]
        XCTAssertEqual(HomeLayout.load(try JSONEncoder().encode(layout)), HomeLayout())
        XCTAssertEqual(HomeLayout.load(Data("oops".utf8)), HomeLayout())
    }
}
