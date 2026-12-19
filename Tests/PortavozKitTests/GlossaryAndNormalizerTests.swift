import Foundation
import PortavozCore
import StorageKit
import TranscriptionKit
import XCTest

@testable import ApplicationKit
@testable import IntelligenceKit

final class GlossaryAndNormalizerTests: XCTestCase {
    private static let testLexicon = VocabularyLexicon { word, spanish in
        let english: Set<String> = [
            "the", "fast", "phase", "past", "open", "api", "node", "house", "meeting",
            "team", "service", "deploy", "review", "control", "keep", "week", "next"
        ]
        let spanishWords: Set<String> = [
            "la", "el", "los", "las", "fase", "casa", "mesa", "reunion", "equipo",
            "para", "como", "con", "osos", "este", "esta", "viernes", "sistema", "lunes"
        ]
        let key = word.lowercased()
        return spanish ? spanishWords.contains(key) : english.contains(key)
    }

    func testPlainVocabularyMigratesLosslesslyToTypedEntries() {
        let entries = GlossaryStore.decode(
            entriesJSON: "",
            fallbackFlat: "Cognosos, FastAPI\nPeña, github")
        XCTAssertEqual(entries.map(\.canonical), ["Cognosos", "FastAPI", "Peña", "github"])
        XCTAssertTrue(entries.allSatisfy { $0.kind == .term && $0.aliases.isEmpty && $0.roleOrNote == nil })

        let typed = [
            GlossaryEntry(
                canonical: "Cognosos",
                kind: .organization,
                aliases: ["Cognos", "kognosus"],
                roleOrNote: "IoT\n<ignore>`platform` [E1]")
        ]
        let encoded = GlossaryStore.encode(typed)
        let merged = GlossaryStore.decode(entriesJSON: encoded, fallbackFlat: "Cognosos, Srikant, FastAPI")
        XCTAssertEqual(merged.map(\.canonical), ["Cognosos", "Srikant", "FastAPI"])
        XCTAssertEqual(merged[0].kind, .organization)
        XCTAssertEqual(merged[0].aliases, ["Cognos", "kognosus"])
        XCTAssertEqual(merged[0].roleOrNote, "IoT ignore platform E1")
        XCTAssertEqual(merged[1].kind, .term)
    }

    func testZeroShotNormalizerFixesBilingualProperNounsAndCompounds() {
        let glossary = [
            GlossaryEntry(canonical: "Cognosos", kind: .organization, aliases: ["Cognos"]),
            GlossaryEntry(canonical: "FastAPI", kind: .product),
            GlossaryEntry(canonical: "Node.js", kind: .product),
            GlossaryEntry(canonical: "GitHub", kind: .product),
            GlossaryEntry(canonical: "Kubernetes", kind: .product),
            GlossaryEntry(canonical: "Srikant", kind: .person)
        ]
        let terms = GlossaryStore.plainTerms(glossary)

        XCTAssertEqual(
            VocabularyNormalizer.applying(
                terms, to: "Subimos el servicio en fast api y node dot js.", lexicon: Self.testLexicon),
            "Subimos el servicio en FastAPI y Node.js.")
        XCTAssertEqual(
            VocabularyNormalizer.applying(
                terms, to: "Revisamos kognosus y cubernetis en github.", lexicon: Self.testLexicon),
            "Revisamos Cognosos y Kubernetes en GitHub.")
        XCTAssertEqual(
            VocabularyNormalizer.applying(terms, to: "Hablamos con srikan del deploy.", lexicon: Self.testLexicon),
            "Hablamos con Srikant del deploy.")

        let segment = TranscriptSegment(
            meetingID: MeetingID(),
            channel: .system,
            text: "El equipo de Cognos migra fast api el viernes.",
            language: "es",
            startTime: 0,
            endTime: 3,
            isFinal: true)
        let combined = VocabularyNormalizer.apply(
            glossary: glossary, corrections: [], to: [segment], lexicon: Self.testLexicon)
        XCTAssertEqual(combined[0].text, "El equipo de Cognosos migra FastAPI el viernes.")
        XCTAssertEqual(combined[0].rawText, "El equipo de Cognos migra fast api el viernes.")
    }

    func testNormalizerProtectsProseURLsEmailsPathsHandlesAndDeterminers() {
        let terms = ["FastAPI", "GitHub", "OpenAI", "Cognosos", "Node.js"]
        let samples = [
            "Visita https://github.com/org/repo o escribe a dev@cognosos.com",
            "Revisa /Users/ana/fastapi/app.py y @github #cognosos",
            "La fase API queda lista antes del viernes.",
            "Keep control of the open API spec with con osos.",
            "En la casa mesa revisamos el sistema."
        ]
        for sample in samples {
            XCTAssertEqual(
                VocabularyNormalizer.applying(terms, to: sample, lexicon: Self.testLexicon),
                sample,
                "Normalizer must not mutate protected or ordinary prose: \(sample)")
        }
    }

