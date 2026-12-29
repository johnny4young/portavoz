import PortavozCore
import XCTest

final class TranscriptWordAlignmentTests: XCTestCase {
    func testAWordRewrittenAfterTheCutKeepsItsRawSpellingOnThatPiece() {
        XCTAssertEqual(
            TranscriptWordAlignment.rawShares(
                "deploy to cloud flare pages", of: ["deploy to", "Cloudflare pages"]),
            ["deploy to", "cloud flare pages"])
    }

    func testRepeatedWordsStayWithTheirOwnPiece() {
        XCTAssertEqual(
            TranscriptWordAlignment.rawShares("yes yes we ship yes", of: ["yes yes", "we ship yes"]),
            ["yes yes", "we ship yes"])
    }
}
