import ApplicationKit
import Foundation
import XCTest

@testable import IntegrationsKit
@testable import PortavozCore

/// Subtitle rendering with caption discipline: exact per-format timestamps,
/// bounded same-speaker merging, arrow sanitization, and the lexical bar.
final class SubtitleExportTests: XCTestCase {
    private let meeting = MeetingID()

    private func segment(
        _ text: String, start: TimeInterval, end: TimeInterval,
        speaker: SpeakerID? = nil
    ) -> TranscriptSegment {
        TranscriptSegment(
            meetingID: meeting, speakerID: speaker, channel: .system,
            text: text, startTime: start, endTime: end)
    }

    func testTimestampsUseExactPerFormatSeparators() {
        // The classic subtitle bug class is unit slippage — derive from
        // milliseconds, never centiseconds.
        XCTAssertEqual(SubtitleExport.timestamp(3723.007, separator: ","), "01:02:03,007")
        XCTAssertEqual(SubtitleExport.timestamp(3723.007, separator: "."), "01:02:03.007")
        XCTAssertEqual(SubtitleExport.timestamp(0, separator: ","), "00:00:00,000")
        XCTAssertEqual(SubtitleExport.timestamp(59.9995, separator: ","), "00:01:00,000")
    }

    func testSameSpeakerMergesOnlyWithinCaptionBounds() {
        let ana = Speaker(meetingID: meeting, label: "S1", displayName: "Ana")
        let cues = SubtitleExport.cues(
            segments: [
                segment("hola equipo", start: 0, end: 2, speaker: ana.id),
                segment("revisemos el sprint", start: 2, end: 4, speaker: ana.id),
                // Beyond the duration cap measured from the cue start.
                segment("y el presupuesto", start: 8, end: 9, speaker: ana.id)
            ],
            speakers: [ana])
        XCTAssertEqual(cues.count, 2, "the six-second cap must split the cue")
        XCTAssertEqual(cues[0].text, "hola equipo revisemos el sprint")
        XCTAssertEqual(cues[0].end, 4)
        XCTAssertEqual(cues[1].text, "y el presupuesto")
    }

    func testCharacterCapDerivesFromTheConstant() {
        let ana = Speaker(meetingID: meeting, label: "S1", displayName: "Ana")
        let long = String(repeating: "a", count: SubtitleExport.maximumCueCharacters)
        let cues = SubtitleExport.cues(
            segments: [
                segment(long, start: 0, end: 1, speaker: ana.id),
                segment("cola", start: 1, end: 2, speaker: ana.id)
            ],
            speakers: [ana])
        XCTAssertEqual(cues.count, 2, "a full cue must not absorb the next row")
    }

    func testCharacterCapIncludesTheRenderedSpeakerPrefix() {
        let ana = Speaker(meetingID: meeting, label: "S1", displayName: "Ana")
        let first = String(repeating: "a", count: 77)
        let cues = SubtitleExport.cues(
            segments: [
                segment(first, start: 0, end: 1, speaker: ana.id),
                segment("bb", start: 1, end: 2, speaker: ana.id),
            ],
            speakers: [ana])

        XCTAssertEqual(
            cues.count, 2,
            "the visible 'Ana: ' prefix must count toward the 84-character cap")
    }

    func testSpeakerChangeAlwaysSplitsAndPrefixesNames() {
        let ana = Speaker(meetingID: meeting, label: "S1", displayName: "Ana")
        let me = Speaker(meetingID: meeting, label: "Me", isMe: true)
        let rendered = SubtitleExport.render(
            .srt,
            segments: [
                segment("primer punto", start: 0, end: 1, speaker: ana.id),
                segment("de acuerdo", start: 1, end: 2, speaker: me.id)
            ],
            speakers: [ana, me])
        XCTAssertTrue(rendered.contains("Ana: primer punto"))
        XCTAssertTrue(rendered.contains("Me: de acuerdo"))
        XCTAssertTrue(rendered.hasPrefix("1\n00:00:00,000 --> 00:00:01,000\n"))
    }