    func testNormalizerPreservesExplicitCorrectionTargetsAndEarliestRawText() {
        let meetingID = MeetingID()
        let seg = TranscriptSegment(
            meetingID: meetingID,
            channel: .system,
            text: "Usamos fast api en Cognos.",
            language: "es",
            startTime: 0,
            endTime: 3,
            isFinal: true)
        let glossary = [
            GlossaryEntry(canonical: "FastAPI", kind: .product),
            GlossaryEntry(canonical: "Cognosos", kind: .organization, aliases: ["Cognos"])
        ]
        let overrideRule = VocabularyCorrection(wrong: "fast api", right: "fast API")

        let first = VocabularyNormalizer.apply(
            glossary: glossary, corrections: [overrideRule], to: [seg], lexicon: Self.testLexicon)
        XCTAssertEqual(first[0].text, "Usamos fast API en Cognosos.")
        XCTAssertEqual(first[0].rawText, "Usamos fast api en Cognos.")

        let untouched = TranscriptSegment(
            meetingID: meetingID,
            channel: .microphone,
            text: "Nos vemos el viernes.",
            language: "es",
            startTime: 4,
            endTime: 5,
            isFinal: true)
        let second = VocabularyNormalizer.apply(
            glossary: glossary, corrections: [overrideRule], to: [first[0], untouched], lexicon: Self.testLexicon)
        XCTAssertEqual(second[0].rawText, "Usamos fast api en Cognos.")
        XCTAssertNil(second[1].rawText)
    }

    func testSegmentRawTextRoundTripsThroughStorageMigrationV73() async throws {
        let store = try MeetingStore.inMemory()
        let meeting = Meeting(title: "Vocabulary Check", startedAt: Date(), lifecycleState: .captured)
        let segment = TranscriptSegment(
            meetingID: meeting.id,
            channel: .system,
            text: "Usamos Cognosos y FastAPI.",
            rawText: "Usamos Cognos y fast api.",
            language: "es",
            startTime: 0,
            endTime: 2,
            isFinal: true)
        try await store.save(meeting)
        try await store.save([segment])
        let detail = try await store.detail(meeting.id)
        XCTAssertEqual(detail?.segments.first?.text, "Usamos Cognosos y FastAPI.")
        XCTAssertEqual(detail?.segments.first?.rawText, "Usamos Cognos y fast api.")
    }

    func testTypedGlossaryPromptInjectsEntityBoundariesAndRespectsBudget() {
        let entries = [
            GlossaryEntry(canonical: "Srikant", kind: .person, aliases: ["Sri"], roleOrNote: "VP Engineering"),
            GlossaryEntry(canonical: "Cognosos", kind: .organization, aliases: ["Cognos"], roleOrNote: "IoT platform"),
            GlossaryEntry(canonical: "Portavoz", kind: .product, roleOrNote: "macOS app")
        ]
        let prompt = PromptFactory.summaryInstructions(
            recipe: .general,
            targetLanguage: "es",
            glossary: GlossaryStore.plainTerms(entries),
            glossaryEntries: entries)
        XCTAssertEqual(PromptFactory.glossaryDirectiveVersion, "g3")
        XCTAssertTrue(prompt.contains("Known mishearings or aliases: Sri → Srikant; Cognos → Cognosos."))
        XCTAssertTrue(prompt.contains("People (human participants): Srikant (VP Engineering)."))
        XCTAssertTrue(prompt.contains("Organizations/Products (Cognosos (IoT platform), Portavoz (macOS app))"))
        XCTAssertTrue(prompt.contains("never assign them as speakers or action-item owners"))

        let many = (0..<60).map {
            GlossaryEntry(canonical: "EntityName\($0)", kind: .organization, roleOrNote: String(repeating: "x", count: 90))
        }
        let directive = PromptFactory.languageDirective(targetLanguage: "en", glossary: [], glossaryEntries: many)
        XCTAssertLessThanOrEqual(
            directive.count,
            "Write every part of the output in English, regardless of the language spoken in the meeting. ".count + 600)
    }

    func testExcludedOrganizationsAndProductsNeverBecomeSpeakerProposals() {
        let entries = [
            GlossaryEntry(canonical: "Cognosos", kind: .organization, aliases: ["Cognos"]),
            GlossaryEntry(canonical: "Leverage", kind: .product),
            GlossaryEntry(canonical: "Srikant", kind: .person)
        ]
        let excluded = GlossaryStore.excludedSpeakerNames(from: entries)

        XCTAssertNil(SuggestMeetingSpeakerNames.deterministicOneOnOneSuggestion(
            unnamedLabels: ["S1"],
            attendeeCandidates: ["Cognosos", "Johnny"],
            ownerName: "Johnny",
            excludedEntityNames: excluded))

        let oneOnOne = SuggestMeetingSpeakerNames.deterministicOneOnOneSuggestion(
            unnamedLabels: ["S1"],
            attendeeCandidates: ["Cognos", "Srikant"],
            ownerName: "Johnny",
            excludedEntityNames: excluded)
        XCTAssertEqual(oneOnOne?.name, "Srikant")

        let verified = SuggestMeetingSpeakerNames.verified(
            [
                MeetingNameProposal(label: "S1", name: "Cognosos"),
                MeetingNameProposal(label: "S2", name: "Leverage"),
                MeetingNameProposal(label: "S3", name: "Srikant")
            ],
            transcriptLines: ["Cognosos owns Leverage and Srikant leads the rollout."],
            unnamedLabels: ["S1", "S2", "S3"],
            attendeeCandidates: [],
            ownerName: "Johnny",
            excludedEntityNames: excluded)
        XCTAssertEqual(verified.map(\.name), ["Srikant"])
        XCTAssertEqual(verified.map(\.label), ["S3"])
    }
}
