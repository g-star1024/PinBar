import XCTest
@testable import PinBar

final class HomeGridLayoutTests: XCTestCase {
    func testCollapsedAlwaysShowsAtMostTwoRows() {
        XCTAssertEqual(HomeGridLayout.visibleCount(total: 20, columns: 4, expanded: false), 8)
        XCTAssertEqual(HomeGridLayout.visibleCount(total: 20, columns: 6, expanded: false), 12)
        XCTAssertEqual(HomeGridLayout.visibleCount(total: 5, columns: 4, expanded: false), 5)
    }

    func testExpandedShowsEverything() {
        XCTAssertEqual(HomeGridLayout.visibleCount(total: 20, columns: 4, expanded: true), 20)
        XCTAssertEqual(HomeGridLayout.visibleCount(total: 9, columns: 4, expanded: true), 9)
    }

    func testExpansionAvailabilityUsesActualRowCount() {
        XCTAssertFalse(HomeGridLayout.canExpand(total: 8, columns: 4))
        XCTAssertTrue(HomeGridLayout.canExpand(total: 9, columns: 4))
        XCTAssertFalse(HomeGridLayout.canExpand(total: 0, columns: 4))
    }

    func testInvalidColumnCountDoesNotDivideByZero() {
        XCTAssertEqual(HomeGridLayout.visibleCount(total: 10, columns: 0, expanded: false), 2)
        XCTAssertFalse(HomeGridLayout.canExpand(total: 2, columns: 0))
    }
}