    func testDistinctSpeakersWithTheSameDisplayNameNeverMerge() {
        let firstAlex = Speaker(meetingID: meeting, label: "S1", displayName: "Alex")
        let secondAlex = Speaker(meetingID: meeting, label: "S2", displayName: "Alex")
        let cues = SubtitleExport.cues(
            segments: [
                segment("primero", start: 0, end: 1, speaker: firstAlex.id),
                segment("segundo", start: 1, end: 2, speaker: secondAlex.id),
            ],
            speakers: [firstAlex, secondAlex])

        XCTAssertEqual(cues.count, 2)
        XCTAssertEqual(cues.map(\.speakerID), [firstAlex.id, secondAlex.id])
        XCTAssertEqual(cues.map(\.displayText), ["Alex: primero", "Alex: segundo"])
    }

    func testLongDashRunsCollapseWithoutStallingTheExport() {
        let dashes = String(repeating: "-", count: 20_000)
        let clock = ContinuousClock()
        let elapsed = clock.measure {
            XCTAssertEqual(SubtitleExport.inlineText(dashes + ">"), "->")
            XCTAssertEqual(SubtitleExport.inlineText(dashes), dashes)
        }

        XCTAssertEqual(SubtitleExport.inlineText("a -> b --x> c --->--> d"), "a -> b --x> c ->-> d")
        XCTAssertLessThan(elapsed, .seconds(5), "dash-by-dash collapsing takes about 40 s here")
    }

    func testCueFieldsCannotForgeSubtitleLinesOrTimestampArrows() {
        let ana = Speaker(
            meetingID: meeting,
            label: "S1",
            displayName: "Ana\n--> Ops")
        let cues = SubtitleExport.cues(
            segments: [
                segment(
                    "A --> B\n\nes\tla ruta",
                    start: 0,
                    end: 2,
                    speaker: ana.id),
            ],
            speakers: [ana])

        XCTAssertEqual(cues[0].displayText, "Ana -> Ops: A -> B es la ruta")
        XCTAssertFalse(cues[0].displayText.contains("\n"))
        XCTAssertFalse(cues[0].displayText.contains("-->"))

        let extended = SubtitleExport.inlineText("client ---> server ----> proxy")
        XCTAssertEqual(extended, "client -> server -> proxy")
        XCTAssertFalse(extended.contains("-->"))
    }

    func testNonLexicalRowsStayOut() {
        let cues = SubtitleExport.cues(
            segments: [
                segment(".", start: 0, end: 1),
                segment("contenido real", start: 1, end: 2)
            ],
            speakers: [])
        XCTAssertEqual(cues.map(\.text), ["contenido real"])
    }

    func testVTTCarriesHeaderAndPeriodSeparators() {
        let rendered = SubtitleExport.render(
            .vtt,
            segments: [segment("hola", start: 0, end: 1.5)],
            speakers: [])
        XCTAssertTrue(rendered.hasPrefix("WEBVTT\n\n"))
        XCTAssertTrue(rendered.contains("00:00:00.000 --> 00:00:01.500"))
        XCTAssertFalse(rendered.contains(","), "VTT rejects comma separators")
    }

    func testCorrectionProvenanceMarksCuesWithoutBreakingSRTGrammar() throws {
        let accepted = segment("accepted words", start: 0, end: 1)
        let corrected = segment("corrected words", start: 1, end: 2)
        let revision = try XCTUnwrap(TranscriptCorrectionRevision(
            rawValue: String(repeating: "a", count: 64)))
        let provenance = TranscriptCorrectionExportProvenance(
            baseTranscriptRevision: 4,
            correctionRevision: revision,
            activeCorrectionIDs: [UUID()],
            sourceSegmentIDsByExportedSegmentID: [corrected.id: [accepted.id]])

        let rendered = SubtitleExport.render(
            .srt,
            segments: [accepted, corrected],
            speakers: [],
            correctionProvenance: provenance)

        XCTAssertTrue(
            rendered.hasPrefix("1\n00:00:00,000 --> 00:00:01,000\naccepted words"),
            "SRT must begin with a numbered cue, never a non-standard NOTE block")
        XCTAssertTrue(rendered.contains("[Corrected] corrected words"))
        XCTAssertFalse(rendered.contains("NOTE Portavoz"))
        XCTAssertEqual(
            SubtitleExport.cues(
                segments: [accepted, corrected],
                speakers: [],
                correctedSegmentIDs: Set([corrected.id])).count,
            2,
            "accepted and corrected rows must not merge into one ambiguous cue")
    }

