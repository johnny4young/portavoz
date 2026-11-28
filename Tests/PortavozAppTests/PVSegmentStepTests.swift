import SwiftUI
import XCTest
@testable import portavoz_app

final class PVSegmentStepTests: XCTestCase {
    private let values = ["week", "month", "year"]

    func testArrowsStepOneSegmentAndStopAtTheEnds() {
        XCTAssertEqual(target("week", .right), "month")
        XCTAssertEqual(target("month", .left), "week")
        XCTAssertEqual(target("month", .down), "year", "down steps forward in a vertical row")
        XCTAssertEqual(target("month", .up), "week")
        XCTAssertNil(target("year", .right), "the last segment stays selected")
        XCTAssertNil(target("week", .left))
    }

    func testRightToLeftFlipsTheHorizontalArrows() {
        XCTAssertEqual(target("week", .left, .rightToLeft), "month")
        XCTAssertEqual(target("month", .right, .rightToLeft), "week")
        XCTAssertEqual(target("week", .down, .rightToLeft), "month")
    }

    func testASelectionOutsideTheRowStartsAtTheFirstSegment() {
        XCTAssertEqual(target("day", .right), "week")
    }

    private func target(
        _ current: String, _ direction: MoveCommandDirection, _ layout: LayoutDirection = .leftToRight
    ) -> String? {
        PVSegmentStep.target(from: current, in: values, direction: direction, layoutDirection: layout)
    }
}
