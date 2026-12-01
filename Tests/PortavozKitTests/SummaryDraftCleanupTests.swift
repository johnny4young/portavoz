import Foundation
import PortavozCore
import XCTest

@testable import IntelligenceKit

final class SummaryDraftCleanupTests: XCTestCase {
    private let meeting = MeetingID()

    private static let summary = StructuredSummary(
        overview: "Se acordó el plan de Q3.",
        sections: [.init(heading: "Decisions", bullets: ["Adoptar Parakeet"])],
        actionItems: [])

    func testDraftDropsGroundedOwnerRepeatedAsSentenceSubject() {
        let unnamed = Speaker(meetingID: meeting, label: "S4")
        let named = Speaker(meetingID: meeting, label: "S2", displayName: "Daniel")
        var generated = Self.summary
        generated.actionItems = [
            .init(text: "S4 documentará las certificaciones en el plan.", owner: "S4"),
            .init(text: "Daniel revisará el contrato.", owner: "S2"),
            .init(text: "S4 y Daniel prepararán la demo.", owner: "S4"),
        ]
        let request = SummaryRequest(
            meetingID: meeting, segments: [], speakers: [unnamed, named],
            recipe: .general, targetLanguage: "es", glossary: [])

        let markdown = generated.draft(for: request).markdown

        XCTAssertTrue(markdown.contains("- [ ] Documentará las certificaciones en el plan. — S4"))
        XCTAssertTrue(markdown.contains("- [ ] Revisará el contrato. — Daniel"))
        XCTAssertTrue(markdown.contains("- [ ] S4 y Daniel prepararán la demo. — S4"))
    }

    func testDraftKeepsSubjectWhenOwnerIsNotGrounded() {
        var generated = Self.summary
        generated.actionItems = [.init(text: "Marta enviará el reporte.", owner: "Marta")]
        let request = SummaryRequest(
            meetingID: meeting, segments: [], speakers: [],
            recipe: .general, targetLanguage: "es", glossary: [])

        XCTAssertTrue(generated.draft(for: request).markdown.contains("- [ ] Marta enviará el reporte."))
    }

    func testDraftRemovesOverviewSentencesRepeatedAsBullets() {
        let generated = StructuredSummary(
            overview: "La reunión abordó la reestructuración. Se confirmó la fecha de salida. "
                + "Se discutieron los criterios.",
            sections: [
                .init(heading: "Decisiones", bullets: ["Se confirmó la fecha de salida."])
            ],
            actionItems: [])
        let request = SummaryRequest(
            meetingID: meeting, segments: [], speakers: [],
            recipe: .general, targetLanguage: "es", glossary: [])

        let markdown = generated.draft(for: request).markdown

        XCTAssertTrue(markdown.hasPrefix(
            "La reunión abordó la reestructuración. Se discutieron los criterios.\n\n## Decisiones"))
        XCTAssertEqual(markdown.components(separatedBy: "Se confirmó la fecha de salida.").count, 2)
    }

    func testDraftKeepsOverviewWhenEverySentenceIsRepeated() {
        let generated = StructuredSummary(
            overview: "Se confirmó la fecha de salida.",
            sections: [.init(heading: "Decisiones", bullets: ["Se confirmó la fecha de salida."])],
            actionItems: [])
        let request = SummaryRequest(
            meetingID: meeting, segments: [], speakers: [],
            recipe: .general, targetLanguage: "es", glossary: [])

        XCTAssertTrue(generated.draft(for: request).markdown.hasPrefix("Se confirmó la fecha de salida.\n\n"))
    }
}
