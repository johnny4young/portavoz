import Foundation
import PortavozCore
import XCTest

@testable import IntelligenceKit

final class RecipeCatalogTests: XCTestCase {
    func testEveryRecipeResolvesByIDAndIsUnique() {
        // Uniqueness derives from the catalog itself; the membership list is
        // the contract seeded templates must keep.
        XCTAssertEqual(Set(Recipe.all.map(\.id)).count, Recipe.all.count)
        XCTAssertEqual(
            Set(Recipe.all.map(\.id)),
            [
                "general", "standup", "one-on-one", "planning", "interview",
                "discovery", "postmortem", "retro", "design-review", "client-call", "weekly-sync"
            ])
        for recipe in Recipe.all {
            XCTAssertEqual(Recipe.byID(recipe.id)?.displayName, recipe.displayName)
            XCTAssertFalse(recipe.sections.isEmpty)
        }
        XCTAssertNil(Recipe.byID("nope"))
    }

    func testActionItemsBlockHeadingFollowsTheOutputLanguage() {
        let summary = StructuredSummary(
            overview: "Se acordaron los siguientes puntos.",
            sections: [.init(heading: "Decisiones", bullets: ["Usar la propuesta B."])],
            actionItems: [.init(text: "Enviar el borrador", owner: "Ana")])
        let spanish = summary.markdown(recipe: .general, language: "es")
        XCTAssertTrue(spanish.contains("## Pendientes"))
        XCTAssertFalse(spanish.contains("## Action Items"))
        XCTAssertTrue(
            summary.markdown(recipe: .general, language: "en")
                .contains("## Action Items"))
        // The localized heading must round-trip: re-parsing the Spanish
        // snapshot recognizes the block as canonical action items.
        let reparsed = StructuredSummary.parse(markdown: spanish)
        XCTAssertEqual(reparsed?.actionItems.map(\.text), ["Enviar el borrador"])
    }

    func testSeededTemplatesKeepTypedDecisionSemantics() {
        // The retro's "Agreements" section carries decisions like the 1:1's;
        // discovery and postmortem flow through untyped narrative + action
        // items instead.
        XCTAssertEqual(Recipe.retro.decisionSectionIndexes, [2])
        XCTAssertEqual(Recipe.retro.sections[2], "Agreements")
        XCTAssertEqual(Recipe.discovery.decisionSectionIndexes, [])
        XCTAssertEqual(Recipe.postmortem.decisionSectionIndexes, [])
    }

    func testExcerptStratifiesLongMeetingsAndCapsLength() throws {
        let meeting = MeetingID()
        let segments = (0..<40).map { index in
            let marker = index == 0 ? "OPENING-SMALLTALK" : (index == 20 ? "MIDDLE-DECISION" : (index == 39 ? "CLOSING-WRAPUP" : "Turn \(index)"))
            return TranscriptSegment(
                meetingID: meeting, channel: .system, text: "\(marker): " + String(repeating: "palabra ", count: 12),
                startTime: TimeInterval(index), endTime: TimeInterval(index) + 1, isFinal: true)
        }
        let excerpt = MeetingTypeDetector.excerpt(segments: segments, speakerCount: 3)
        XCTAssertTrue(excerpt.hasPrefix("Speakers: 3"))
        XCTAssertLessThan(excerpt.count, 2600, "capped well under the 3B's window")
        XCTAssertTrue(excerpt.contains("OPENING-SMALLTALK"))
        XCTAssertTrue(excerpt.contains("MIDDLE-DECISION"))
        XCTAssertTrue(excerpt.contains("CLOSING-WRAPUP"))
    }

