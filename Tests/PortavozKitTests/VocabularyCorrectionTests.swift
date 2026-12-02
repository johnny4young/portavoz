import Foundation
import PortavozCore
import TranscriptionKit
import XCTest

final class VocabularyCorrectionTests: XCTestCase {
    func testExtractCandidateDetectsSingleWordAndShortPhraseReplacements() {
        let single = VocabularyCorrectionEngine.extractCandidate(
            original: "Hablamos con Ilarion sobre el proyecto.",
            corrected: "Hablamos con Hilario sobre el proyecto.")
        XCTAssertEqual(single, VocabularyCorrection(wrong: "Ilarion", right: "Hilario"))

        let phrase = VocabularyCorrectionEngine.extractCandidate(
            original: "Usamos para kit para transcribir.",
            corrected: "Usamos Parakeet para transcribir.")
        XCTAssertEqual(phrase, VocabularyCorrection(wrong: "para kit", right: "Parakeet"))

        let casing = VocabularyCorrectionEngine.extractCandidate(
            original: "Revisamos qvtl esta mañana.",
            corrected: "Revisamos QVTL esta mañana.")
        XCTAssertEqual(casing, VocabularyCorrection(wrong: "qvtl", right: "QVTL"))
    }

    func testExtractCandidateRejectsWholeSentenceRewritesUnchangedAndStopwords() {
        XCTAssertNil(VocabularyCorrectionEngine.extractCandidate(
            original: "El rollout del modelo queda para el viernes.",
            corrected: "El rollout del modelo queda para el viernes."))

        XCTAssertNil(VocabularyCorrectionEngine.extractCandidate(
            original: "One two three four five.",
            corrected: "Six seven eight nine ten."))

        XCTAssertNil(VocabularyCorrectionEngine.extractCandidate(
            original: "We met in the morning.",
            corrected: "We met on the morning."))
    }

    func testCommonSpanishWordsPhrasesAndAccentOnlyEditsAreNeverLearned() {
        let rejected: [(String, String)] = [
            ("Creo que esta reunión terminó.", "Creo que está reunión terminó."),
            ("Quiero mas tiempo.", "Quiero más tiempo."),
            ("Dime si puedes.", "Dime sí puedes."),
            ("Hablé con mi equipo.", "Hablé con tu equipo."),
            ("No te preocupes.", "No me preocupes."),
            ("Vamos al centro.", "Vamos el centro."),
            ("El tema de la reunión.", "El tema del reunión."),
            ("Hay publico hoy.", "Hay público hoy."),
            ("Llamó a mark ayer.", "Llamó a Mark ayer."),
            ("Probamos portavoz ayer.", "Probamos Portavoz ayer."),
            ("Vimos el sol hoy.", "Vimos el sal hoy."),
            ("Publico hoy el informe.", "Público hoy el informe."),
            ("Sol de la mañana.", "Sal de la mañana."),
            ("Esta semana cerramos.", "Está semana cerramos."),
            ("Abrimos visual ayer.", "Abrimos Visual Studio ayer."),
        ]
        for (original, corrected) in rejected {
            XCTAssertNil(
                VocabularyCorrectionEngine.extractCandidate(original: original, corrected: corrected),
                "\(original) → \(corrected) must not be learned")
        }
    }

    func testCapitalizedNamesMidSentenceAreLearnedButSentenceStartsStayStrict() {
        XCTAssertEqual(
            VocabularyCorrectionEngine.extractCandidate(
                original: "Nos vemos con Jose mañana.", corrected: "Nos vemos con José mañana."),
            VocabularyCorrection(wrong: "Jose", right: "José"))
        XCTAssertEqual(
            VocabularyCorrectionEngine.extractCandidate(
                original: "Hablé con Ana ayer.", corrected: "Hablé con Anna ayer."),
            VocabularyCorrection(wrong: "Ana", right: "Anna"))

        for (original, corrected) in [
            ("Jose dijo que sí.", "José dijo que sí."),
            ("Llegamos tarde. Jose dijo que sí.", "Llegamos tarde. José dijo que sí."),
            ("¿Jose viene hoy?", "¿José viene hoy?"),
            ("Bien\nJose dijo que sí.", "Bien\nJosé dijo que sí."),
            ("Publico hoy.", "Público hoy."),
        ] {
            XCTAssertNil(
                VocabularyCorrectionEngine.extractCandidate(original: original, corrected: corrected),
                "a sentence-initial capital is ambiguous: \(original)")
        }
    }

    func testShortAcronymFixesAreLearned() {
        for (original, corrected, wrong, right) in [
            ("Llamamos al api ayer.", "Llamamos al API ayer.", "api", "API"),
            ("Subimos todo a aws hoy.", "Subimos todo a AWS hoy.", "aws", "AWS"),
            ("La app de ios falla.", "La app de iOS falla.", "ios", "iOS"),
        ] {
            XCTAssertEqual(
                VocabularyCorrectionEngine.extractCandidate(original: original, corrected: corrected),
                VocabularyCorrection(wrong: wrong, right: right))
        }
    }

