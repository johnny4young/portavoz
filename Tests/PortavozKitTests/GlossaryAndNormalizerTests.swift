import Foundation
import NaturalLanguage
import PortavozCore
import StorageKit
import TranscriptionKit
import XCTest

@testable import ApplicationKit
@testable import IntelligenceKit

final class GlossaryAndNormalizerTests: XCTestCase {
    private static let testLexicon = VocabularyLexicon { word, spanish in
        let english: Set<String> = [
            "the", "fast", "phase", "past", "open", "node", "house", "meeting",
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
        XCTAssertEqual(PromptFactory.glossaryDirectiveVersion, "g4")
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

    func testStoredVocabularyKeepsEveryTermAtFullLength() {
        let longTerm = String(repeating: "Larguísimo", count: 7)
        let flat = ((1...120).map { "Term\($0)" } + [longTerm]).joined(separator: ", ")
        let entries = GlossaryStore.decode(entriesJSON: "", fallbackFlat: flat)
        XCTAssertEqual(entries.count, 121)
        XCTAssertEqual(GlossaryStore.plainTerms(entries).last, longTerm)
    }

    func testDictionaryWordsAndPunctuatedTermsAreNotRewritten() {
        let lexicon = VocabularyLexicon { word, _ in ["go", "teams", "net", "both"].contains(word.lowercased()) }
        XCTAssertEqual(
            VocabularyNormalizer.applying(
                ["Go", "Teams", "GitHub"], to: "let's go, both teams use github", lexicon: lexicon),
            "let's go, both teams use GitHub")
        let dotNet = "We migrated the .NET service, net revenue is up"
        XCTAssertEqual(VocabularyNormalizer.applying([".NET"], to: dotNet, lexicon: lexicon), dotNet)
    }

    /// Like NLEmbedding: knows everyday words and no proper names (checked against
    /// the real embeddings in `testRealDictionariesHaveNoNamesSoPeopleMatchExactly`).
    private static let nameFreeLexicon = VocabularyLexicon { word, _ in
        ["dijo", "que", "y", "revisan", "con", "llega"].contains(word.lowercased())
    }
    private static let peopleSentence = "Daniel dijo que Fernando y Adrian revisan cubernetis con daniela."

    private static func peopleResult(_ lexicon: VocabularyLexicon) -> String {
        let glossary = ["Daniela", "Fernanda", "Adriana"].map { GlossaryEntry(canonical: $0, kind: .person) }
            + [GlossaryEntry(canonical: "Kubernetes", kind: .product)]
        let segment = TranscriptSegment(
            meetingID: MeetingID(), channel: .system, text: peopleSentence,
            language: "es", startTime: 0, endTime: 4, isFinal: true)
        return VocabularyNormalizer.apply(glossary: glossary, corrections: [], to: [segment], lexicon: lexicon)[0].text
    }

    func testPeopleOnlyMatchExactlySoNearbyRealNamesSurvive() {
        XCTAssertEqual(
            Self.peopleResult(Self.nameFreeLexicon),
            "Daniel dijo que Fernando y Adrian revisan Kubernetes con Daniela.")
    }

    func testRealDictionariesHaveNoNamesSoPeopleMatchExactly() throws {
        guard let english = NLEmbedding.wordEmbedding(for: .english),
              let spanish = NLEmbedding.wordEmbedding(for: .spanish)
        else { throw XCTSkip("This Mac has no English and Spanish word embeddings.") }
        for name in ["daniel", "daniela", "fernando", "fernanda", "adrian", "adriana"] {
            XCTAssertFalse(english.contains(name) || spanish.contains(name), name)
        }
        XCTAssertEqual(
            Self.peopleResult(.system),
            "Daniel dijo que Fernando y Adrian revisan Kubernetes con Daniela.")
    }

    func testWithoutDictionariesOnlyDistinctiveSpellingsAndAliasesApply() {
        let glossary = [
            GlossaryEntry(canonical: "Daniela", kind: .person), GlossaryEntry(canonical: "Kubernetes", kind: .product),
            GlossaryEntry(canonical: "GitHub", kind: .product, aliases: ["git jab"]),
        ]
        let segment = TranscriptSegment(
            meetingID: MeetingID(), channel: .system, text: "daniela sube cubernetis a github y git jab.",
            language: "es", startTime: 0, endTime: 3, isFinal: true)
        let noDictionaries = VocabularyLexicon { _, _ in nil }
        XCTAssertEqual(
            VocabularyNormalizer.apply(glossary: glossary, corrections: [], to: [segment], lexicon: noDictionaries)[0].text,
            "daniela sube cubernetis a GitHub y GitHub.")
    }

    func testOrdinaryWordsNeverBecomeCompoundsAcronymsOrContractions() {
        let lexicon = VocabularyLexicon { word, _ in
            ["they", "are", "linked", "in", "the", "doc", "save", "one", "drive", "copy", "i", "think",
             "it", "works", "don", "t", "know", "us"].contains(word.lowercased())
        }
        let terms = ["LinkedIn", "OneDrive", "IT", "US", "Don’t", "FastAPI"]
        for sample in ["they are linked in the doc, save one drive copy", "I think it works for us", "I don't know"] {
            XCTAssertEqual(VocabularyNormalizer.applying(terms, to: sample, lexicon: lexicon), sample)
        }
        XCTAssertEqual(VocabularyNormalizer.applying(terms, to: "fast api ships", lexicon: lexicon), "FastAPI ships")
    }

    func testAddingTypedTextSplitsCommaSeparatedTerms() {
        let entries = GlossaryStore.adding("Cognosos, FastAPI, cognosos", to: [GlossaryEntry(canonical: "FastAPI")])
        XCTAssertEqual(entries.map(\.canonical), ["FastAPI", "Cognosos"])
    }

    func testAliasesThatCanNeverBecomeRulesAreRejected() {
        XCTAssertEqual(
            GlossaryStore.rejectedAliases(["Visual", "visual studio", "VS", "vee es code"], canonical: "Visual Studio"),
            ["Visual", "visual studio"])
    }

    func testLegacyTermsStayExactUntilTheUserPicksAKind() {
        let legacy = GlossaryStore.decode(entriesJSON: "", fallbackFlat: "Daniela")
        let segment = TranscriptSegment(
            meetingID: MeetingID(), channel: .system, text: "Daniel dijo que daniela llega.",
            language: "es", startTime: 0, endTime: 2, isFinal: true)
        func normalized(_ glossary: [GlossaryEntry]) -> String {
            VocabularyNormalizer.apply(
                glossary: glossary, corrections: [], to: [segment], lexicon: Self.nameFreeLexicon)[0].text
        }
        XCTAssertEqual(normalized(legacy), "Daniel dijo que Daniela llega.")
        XCTAssertEqual(GlossaryStore.encode(legacy), "", "untyped terms live only in the flat list")

        let chosen = GlossaryStore.decode(
            entriesJSON: GlossaryStore.encode([legacy[0].with(kind: .term)]), fallbackFlat: "Daniela")
        XCTAssertEqual(chosen.map(\.isTyped), [true])
        XCTAssertEqual(normalized(chosen), "Daniela dijo que Daniela llega.")
        XCTAssertEqual(GlossaryStore.adding("Nuevo", to: legacy).map(\.isTyped), [false, true])
    }

    func testTypedEntryAtTheEndOfALongListStillCorrects() {
        let plain = (1...120).map { "Plain\($0)" }
        let glossary = GlossaryStore.decode(
            entriesJSON: GlossaryStore.encode([GlossaryEntry(canonical: "FastAPI", kind: .product)]),
            fallbackFlat: (plain + ["FastAPI"]).joined(separator: ", "))
        XCTAssertEqual(glossary.last?.canonical, "FastAPI")
        let segment = TranscriptSegment(
            meetingID: MeetingID(), channel: .system, text: "fast api ships",
            language: "en", startTime: 0, endTime: 2, isFinal: true)
        let result = VocabularyNormalizer.apply(
            glossary: glossary, corrections: [], to: [segment], lexicon: Self.testLexicon)
        XCTAssertEqual(result[0].text, "FastAPI ships")
    }

    func testLearnedRulesBeatAliasesAndAliasesKeepZeroShotCasing() {
        let glossary = [
            GlossaryEntry(canonical: "Cognosos", kind: .organization, aliases: ["kognos"]),
            GlossaryEntry(canonical: "GitHub", kind: .product, aliases: ["git hub"])
        ]
        let segment = TranscriptSegment(
            meetingID: MeetingID(), channel: .system, text: "kognos subió a github",
            language: "es", startTime: 0, endTime: 2, isFinal: true)
        let result = VocabularyNormalizer.apply(
            glossary: glossary,
            corrections: [VocabularyCorrection(wrong: "kognos", right: "Cognos")],
            to: [segment],
            lexicon: Self.testLexicon)
        XCTAssertEqual(result[0].text, "Cognos subió a GitHub")
    }

    func testGlossaryBudgetDropsWholeTermsButKeepsRoleRules() {
        let entries = [GlossaryEntry(canonical: "Cognosos", kind: .organization)]
            + (1...40).map { GlossaryEntry(canonical: "Componente\($0)") }
        let directive = PromptFactory.languageDirective(targetLanguage: "en", glossary: [], glossaryEntries: entries)
        XCTAssertTrue(directive.contains("never assign them as speakers or action-item owners."))
        XCTAssertTrue(directive.contains("never replace ordinary words that already make sense."))
        let kept = directive.components(separatedBy: "never translated: ")[1].components(separatedBy: ".")[0]
        let canonicals = Set(entries.map(\.canonical))
        XCTAssertTrue(kept.components(separatedBy: ", ").allSatisfy(canonicals.contains))
        XCTAssertFalse(kept.contains("Componente40"))
    }

    func testImportPreferencesPersistedBeforeTypedGlossaryStillDecode() throws {
        let legacy = try JSONEncoder().encode(ImportMeetingPreferencesSnapshot(
            transcriptLanguage: .automatic,
            summaryLanguage: .followSpokenLanguage,
            summaryFallbackLanguage: .english,
            vocabulary: ["Portavoz"]))
        XCTAssertFalse(String(decoding: legacy, as: UTF8.self).contains("glossaryEntries"))
        let decoded = try JSONDecoder().decode(ImportMeetingPreferencesSnapshot.self, from: legacy)
        XCTAssertEqual(decoded.vocabulary, ["Portavoz"])
        XCTAssertNil(decoded.glossaryEntries)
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