    func testVTTIncludesPortableCorrectionNoteAndVisibleCueMarker() throws {
        let corrected = segment("texto corregido", start: 2, end: 4)
        let revision = try XCTUnwrap(TranscriptCorrectionRevision(
            rawValue: String(repeating: "b", count: 64)))
        let provenance = TranscriptCorrectionExportProvenance(
            baseTranscriptRevision: 7,
            correctionRevision: revision,
            activeCorrectionIDs: [UUID(), UUID()],
            sourceSegmentIDsByExportedSegmentID: [corrected.id: [corrected.id]])

        let rendered = SubtitleExport.render(
            .vtt,
            segments: [corrected],
            speakers: [],
            correctionProvenance: provenance)

        XCTAssertTrue(rendered.hasPrefix("WEBVTT\n\nNOTE Portavoz"))
        XCTAssertTrue(rendered.contains("Accepted transcript revision: 7"))
        XCTAssertTrue(rendered.contains("Applied corrections: 2"))
        XCTAssertTrue(rendered.contains("[Corrected] texto corregido"))
    }

    func testCueNeverEndsBeforeItStarts() {
        let rendered = SubtitleExport.render(
            .vtt, segments: [segment("hola", start: 5, end: 3)], speakers: [])

        XCTAssertTrue(rendered.contains("00:00:05.000 --> 00:00:05.000"))
    }

    func testSpanishVTTAndSRTLocalizeNotesAndCorrectedTag() throws {
        let accepted = segment("texto original", start: 0, end: 1)
        let corrected = segment("texto corregido", start: 1, end: 2)
        let revision = try XCTUnwrap(TranscriptCorrectionRevision(
            rawValue: String(repeating: "e", count: 64)))
        let provenance = TranscriptCorrectionExportProvenance(
            baseTranscriptRevision: 9,
            correctionRevision: revision,
            activeCorrectionIDs: [UUID()],
            sourceSegmentIDsByExportedSegmentID: [corrected.id: [accepted.id]])

        let vtt = SubtitleExport.render(
            .vtt,
            segments: [accepted, corrected],
            speakers: [],
            correctionProvenance: provenance,
            translationLanguage: "es",
            language: "es-CO")
        XCTAssertTrue(vtt.hasPrefix("WEBVTT\n\nNOTE Portavoz traducción al español, hecha en este Mac\n\n"), vtt)
        XCTAssertTrue(vtt.contains("NOTE Portavoz procedencia de las correcciones de transcripción"), vtt)
        XCTAssertTrue(vtt.contains("Revisión de la transcripción aceptada: 9"), vtt)
        XCTAssertTrue(vtt.contains("Revisión de correcciones: \(revision.rawValue)"), vtt)
        XCTAssertTrue(vtt.contains("Correcciones aplicadas: 1"), vtt)
        XCTAssertTrue(vtt.contains(
            "El texto corregido es una capa local. La transcripción aceptada y el audio original no cambian."), vtt)
        XCTAssertTrue(vtt.contains("[Corregido] texto corregido"), vtt)
        for leaked in ["[Corrected]", "translation, made on this Mac", "Accepted transcript revision"] {
            XCTAssertFalse(vtt.contains(leaked), "Spanish VTT leaked \(leaked)")
        }

        let srt = SubtitleExport.render(
            .srt,
            segments: [accepted, corrected],
            speakers: [],
            correctionProvenance: provenance,
            language: "es")
        XCTAssertTrue(srt.hasPrefix("1\n00:00:00,000 --> 00:00:01,000\ntexto original"), srt)
        XCTAssertTrue(srt.contains("[Corregido] texto corregido"), srt)
        XCTAssertFalse(srt.contains("[Corrected]"), srt)
        XCTAssertFalse(srt.contains("NOTE Portavoz"), srt)
    }

    func testLocalizedCorrectedTagCountsTowardTheCueLimit() {
        let row = segment(
            "Revisamos el plan del trimestre con calma y luego vemos los cambios del equipo nuevo",
            start: 0, end: 5)
        let cues = SubtitleExport.cues(
            segments: [row], speakers: [], correctedSegmentIDs: [row.id],
            correctedTag: MeetingExportLabels.spanish.subtitleCorrectedTag)

        XCTAssertEqual(cues.count, 2)
        for cue in cues {
            XCTAssertTrue(cue.displayText.hasPrefix("[Corregido] "))
            XCTAssertLessThanOrEqual(cue.displayText.count, SubtitleExport.maximumCueCharacters)
        }
    }

