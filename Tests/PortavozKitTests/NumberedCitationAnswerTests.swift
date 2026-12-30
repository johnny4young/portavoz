@testable import ApplicationKit
import XCTest

final class NumberedCitationAnswerTests: XCTestCase {
    func testReturnsEachCitedIndexOnceInFirstUseOrder() {
        XCTAssertEqual(
            NumberedCitationAnswer.exactIndexes(
                in: "Budget was approved [2]. Timeline stays Friday [1] [2].",
                evidenceCount: 3),
            [1, 0])
    }

    func testMarkersThatCannotIndexTheEvidenceAreRejected() {
        XCTAssertNil(NumberedCitationAnswer.exactIndexes(in: "Fact [1].", evidenceCount: 0))
        XCTAssertNil(NumberedCitationAnswer.exactIndexes(in: "Fact [0].", evidenceCount: 2))
        XCTAssertNil(NumberedCitationAnswer.exactIndexes(
            in: "Fact [99999999999999999999999999].", evidenceCount: 2))
    }

    func testBracketsOutsideAMarkerAreRejected() {
        for raw in ["Fact [[1]].", "Fact [1] with [note].", "Fact [1] trailing ]."] {
            XCTAssertNil(NumberedCitationAnswer.exactIndexes(in: raw, evidenceCount: 2), raw)
        }
    }
}
