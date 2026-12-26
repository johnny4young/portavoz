import PortavozCore
import XCTest

final class TranscriptWordAlignmentTests: XCTestCase {
    func testEmptyInputsReturnEmptyShares() {
        XCTAssertEqual(TranscriptWordAlignment.rawShares("", of: []), [])
        XCTAssertEqual(TranscriptWordAlignment.rawShares("hello world", of: []), [])
        XCTAssertEqual(TranscriptWordAlignment.rawShares("", of: ["a", "b"]), ["", ""])
    }

    func testSinglePieceReceivesFullNormalizedRawString() {
        XCTAssertEqual(
            TranscriptWordAlignment.rawShares("hello   world", of: ["hello world"]),
            ["hello world"])
    }

    func testMultiWordVocabularyRewritesAlignWithTheirOutputPiece() {
        // Rewrite at the start of the first piece.
        XCTAssertEqual(
            TranscriptWordAlignment.rawShares(
                "fast api works well today",
                of: ["FastAPI works", "well today"]),
            ["fast api works", "well today"])

        // Rewrite right across the cut at the end of the first piece.
        XCTAssertEqual(
            TranscriptWordAlignment.rawShares(
                "we use fast api in production",
                of: ["we use FastAPI", "in production"]),
            ["we use fast api", "in production"])

        // Rewrite at the end of the final piece.
        XCTAssertEqual(
            TranscriptWordAlignment.rawShares(
                "deploy to cloud flare pages",
                of: ["deploy to", "Cloudflare Pages"]),
            ["deploy to", "cloud flare pages"])
    }

    func testRepeatedWordsPreserveMonotonicNonOverlappingPartition() {
        let shares = TranscriptWordAlignment.rawShares(
            "yes yes we ship yes",
            of: ["yes yes", "we ship yes"])
        XCTAssertEqual(shares, ["yes yes", "we ship yes"])
    }
}