    func testTranscriptLanguageIsTheLanguageOfTheExportedRows() {
        func language(
            translation: String? = nil, meeting meetingLanguage: String?, summary: String? = nil
        ) -> String? {
            MeetingDocumentContent(
                meeting: Meeting(
                    id: meeting, title: "Sync", startedAt: Date(timeIntervalSince1970: 0),
                    language: meetingLanguage),
                speakers: [], segments: [],
                summary: nil, summaryVersion: nil, correctionProvenance: nil,
                translationLanguage: translation, storedSummaryLanguage: summary
            ).transcriptLanguage
        }

        XCTAssertEqual(language(translation: "en", meeting: "es", summary: "es"), "en")
        XCTAssertEqual(language(meeting: "en", summary: "es"), "en")
        XCTAssertEqual(language(meeting: "und", summary: "es-CO"), "es")
        XCTAssertNil(language(meeting: nil))
    }

    // MARK: - Oversized rows

    private func timed(
        _ words: [(text: String, start: TimeInterval, end: TimeInterval)],
        spaced: Bool = true, rowEnd: TimeInterval? = nil
    ) -> TranscriptSegment {
        let words = words.map {
            TimedWord(text: $0.text, startTime: $0.start, endTime: $0.end, hasLeadingSpace: spaced)
        }
        return TranscriptSegment(
            meetingID: meeting, channel: .system, text: TimedWord.joinedText(words),
            startTime: 0, endTime: rowEnd ?? words.last?.endTime ?? 0, words: words)
    }

    func testOversizedRowBecomesCaptionSizedCuesWithoutLosingText() {
        let ana = Speaker(meetingID: meeting, label: "S1", displayName: "Ana")
        let text = "Hoy revisamos el lanzamiento del trimestre y confirmamos los tiempos de entrega. "
            + "También validamos las pruebas locales, el rendimiento del motor y la calidad del audio. "
            + "Al final acordamos publicar la nota esta misma tarde."
        let row = segment(text, start: 0, end: 15, speaker: ana.id)

        let cues = SubtitleExport.cues(
            segments: [row], speakers: [ana], correctedSegmentIDs: [row.id])

        XCTAssertGreaterThanOrEqual(cues.count, 3)
        XCTAssertEqual(cues.map(\.text).joined(separator: " "), text)
        XCTAssertEqual(cues.first?.start, 0)
        XCTAssertEqual(cues.last?.end, 15)
        for cue in cues {
            XCTAssertLessThanOrEqual(cue.end - cue.start, 6.001)
            XCTAssertLessThanOrEqual(cue.displayText.count, 84)
            let lines = cue.displayText.components(separatedBy: "\n")
            XCTAssertLessThanOrEqual(lines.count, 2)
            // Lines aim for 42 characters; a word can push one slightly past it.
            XCTAssertTrue(lines.allSatisfy { $0.count <= 48 }, cue.displayText)
        }
        XCTAssertTrue(cues[0].displayText.hasPrefix("[Corrected] Ana: Hoy"))
        for cue in cues.dropFirst() {
            XCTAssertTrue(cue.displayText.hasPrefix("[Corrected] "))
            XCTAssertFalse(cue.displayText.contains("Ana"), "the speaker shows once per row")
        }
    }