    func testTechTokensKeepTheirSymbols() {
        XCTAssertEqual(
            VocabularyCorrectionEngine.extractCandidate(
                original: "Migramos todo a dot net.",
                corrected: "Migramos todo a .NET."),
            VocabularyCorrection(wrong: "dot net", right: ".NET"))
        XCTAssertEqual(
            VocabularyCorrectionEngine.extractCandidate(
                original: "Lo escribimos en see sharp, no en Java.",
                corrected: "Lo escribimos en C#, no en Java."),
            VocabularyCorrection(wrong: "see sharp", right: "C#"))
        XCTAssertEqual(
            VocabularyCorrectionEngine.extractCandidate(
                original: "Probamos ef sharp ayer.",
                corrected: "Probamos F# ayer."),
            VocabularyCorrection(wrong: "ef sharp", right: "F#"))
        XCTAssertEqual(
            VocabularyCorrectionEngine.apply(
                [VocabularyCorrection(wrong: "see sharp", right: "C#")],
                to: "¿Usamos see sharp o see  sharp?"),
            "¿Usamos C# o C#?")
    }

    func testApplyUsesUnicodeWordBoundariesWithoutCorruptingSubstringsOrCascading() {
        let corrections = [
            VocabularyCorrection(wrong: "para kit", right: "Parakeet"),
            VocabularyCorrection(wrong: "kit", right: "SDK"),
            VocabularyCorrection(wrong: "portaboz", right: "Portavoz"),
            VocabularyCorrection(wrong: "niño", right: "Nino"),
        ]

        // Longest phrase ("para kit") wins over single word ("kit"), and
        // "toolkit" / "niños" must not be partially rewritten.
        let input = "Probamos para kit, portaboz y toolkit con niño y niños."
        let output = VocabularyCorrectionEngine.apply(corrections, to: input)
        XCTAssertEqual(output, "Probamos Parakeet, Portavoz y toolkit con Nino y niños.")

        // A replacement is never re-scanned by another rule in the same pass.
        let layered = [
            VocabularyCorrection(wrong: "para kit", right: "Parakeet SDK"),
            VocabularyCorrection(wrong: "SDK", right: "kit Pro"),
        ]
        XCTAssertEqual(
            VocabularyCorrectionEngine.apply(layered, to: "Usamos para kit."),
            "Usamos Parakeet SDK.")
    }

    func testCaseOnlyLearningCorrectsEveryCasing() throws {
        let rule = try XCTUnwrap(VocabularyCorrectionEngine.extractCandidate(
            original: "Revisamos qvtl hoy.",
            corrected: "Revisamos QVTL hoy."))
        XCTAssertEqual(
            VocabularyCorrectionEngine.apply([rule], to: "Qvtl, qVTL y qvtl."),
            "QVTL, QVTL y QVTL.")
    }

    func testDecomposedTextIsNormalizedAndNeverMatchedInsideALetter() {
        let decomposedAnaTilde = "Habló ana\u{0303} ayer."
        XCTAssertEqual(
            VocabularyCorrectionEngine.apply(
                [VocabularyCorrection(wrong: "Ana", right: "Anna")],
                to: decomposedAnaTilde),
            decomposedAnaTilde)

        let decomposedNino = "Vino el nin\u{0303}o."
        XCTAssertEqual(
            VocabularyCorrectionEngine.apply(
                [VocabularyCorrection(wrong: "Niño", right: "Nino")],
                to: decomposedNino),
            "Vino el Nino.")
    }

    func testLearningTheReverseRuleReplacesTheOriginal() {
        let forward = VocabularyCorrection(wrong: "Kord2m", right: "Qord2M")
        let reverse = VocabularyCorrection(wrong: "Qord2M", right: "Kord2m")
        let rules = VocabularyCorrectionEngine.adding(
            reverse,
            to: VocabularyCorrectionEngine.adding(forward, to: []))

        XCTAssertEqual(rules, [reverse])
        XCTAssertEqual(
            VocabularyCorrectionEngine.apply(rules, to: "Kord2m y Qord2M"),
            "Kord2m y Kord2m")
    }

