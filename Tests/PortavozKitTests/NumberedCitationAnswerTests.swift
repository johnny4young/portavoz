@testable import ApplicationKit
import XCTest

final class NumberedCitationAnswerTests: XCTestCase {
    func testAcceptsValidDeduplicatedCitationsInFirstUseOrder() {
        let indexes = NumberedCitationAnswer.exactIndexes(
            in: "Budget was approved [2]. Timeline stays Friday [1] [2].",
            evidenceCount: 3)
        XCTAssertEqual(indexes, [1, 0])
    }

    func testRejectsZeroNegativeOrOutOfRangeEvidenceMarkers() {
        XCTAssertNil(NumberedCitationAnswer.exactIndexes(in: "Fact [1].", evidenceCount: 0))
        XCTAssertNil(NumberedCitationAnswer.exactIndexes(in: "Fact [1].", evidenceCount: -2))
        XCTAssertNil(NumberedCitationAnswer.exactIndexes(in: "Fact [0].", evidenceCount: 2))
        XCTAssertNil(NumberedCitationAnswer.exactIndexes(in: "Fact [3].", evidenceCount: 2))
        XCTAssertNil(NumberedCitationAnswer.exactIndexes(
            in: "Fact [99999999999999999999999999].",
            evidenceCount: 5))
    }

    func testRejectsStrayBracketsNestedBracketsAndUncitedSentences() {
        XCTAssertNil(NumberedCitationAnswer.exactIndexes(in: "Fact [[1]].", evidenceCount: 2))
        XCTAssertNil(NumberedCitationAnswer.exactIndexes(in: "Fact [1] with [note].", evidenceCount: 2))
        XCTAssertNil(NumberedCitationAnswer.exactIndexes(in: "Fact [1] trailing ].", evidenceCount: 2))
        XCTAssertNil(NumberedCitationAnswer.exactIndexes(
            in: "First sentence cited [1]. Second sentence has no citation.",
            evidenceCount: 2))
        XCTAssertNil(NumberedCitationAnswer.exactIndexes(in: "   ", evidenceCount: 2))
        XCTAssertNil(NumberedCitationAnswer.exactIndexes(in: "Plain answer without citations.", evidenceCount: 2))
    }
}