    func testAwkwardTextKeepsEveryCharacterAndOrderedTimes() {
        let giant = String(repeating: "x", count: 100)
        let samples: [String: String] = [
            "emoji and combining marks":
                Array(repeating: "👩‍👩‍👧‍👦e\u{0301}", count: 60).joined(separator: " "),
            "unspaced Japanese": String(repeating: "今日は新しい会議の予定を確認します。", count: 8),
            "decomposed Japanese":
                String(repeating: "か\u{3099}くせいの👩‍👩‍👧‍👦会議e\u{0301}です", count: 12),
            "mixed scripts": String(repeating: "OK 今日はAPIの会議です。Let's go ", count: 6)
                .trimmingCharacters(in: .whitespaces),
            "oversized word": "antes \(giant) después de la palabra enorme",
            "only an oversized word": giant,
            "two thousand words": (0..<2_000).map { "palabra\($0)" }.joined(separator: " "),
        ]
        func compact(_ text: String) -> String { text.filter { !$0.isWhitespace } }

        for (name, text) in samples {
            let speaker = Speaker(meetingID: meeting, label: "S1", displayName: "Ana")
            let end = 2 + Double(text.count) / 15
            let cues = SubtitleExport.cues(
                segments: [segment(text, start: 2, end: end, speaker: speaker.id)],
                speakers: [speaker])

            XCTAssertEqual(compact(cues.map(\.text).joined()), compact(text), name)
            XCTAssertEqual(
                compact(cues.map(\.displayText).joined()), compact("Ana: " + text), name)
            XCTAssertEqual(cues.first?.start, 2, name)
            XCTAssertEqual(cues.last?.end ?? 0, end, accuracy: 0.001, name)
            for cue in cues {
                XCTAssertGreaterThan(cue.end, cue.start, name)
                XCTAssertTrue(
                    cue.displayText.count <= 84 || cue.text.contains(giant), name)
            }
            for (cue, next) in zip(cues, cues.dropFirst()) {
                XCTAssertLessThanOrEqual(cue.end, next.start, name)
            }
        }
    }

    func testOverlappingSpeakerKeepsStartsAscendingAndVoicesAttributed() {
        let ana = Speaker(meetingID: meeting, label: "S1", displayName: "Ana")
        let luis = Speaker(meetingID: meeting, label: "S2", displayName: "Luis")
        let long = "Revisamos el plan del trimestre con calma. Luego vemos los cambios del equipo. "
            + "Después cerramos los acuerdos de la semana. Al final publicamos la nota para todos."

        let cues = SubtitleExport.cues(
            segments: [
                segment(long, start: 0, end: 15, speaker: ana.id),
                segment("Sí, claro", start: 5, end: 6, speaker: luis.id),
            ],
            speakers: [ana, luis])

        XCTAssertEqual(cues.map(\.start), cues.map(\.start).sorted())
        let resumed = cues.drop { $0.speaker != "Luis" }.dropFirst().first
        XCTAssertEqual(resumed?.speaker, "Ana", "an unlabeled piece would read as Luis")
        XCTAssertEqual(cues.last?.speakerID, ana.id)
        XCTAssertNil(cues.last?.speaker)
    }

    func testRowInsideASplitRowKeepsItsOwnTime() {
        let long = "Revisamos el plan del trimestre con calma. Luego vemos los cambios del equipo. "
            + "Al final publicamos la nota."
        let cues = SubtitleExport.cues(
            segments: [segment(long, start: 0, end: 15), segment("Sí", start: 4, end: 5)],
            speakers: [])

        XCTAssertEqual(cues.filter { $0.text.contains("Sí") }.map(\.start), [4])
    }

    func testLongSpeakerNameLeavesRoomForALineOfSpeech() {
        let speaker = Speaker(
            meetingID: meeting, label: "S1", displayName: String(repeating: "N", count: 90))
        let short = SubtitleExport.cues(
            segments: [segment("hola mundo", start: 0, end: 2, speaker: speaker.id)],
            speakers: [speaker])
        XCTAssertEqual(short.map(\.text), ["hola mundo"])

        let long = SubtitleExport.cues(
            segments: [segment(
                "Revisamos el plan del trimestre con calma y luego vemos los cambios del equipo",
                start: 0, end: 5, speaker: speaker.id)],
            speakers: [speaker])
        XCTAssertEqual(long.count, 2)
    }

    func testPerCharacterTimingsNeverCutInsideAWord() {
        let characters = "今日は新しい会議の予定を確認します".enumerated().map {
            (text: String($1), start: Double($0) * 0.6, end: Double($0 + 1) * 0.6)
        }
        let cues = SubtitleExport.cues(segments: [timed(characters, spaced: false)], speakers: [])

        XCTAssertEqual(cues.map(\.text), ["今日は新しい会議の", "予定を確認します"])
        XCTAssertEqual(cues.last?.start ?? 0, 5.4, accuracy: 0.001)
    }

