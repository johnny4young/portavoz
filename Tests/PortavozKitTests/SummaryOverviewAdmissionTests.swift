@testable import IntelligenceKit
import XCTest

final class SummaryOverviewAdmissionTests: XCTestCase {
    func testRemovesSentencesRepeatedInBulletsWhileKeepingContext() {
        let overview = "The team reviewed Q4 roadmap priorities. We will ship v2.7 on Friday."
        let result = SummaryOverviewAdmission.overview(
            overview,
            withoutSentencesRepeatedIn: ["▸ We will ship v2.7 on Friday."])
        XCTAssertEqual(result, "The team reviewed Q4 roadmap priorities.")
    }

    func testMatchesDiacriticsAndCaseInsensitivelyAcrossParagraphs() {
        let overview = """
            Contexto general del trimestre.

            Aprobamos migración a SQLite WAL. Siguiente paso es medir latencia.
            """
        let result = SummaryOverviewAdmission.overview(
            overview,
            withoutSentencesRepeatedIn: ["aprobamos migracion a sqlite wal"])
        XCTAssertEqual(result, "Contexto general del trimestre.\n\nSiguiente paso es medir latencia.")
    }

    func testNeverEmptiesOverviewWhenEverySentenceRepeatsBullets() {
        let overview = "Ship v2.7 on Friday. Freeze schema today."
        let result = SummaryOverviewAdmission.overview(
            overview,
            withoutSentencesRepeatedIn: ["Ship v2.7 on Friday.", "Freeze schema today."])
        XCTAssertEqual(result, overview)
    }

    func testEmptyBulletsReturnOriginalOverviewUnchanged() {
        let overview = "Keep me untouched."
        XCTAssertEqual(
            SummaryOverviewAdmission.overview(overview, withoutSentencesRepeatedIn: []),
            overview)
    }
}