    func testChainsCollapseAndCyclesCannotForm() {
        var rules: [VocabularyCorrection] = []
        for (wrong, right) in [
            ("ilarion", "Ilario"), ("Ilario", "Hilario"),
            ("Hilario", "ilarion"), ("porta voz", "Portavoz"), ("Portavoz", "porta voz"),
        ] {
            rules = VocabularyCorrectionEngine.adding(
                VocabularyCorrection(wrong: wrong, right: right), to: rules)
        }

        let wrongs = Set(rules.map { $0.wrong.lowercased() })
        let rights = Set(rules.map { $0.right.lowercased() })
        XCTAssertTrue(wrongs.isDisjoint(with: rights), "a rule's output never feeds another rule: \(rules)")
        XCTAssertEqual(
            Set(rules),
            [
                VocabularyCorrection(wrong: "Ilario", right: "ilarion"),
                VocabularyCorrection(wrong: "Hilario", right: "ilarion"),
                VocabularyCorrection(wrong: "Portavoz", right: "porta voz"),
            ])
    }

    func testConflictingRulesSavedByEarlierVersionsAreRepairedOnLoad() {
        let legacy = #"""
        [{"wrong":"Kord2m","right":"Qord2M"},{"wrong":"Qord2M","right":"Kord2m"},
         {"wrong":"ilarion","right":"Ilario"},{"wrong":"Ilario","right":"Hilario"}]
        """#
        XCTAssertEqual(VocabularyCorrectionEngine.decode(legacy), [
            VocabularyCorrection(wrong: "Qord2M", right: "Kord2m"),
            VocabularyCorrection(wrong: "ilarion", right: "Hilario"),
            VocabularyCorrection(wrong: "Ilario", right: "Hilario"),
        ])
    }

    func testRulesThatReExpandTheirOwnOutputAreDropped() {
        let legacy = #"[{"wrong":"visual","right":"Visual Studio"},{"wrong":"qvtl","right":"QVTL"}]"#
        let rules = VocabularyCorrectionEngine.decode(legacy)
        XCTAssertEqual(rules, [VocabularyCorrection(wrong: "qvtl", right: "QVTL")])
        XCTAssertEqual(
            VocabularyCorrectionEngine.apply(
                [VocabularyCorrection(wrong: "visual", right: "Visual Studio")],
                to: "Abrimos Visual Studio."),
            "Abrimos Visual Studio.")
    }

    func testRulesSavedBeforeStricterLearningStillLoad() {
        let legacy = #"[{"wrong":"kit","right":"SDK"},{"wrong":"esta","right":"está"}]"#
        let rules = VocabularyCorrectionEngine.decode(legacy)
        XCTAssertEqual(rules, [
            VocabularyCorrection(wrong: "kit", right: "SDK"),
            VocabularyCorrection(wrong: "esta", right: "está"),
        ])
        let added = VocabularyCorrectionEngine.adding(
            VocabularyCorrection(wrong: "porta voz", right: "Portavoz"), to: rules)
        XCTAssertEqual(added.count, 3, "adding a new rule must not drop grandfathered ones")
        XCTAssertNil(VocabularyCorrectionEngine.extractCandidate(
            original: "Creo que esta bien.", corrected: "Creo que está bien."))
    }

    func testTheSameFixTaughtInAnotherLanguageAppliesEverywhere() {
        let spanish = VocabularyCorrection(wrong: "porta voz", right: "Portavoz", language: "es")
        let english = VocabularyCorrection(wrong: "porta voz", right: "Portavoz", language: "en")
        let merged = VocabularyCorrectionEngine.adding(
            english, to: VocabularyCorrectionEngine.adding(spanish, to: []))
        XCTAssertEqual(merged, [VocabularyCorrection(wrong: "porta voz", right: "Portavoz")])
        XCTAssertNil(merged.first?.language)

        let respelled = VocabularyCorrectionEngine.adding(
            VocabularyCorrection(wrong: "porta voz", right: "PortaVoz", language: "en"), to: [spanish])
        XCTAssertEqual(respelled.first?.language, "en", "a different fix replaces, keeping its own language")
    }

    func testAddingEvictsTheOldestRuleAtTheCap() {
        let cap = VocabularyCorrectionEngine.maxStoredCorrections
        var rules: [VocabularyCorrection] = []
        for index in 0...cap {
            rules = VocabularyCorrectionEngine.adding(
                VocabularyCorrection(wrong: "term\(index)", right: "Term\(index)X"), to: rules)
        }
        XCTAssertEqual(rules.count, cap)
        XCTAssertEqual(rules.first?.wrong, "term1")
        XCTAssertEqual(rules.last?.wrong, "term\(cap)")
    }

    func testDecodeSkipsCorruptEntriesAndKeepsLegacyRulesUnscoped() {
        XCTAssertEqual(VocabularyCorrectionEngine.decode("not json"), [])
        XCTAssertEqual(VocabularyCorrectionEngine.decode(#"{"wrong":"a"}"#), [])

        let mixed = #"""
        [{"wrong":"porta voz","right":"Portavoz"},{"wrong":5},{"right":"x"},
         {"wrong":"para kit","right":"Parakeet","language":"es-CO"}]
        """#
        let decoded = VocabularyCorrectionEngine.decode(mixed)
        XCTAssertEqual(decoded, [
            VocabularyCorrection(wrong: "porta voz", right: "Portavoz"),
            VocabularyCorrection(wrong: "para kit", right: "Parakeet", language: "es"),
        ])
        XCTAssertNil(decoded[0].language)
        XCTAssertEqual(
            VocabularyCorrectionEngine.decode(VocabularyCorrectionEngine.encode(decoded)),
            decoded)
    }

    func testLanguageScopedRulesOnlyRewriteTheirLanguage() {
        let matcher = VocabularyCorrectionMatcher([
            VocabularyCorrection(wrong: "porta voz", right: "Portavoz", language: "es"),
            VocabularyCorrection(wrong: "para kit", right: "Parakeet"),
        ])
        let text = "porta voz con para kit"

        XCTAssertEqual(matcher.apply(to: text, language: "es-MX"), "Portavoz con Parakeet")
        XCTAssertEqual(matcher.apply(to: text, language: "en"), "porta voz con Parakeet")
        XCTAssertEqual(matcher.apply(to: text, language: nil), "Portavoz con Parakeet")

        let meetingID = MeetingID()
        let segments = [
            TranscriptSegment(meetingID: meetingID, channel: .system, text: text, startTime: 0, endTime: 1),
            TranscriptSegment(
                meetingID: meetingID, channel: .system, text: text, language: "es", startTime: 1, endTime: 2),
        ]
        XCTAssertEqual(
            matcher.apply(to: segments, fallbackLanguage: "en").map(\.text),
            ["porta voz con Parakeet", "Portavoz con Parakeet"])
    }

    func testPreparedMatcherMatchesOneShotApplication() {
        let corrections = [
            VocabularyCorrection(wrong: "para kit", right: "Parakeet"),
            VocabularyCorrection(wrong: "Kit", right: "SDK"),
            VocabularyCorrection(wrong: "see sharp", right: "C#"),
        ]
        let meetingID = MeetingID()
        let texts = ["para kit y kit", "nada que cambiar", "see sharp", "", "Kit-kit toolkit"]
        let segments = texts.enumerated().map { index, text in
            TranscriptSegment(
                meetingID: meetingID, channel: .microphone, text: text,
                startTime: Double(index), endTime: Double(index) + 1)
        }

        let prepared = VocabularyCorrectionMatcher(corrections)
            .apply(to: segments, fallbackLanguage: nil)
        XCTAssertEqual(
            prepared.map(\.text),
            ["Parakeet y SDK", "nada que cambiar", "C#", "", "SDK-SDK toolkit"])
        XCTAssertEqual(prepared.map(\.id), segments.map(\.id))
    }

    func testFileTranscriptionCorrectionPreservesMetadataAndRewritesSegments() async {
        let meetingID = MeetingID()
        let segment = TranscriptSegment(
            meetingID: meetingID,
            channel: .system,
            text: "Conectamos con porta voz hoy.",
            language: "es",
            startTime: 1.5,
            endTime: 4.0,
            confidence: 0.92,
            isFinal: true)
        let transcription = FileTranscription(
            text: segment.text,
            segments: [segment],
            audioDuration: 10.0,
            processingTime: 0.5,
            detectedSpeechSeconds: 8.0)

        let corrected = await transcription.applyingLearnedCorrections([
            VocabularyCorrection(wrong: "porta voz", right: "Portavoz")
        ])
        XCTAssertEqual(corrected.segments.count, 1)
        XCTAssertEqual(corrected.segments[0].text, "Conectamos con Portavoz hoy.")
        XCTAssertEqual(corrected.segments[0].id, segment.id)
        XCTAssertEqual(corrected.segments[0].startTime, 1.5)
        XCTAssertEqual(corrected.audioDuration, 10.0)
        XCTAssertEqual(corrected.detectedSpeechSeconds, 8.0)
    }

    func testEncodeDecodeDeduplicatesAndMergesPreferredTerms() {
        let list = VocabularyCorrectionEngine.adding(
            VocabularyCorrection(wrong: "porta voz", right: "Portavoz"),
            to: [VocabularyCorrection(wrong: "Porta Voz", right: "Old")])
        XCTAssertEqual(list, [VocabularyCorrection(wrong: "porta voz", right: "Portavoz")])

        let encoded = VocabularyCorrectionEngine.encode(list)
        XCTAssertEqual(VocabularyCorrectionEngine.decode(encoded), list)

        let merged = VocabularyCorrectionEngine.mergedVocabulary(
            base: ["QVTL", "portavoz"],
            corrections: [
                VocabularyCorrection(wrong: "porta voz", right: "Portavoz"),
                VocabularyCorrection(wrong: "para kit", right: "Parakeet"),
            ])
        XCTAssertEqual(merged, ["QVTL", "portavoz", "Parakeet"])
    }
}