    func testStoredWordTimingsCutAtSentencesWithExactTimes() {
        let cues = SubtitleExport.cues(
            segments: [timed([
                ("Primero", 0.2, 0.6), ("revisamos", 0.6, 1.4), ("el", 1.4, 1.6), ("plan.", 1.6, 2.4),
                ("Luego", 3.1, 3.6), ("vemos", 3.6, 4.2), ("los", 4.2, 4.5), ("cambios,", 4.5, 5.4),
                ("las", 5.9, 6.2), ("pruebas", 6.2, 7.0), ("y", 7.0, 7.2), ("el", 7.2, 7.4),
                ("estado.", 7.4, 8.3),
            ])],
            speakers: [])

        XCTAssertEqual(
            cues.map(\.text),
            ["Primero revisamos el plan.", "Luego vemos los cambios, las pruebas y el estado."])
        XCTAssertEqual(cues.map(\.start), [0.2, 3.1])
        XCTAssertEqual(cues.map(\.end), [2.4, 8.3])
    }

    func testStoredWordTimingsCutAtAPauseWhenNothingIsPunctuated() {
        let cues = SubtitleExport.cues(
            segments: [timed([
                ("uno", 0, 0.8), ("dos", 0.8, 1.6), ("tres", 1.6, 3.5), ("cuatro", 4.2, 5.0),
                ("cinco", 5.0, 5.8), ("seis", 5.8, 6.7), ("siete", 6.7, 7.5),
            ])],
            speakers: [])

        XCTAssertEqual(cues.map(\.text), ["uno dos tres", "cuatro cinco seis siete"])
    }

    func testNoPieceFlickers() {
        // The last word alone would show for 0.5 s.
        let tail = SubtitleExport.cues(
            segments: [timed([
                ("uno", 0, 2), ("dos", 2, 4), ("tres", 4, 5), ("cuatro", 5, 5.9), ("fin", 5.9, 6.4),
            ])],
            speakers: [])
        XCTAssertEqual(tail.map(\.text), ["uno dos tres", "cuatro fin"])

        // A short word on its own stays up into the silence that follows it.
        let isolated = SubtitleExport.cues(
            segments: [timed([("Sí", 0, 0.2), ("continuamos", 7, 9)])], speakers: [])
        XCTAssertEqual(isolated.map(\.end), [1, 9])
    }

    func testWordGluedToThePreviousOneNeverStartsACue() {
        let words = [
            TimedWord(text: "Son", startTime: 0, endTime: 3),
            TimedWord(text: "1", startTime: 3, endTime: 5.5),
            TimedWord(text: ",000", startTime: 5.5, endTime: 7, hasLeadingSpace: false),
            TimedWord(text: "pesos", startTime: 7, endTime: 9),
        ]
        let row = TranscriptSegment(
            meetingID: meeting, channel: .system, text: "Son 1,000 pesos",
            startTime: 0, endTime: 9, words: words)

        XCTAssertEqual(
            SubtitleExport.cues(segments: [row], speakers: []).map(\.text), ["Son", "1,000 pesos"])
    }

    func testUnusableWordTimingsFallBackToTheWholeRowSpan() {
        let unusable: [String: TranscriptSegment] = [
            "overlapping": timed([("uno", 0, 9), ("dos", 0.5, 1.5), ("tres", 1.6, 2.5)], rowEnd: 9),
            "backward": timed([("uno", 0, 3), ("dos", 6, 9), ("tres", 2, 4)], rowEnd: 9),
            "no duration": timed([("uno", 0, 0), ("dos", 9, 9), ("tres", 9, 9)], rowEnd: 9),
            "sanitized": timed([("uno", 0, 3), ("-->", 3, 6), ("tres", 6, 9)], rowEnd: 9),
        ]
        for (name, row) in unusable {
            let cues = SubtitleExport.cues(segments: [row], speakers: [])
            XCTAssertGreaterThan(cues.count, 1, name)
            XCTAssertEqual(cues.first?.start, 0, name)
            XCTAssertEqual(cues.last?.end, 9, name)
            for cue in cues {
                XCTAssertGreaterThan(cue.end, cue.start, name)
                XCTAssertFalse(cue.text.contains("-->"), name)
            }
        }
    }

    func testWrappedVTTCueEscapesEntitiesInOneBlock() {
        let rendered = SubtitleExport.render(
            .vtt,
            segments: [segment(
                "Team R&D <alpha> reviews the migration plan > beta release today", start: 0, end: 4)],
            speakers: [])

        XCTAssertTrue(rendered.hasSuffix("""
            00:00:00.000 --> 00:00:04.000
            Team R&amp;D &lt;alpha&gt; reviews the
            migration plan &gt; beta release today

            """), rendered)
    }
}