    func testDeterministicClassifierUsesTitleParticipantsAndTranscriptCues() {
        XCTAssertEqual(
            MeetingTypeDetector.classifyDeterministically(title: "ADR: Search Indexing Architecture", speakerCount: 4)?.id,
            Recipe.designReview.id)
        XCTAssertEqual(
            MeetingTypeDetector.classifyDeterministically(title: "Product Demo with Acme", speakerCount: 3)?.id,
            Recipe.clientCall.id)
        XCTAssertEqual(
            MeetingTypeDetector.classifyDeterministically(title: "Sync semanal plataforma", speakerCount: 5)?.id,
            Recipe.weeklySync.id)
        XCTAssertEqual(
            MeetingTypeDetector.classifyDeterministically(title: "1:1 Ana / Johnny", speakerCount: 2)?.id,
            Recipe.oneOnOne.id)
        XCTAssertEqual(
            MeetingTypeDetector.classifyDeterministically(
                title: "1:1 Ana / Johnny", attendeeCount: 2, speakerCount: 3)?.id,
            Recipe.oneOnOne.id)
        XCTAssertEqual(
            MeetingTypeDetector.classifyDeterministically(title: "Retrospectiva de sprint", speakerCount: 5)?.id,
            Recipe.retro.id)
        XCTAssertNil(
            MeetingTypeDetector.classifyDeterministically(title: "Release candidate review", speakerCount: 4))
        XCTAssertNil(
            MeetingTypeDetector.classifyDeterministically(title: "Hiring plan Q4", speakerCount: 4))
        XCTAssertNil(
            MeetingTypeDetector.classifyDeterministically(title: "RFC factura mensual", speakerCount: 2))
        XCTAssertNil(
            MeetingTypeDetector.classifyDeterministically(title: "1:1 All Hands", speakerCount: 8),
            "1:1 title with many speakers must not classify as one-on-one")
        XCTAssertNil(
            MeetingTypeDetector.classifyDeterministically(title: "2026-11-29 Meeting", speakerCount: 2))
    }
}

/// Real-model acceptance test (M13b criterion: the suggested Recipe is
/// right for ≥3 meeting types). Needs PORTAVOZ_MODEL_TESTS=1 + macOS 26.
final class MeetingTypeDetectorIntegrationTests: XCTestCase {
    private func segments(_ lines: [String]) -> [TranscriptSegment] {
        let meeting = MeetingID()
        return lines.enumerated().map { index, text in
            TranscriptSegment(
                meetingID: meeting, channel: .system, text: text,
                startTime: TimeInterval(index * 6), endTime: TimeInterval(index * 6 + 5),
                isFinal: true)
        }
    }

    func testClassifiesThreeTypesAndLeavesGeneralAlone() async throws {
        guard #available(macOS 26.0, *) else {
            throw XCTSkip("MeetingTypeDetector.detect requires macOS 26+")
        }
        try XCTSkipUnless(
            ProcessInfo.processInfo.environment["PORTAVOZ_MODEL_TESTS"] == "1",
            "set PORTAVOZ_MODEL_TESTS=1 to run")

        let standup = segments([
            "Ayer terminé la migración de la base de datos y cerré el ticket 142.",
            "Hoy me toca el endpoint de reportes, no tengo bloqueos.",
            "Yo ayer estuve con el bug del login, hoy sigo con eso.",
            "Estoy bloqueado esperando el acceso al ambiente de staging.",
            "Yo terminé el diseño, hoy empiezo la implementación del onboarding.",
        ])
        let planning = segments([
            "El objetivo del trimestre es lanzar la versión de iOS.",
            "Para el alcance: entra la grabadora presencial, queda fuera el sync.",
            "El riesgo principal son los tiempos de revisión del App Store.",
            "Próximos pasos: Ana arma el backlog y Luis valida el presupuesto.",
            "Acordamos revisar el plan cada dos semanas.",
        ])
        let interview = segments([
            "Cuéntame de tu experiencia con sistemas distribuidos.",
            "Trabajé cinco años en infraestructura, sobre todo en colas de mensajes.",
            "¿Cómo manejarías un incidente de latencia en producción?",
            "Primero miraría las métricas de p99 y los despliegues recientes.",
            "¿Tienes preguntas para nosotros sobre el equipo o el rol?",
        ])
        let general = segments([
            "El bug está en el loop de reintentos, mira la línea cuarenta.",
            "Sí, el timeout se dispara antes de que responda el servidor.",
            "Probemos subiendo el límite y agregando un log ahí.",
            "Listo, lo pruebo y te cuento en el canal.",
            "Dale, también revisa el test que quedó en rojo.",
        ])

        let detectedStandup = await MeetingTypeDetector.detect(segments: standup, speakerCount: 5)
        XCTAssertEqual(detectedStandup?.id, "standup")

        let detectedPlanning = await MeetingTypeDetector.detect(segments: planning, speakerCount: 3)
        XCTAssertEqual(detectedPlanning?.id, "planning")

        let detectedInterview = await MeetingTypeDetector.detect(
            segments: interview, speakerCount: 2)
        XCTAssertEqual(detectedInterview?.id, "interview")

        let detectedGeneral = await MeetingTypeDetector.detect(segments: general, speakerCount: 2)
        XCTAssertNil(detectedGeneral, "a debugging chat must not get a typed recipe")
    }
}
