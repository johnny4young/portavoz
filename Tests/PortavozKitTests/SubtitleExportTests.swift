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

    func testOversizedUntimedRowSplitsWithinLimitsAndPreservesText() {
        let ana = Speaker(meetingID: meeting, label: "S1", displayName: "Ana")
        let text = "Hoy revisamos el lanzamiento del trimestre y confirmamos los tiempos de entrega. "
            + "Tambien validamos las pruebas locales, el rendimiento del motor y la calidad del audio. "
            + "Al final acordamos publicar la nota esta misma tarde."
        XCTAssertGreaterThan(text.count, 200)

        let cues = SubtitleExport.cues(
            segments: [segment(text, start: 0, end: 15, speaker: ana.id)],
            speakers: [ana])

        XCTAssertGreaterThanOrEqual(cues.count, 3)
        XCTAssertEqual(cues.map(\.text).joined(separator: " "), text)
        XCTAssertEqual(cues.first?.speaker, "Ana")
        for (index, cue) in cues.enumerated() {
            if index > 0 {
                XCTAssertNil(cue.speaker, "continuations must omit the repeated speaker prefix")
                XCTAssertEqual(cue.speakerID, ana.id)
                XCTAssertGreaterThanOrEqual(cue.start, cues[index - 1].end - 0.0001)
            }
            XCTAssertLessThanOrEqual(cue.end - cue.start, SubtitleExport.maximumCueSeconds + 0.0001)
            XCTAssertLessThanOrEqual(cue.unwrappedDisplayText.count, SubtitleExport.maximumCueCharacters)
            let lines = cue.displayText.components(separatedBy: "\n")
            XCTAssertLessThanOrEqual(lines.count, 2)
            for line in lines {
                XCTAssertLessThanOrEqual(line.count, SubtitleExport.maximumLineCharacters)
            }
            XCTAssertFalse(cue.displayText.contains("\n\n"))
        }
        XCTAssertEqual(cues.first?.start, 0)
        XCTAssertEqual(cues.last?.end, 15)
    }

    func testOversizedWordTimedRowPrefersPunctuationAndPausesWithExactTimestamps() {
        let rawWords: [(String, TimeInterval, TimeInterval)] = [
            ("Primero", 0.0, 0.5), ("revisamos", 0.5, 1.1), ("el", 1.1, 1.3),
            ("plan", 1.3, 1.7), ("general", 1.7, 2.3), ("del", 2.3, 2.5),
            ("proyecto.", 2.5, 3.2),
            ("Luego", 3.6, 4.0), ("vemos", 4.0, 4.5), ("los", 4.5, 4.7),
            ("cambios,", 4.7, 5.2), ("las", 5.7, 5.9), ("pruebas", 5.9, 6.5),
            ("y", 6.5, 6.7), ("el", 6.7, 6.9), ("estado", 6.9, 7.5),
            ("de", 7.5, 7.8), ("cada", 7.8, 8.4), ("area.", 8.4, 9.2),
            ("Finalmente", 9.7, 10.5), ("cerramos", 10.5, 11.2), ("los", 11.2, 11.5),
            ("acuerdos", 11.5, 12.3), ("para", 12.3, 12.7), ("la", 12.7, 12.9),
            ("siguiente", 12.9, 13.7), ("semana", 13.7, 14.3), ("entera.", 14.3, 15.0),
        ]
        let words = rawWords.map { TimedWord(text: $0.0, startTime: $0.1, endTime: $0.2) }
        let fullText = TimedWord.joinedText(words)
        let seg = TranscriptSegment(
            meetingID: meeting, channel: .system, text: fullText,
            startTime: 0, endTime: 15, isFinal: true, words: words)

        let cues = SubtitleExport.cues(segments: [seg], speakers: [])

        XCTAssertEqual(cues.count, 3)
        XCTAssertTrue(cues[0].text.hasSuffix("proyecto."))
        XCTAssertEqual(cues[0].start, 0.0)
        XCTAssertEqual(cues[0].end, 3.2)
        XCTAssertTrue(cues[1].text.hasPrefix("Luego"))
        XCTAssertTrue(cues[1].text.hasSuffix("area."))
        XCTAssertEqual(cues[1].start, 3.6)
        XCTAssertEqual(cues[1].end, 9.2)
        XCTAssertTrue(cues[2].text.hasPrefix("Finalmente"))
        XCTAssertEqual(cues[2].start, 9.7)
        XCTAssertEqual(cues[2].end, 15.0)
    }

    func testOversizedWordTimedRowCutsAtLargestPauseInTailWhenNoPunctuationFits() {
        let words: [TimedWord] = [
            TimedWord(text: "uno", startTime: 0.0, endTime: 0.8),
            TimedWord(text: "dos", startTime: 0.85, endTime: 1.6),
            TimedWord(text: "tres", startTime: 1.65, endTime: 2.5),
            TimedWord(text: "cuatro", startTime: 2.55, endTime: 3.5),
            TimedWord(text: "cinco", startTime: 3.55, endTime: 4.3),
            TimedWord(text: "seis", startTime: 5.0, endTime: 5.8),
            TimedWord(text: "siete", startTime: 5.85, endTime: 6.7),
            TimedWord(text: "ocho", startTime: 6.75, endTime: 7.5),
            TimedWord(text: "nueve", startTime: 7.55, endTime: 8.3),
        ]
        let seg = TranscriptSegment(
            meetingID: meeting, channel: .system, text: TimedWord.joinedText(words),
            startTime: 0, endTime: 8.3, isFinal: true, words: words)

        let cues = SubtitleExport.cues(segments: [seg], speakers: [])

        XCTAssertEqual(cues.count, 2)
        XCTAssertEqual(cues[0].text, "uno dos tres cuatro cinco")
        XCTAssertEqual(cues[0].end, 4.3)
        XCTAssertEqual(cues[1].text, "seis siete ocho nueve")
        XCTAssertEqual(cues[1].start, 5.0)
    }

    func testSpeakerPrefixCountsOnFirstPieceAndIsNotRepeatedOrOrphaned() {
        let longSpeaker = Speaker(
            meetingID: meeting,
            label: "S1",
            displayName: "Alejandro Fernandez de la Torre")
        let text = "Este es un mensaje bastante largo que supera el limite de ochenta y cuatro caracteres."
        let cues = SubtitleExport.cues(
            segments: [segment(text, start: 0, end: 8, speaker: longSpeaker.id)],
            speakers: [longSpeaker])

        XCTAssertGreaterThanOrEqual(cues.count, 2)
        XCTAssertEqual(cues[0].speaker, longSpeaker.displayName)
        XCTAssertNil(cues[1].speaker)
        XCTAssertEqual(cues[1].speakerID, longSpeaker.id)
        XCTAssertLessThanOrEqual(cues[0].unwrappedDisplayText.count, SubtitleExport.maximumCueCharacters)
        XCTAssertFalse(cues[0].displayText.hasPrefix("\(longSpeaker.displayName ?? ""):\n"))
        XCTAssertEqual(cues.map(\.text).joined(separator: " "), text)
    }

    func testCorrectedSplitRowPreservesMarkerOnContinuationsWithoutRepeatingSpeaker() {
        let ana = Speaker(meetingID: meeting, label: "S1", displayName: "Ana")
        let text = "Esta fila corregida tiene texto suficiente para dividirse en dos subtitulos distintos y claros."
        let seg = segment(text, start: 0, end: 9, speaker: ana.id)
        let cues = SubtitleExport.cues(
            segments: [seg],
            speakers: [ana],
            correctedSegmentIDs: Set([seg.id]))

        XCTAssertGreaterThanOrEqual(cues.count, 2)
        XCTAssertTrue(cues[0].displayText.hasPrefix("[Corrected] Ana: "))
        XCTAssertTrue(cues[1].displayText.hasPrefix("[Corrected] "))
        XCTAssertFalse(cues[1].displayText.hasPrefix("[Corrected] Ana: "))
        XCTAssertTrue(cues[1].isCorrected)
        XCTAssertEqual(cues[1].speakerID, ana.id)
        XCTAssertFalse(cues[0].displayText.hasPrefix("[Corrected] Ana:\n"))
    }

    func testLongSpeakerPrefixNearCapStillEmitsSpokenWordsWithoutLooping() {
        let veryLongName = String(repeating: "N", count: 90)
        let speaker = Speaker(meetingID: meeting, label: "S1", displayName: veryLongName)
        let seg = segment("hola mundo de prueba", start: 0, end: 4, speaker: speaker.id)

        let cues = SubtitleExport.cues(segments: [seg], speakers: [speaker])

        XCTAssertGreaterThanOrEqual(cues.count, 2)
        XCTAssertEqual(cues[0].speaker, veryLongName)
        XCTAssertEqual(cues.map(\.text).joined(separator: " "), "hola mundo de prueba")
        XCTAssertFalse(cues[0].displayText.hasPrefix("\(veryLongName):\n"))
    }

    func testSingleOversizedWordAndLineStayIntact() {
        let giant = String(repeating: "x", count: 100)
        let longSingle = String(repeating: "y", count: 55)
        let ana = Speaker(meetingID: meeting, label: "S1", displayName: "Ana")
        let cues = SubtitleExport.cues(
            segments: [
                segment(giant, start: 0, end: 15, speaker: ana.id),
                segment(longSingle, start: 15, end: 18, speaker: ana.id),
            ],
            speakers: [ana])

        XCTAssertEqual(cues.count, 2)
        XCTAssertEqual(cues[0].text, giant)
        XCTAssertFalse(cues[0].displayText.contains("\n"))
        XCTAssertEqual(cues[1].text, longSingle)
        XCTAssertFalse(cues[1].displayText.contains("\n"))
    }

    func testTrailingShortPieceRebalancesWhenCapsAllow() {
        let words = [
            TimedWord(text: "primero", startTime: 0.0, endTime: 1.0),
            TimedWord(text: "segundo", startTime: 1.0, endTime: 2.0),
            TimedWord(text: "tercero", startTime: 2.0, endTime: 3.0),
            TimedWord(text: "cuarto", startTime: 3.0, endTime: 4.0),
            TimedWord(text: "quinto", startTime: 4.0, endTime: 5.0),
            TimedWord(text: "sexto", startTime: 5.0, endTime: 5.9),
            TimedWord(text: "final", startTime: 5.9, endTime: 6.4),
        ]
        let seg = TranscriptSegment(
            meetingID: meeting, channel: .system, text: TimedWord.joinedText(words),
            startTime: 0, endTime: 6.4, isFinal: true, words: words)

        let cues = SubtitleExport.cues(segments: [seg], speakers: [])

        XCTAssertEqual(cues.count, 2)
        XCTAssertGreaterThanOrEqual(cues[0].end - cues[0].start, SubtitleExport.minimumCueSeconds)
        XCTAssertGreaterThanOrEqual(cues[1].end - cues[1].start, SubtitleExport.minimumCueSeconds)
        XCTAssertLessThanOrEqual(cues[0].end - cues[0].start, SubtitleExport.maximumCueSeconds)
        XCTAssertLessThanOrEqual(cues[1].end - cues[1].start, SubtitleExport.maximumCueSeconds)
    }

    func testUnspacedCJKWordTimedAndUntimedSplitWithoutAddingSpaces() {
        let cjkText = String(repeating: "今日は新しい会議の予定を確認します。", count: 5)
        let untimedCues = SubtitleExport.cues(
            segments: [segment(cjkText, start: 0, end: 12)],
            speakers: [])

        XCTAssertGreaterThanOrEqual(untimedCues.count, 2)
        XCTAssertEqual(untimedCues.map(\.text).joined(), cjkText)
        XCTAssertFalse(untimedCues.map(\.text).joined().contains(" "))
        for cue in untimedCues {
            XCTAssertLessThanOrEqual(cue.end - cue.start, SubtitleExport.maximumCueSeconds + 0.0001)
            XCTAssertLessThanOrEqual(cue.unwrappedDisplayText.count, SubtitleExport.maximumCueCharacters)
            let lines = cue.displayText.components(separatedBy: "\n")
            XCTAssertLessThanOrEqual(lines.count, 2)
            for line in lines {
                XCTAssertLessThanOrEqual(line.count, SubtitleExport.maximumLineCharacters)
            }
        }

        let unit = "今日は会議です。"
        var timedWords: [TimedWord] = []
        for idx in 0..<12 {
            let start = Double(idx)
            timedWords.append(TimedWord(
                text: unit,
                startTime: start,
                endTime: start + 1.0,
                hasLeadingSpace: false))
        }
        let joined = TimedWord.joinedText(timedWords)
        let timedCues = SubtitleExport.cues(
            segments: [TranscriptSegment(
                meetingID: meeting, channel: .system, text: joined,
                startTime: 0, endTime: 12, isFinal: true, words: timedWords)],
            speakers: [])

        XCTAssertGreaterThanOrEqual(timedCues.count, 2)
        XCTAssertEqual(timedCues.map(\.text).joined(), joined)
        XCTAssertFalse(timedCues.map(\.text).joined().contains(" "))
    }

    func testEmojiAndCombiningMarksCountExtendedGraphemeClusters() {
        let cluster = "👩‍👩‍👧‍👦e\u{0301}"
        let line = Array(repeating: cluster, count: 40).joined(separator: " ")
        XCTAssertEqual(line.count, 40 * 2 + 39)
        let cues = SubtitleExport.cues(
            segments: [segment(line, start: 0, end: 4)],
            speakers: [])

        XCTAssertGreaterThanOrEqual(cues.count, 2)
        XCTAssertEqual(cues.map(\.text).joined(separator: " "), line)
        for cue in cues {
            XCTAssertLessThanOrEqual(cue.unwrappedDisplayText.count, SubtitleExport.maximumCueCharacters)
        }
    }

    func testArrowSanitizationWithWordTimingsFallsBackSafely() {
        let words = [
            TimedWord(text: "A", startTime: 0, endTime: 1),
            TimedWord(text: "-->", startTime: 1, endTime: 2),
            TimedWord(text: "B", startTime: 2, endTime: 3),
            TimedWord(text: "continuacion", startTime: 3, endTime: 5),
            TimedWord(text: "larga", startTime: 5, endTime: 7),
            TimedWord(text: "final", startTime: 7, endTime: 9),
        ]
        let seg = TranscriptSegment(
            meetingID: meeting, channel: .system, text: TimedWord.joinedText(words),
            startTime: 0, endTime: 9, isFinal: true, words: words)

        let cues = SubtitleExport.cues(segments: [seg], speakers: [])

        XCTAssertGreaterThanOrEqual(cues.count, 2)
        for cue in cues {
            XCTAssertFalse(cue.displayText.contains("-->"))
        }
        XCTAssertTrue(cues.map(\.text).joined(separator: " ").contains("A -> B"))
    }

    func testWebVTTEscapesEntitiesAndPreservesSingleLineWrap() {
        let text = "Team R&D <alpha> reviews the migration plan > beta release today"
        let rendered = SubtitleExport.render(
            .vtt,
            segments: [segment(text, start: 0, end: 4)],
            speakers: [])

        XCTAssertTrue(rendered.contains("R&amp;D &lt;alpha&gt;"))
        XCTAssertTrue(rendered.contains("&gt; beta"))
        let cueBlocks = rendered
            .trimmingCharacters(in: .newlines)
            .components(separatedBy: "\n\n")
            .filter { $0.contains("-->") }
        XCTAssertEqual(cueBlocks.count, 1)
        let lines = cueBlocks[0].components(separatedBy: "\n")
        XCTAssertEqual(lines.count, 3, "timestamp line plus two wrapped caption lines")
        XCTAssertFalse(lines[1].isEmpty)
        XCTAssertFalse(lines[2].isEmpty)
    }

    func testZeroDurationOversizedRowSplitsByCharactersWithoutInvalidBounds() {
        let text = String(repeating: "palabra ", count: 14).trimmingCharacters(in: .whitespaces)
        XCTAssertGreaterThan(text.count, SubtitleExport.maximumCueCharacters)

        let cues = SubtitleExport.cues(
            segments: [segment(text, start: 5, end: 3)],
            speakers: [])

        XCTAssertGreaterThanOrEqual(cues.count, 2)
        XCTAssertEqual(cues.map(\.text).joined(separator: " "), text)
        for cue in cues {
            XCTAssertEqual(cue.start, 5)
            XCTAssertEqual(cue.end, 5)
            XCTAssertLessThanOrEqual(cue.unwrappedDisplayText.count, SubtitleExport.maximumCueCharacters)
        }
    }

    func testLargeOversizedRowCompletesLinearly() {
        let words = (0..<2000).map { "word\($0)" }
        let text = words.joined(separator: " ")
        let cues = SubtitleExport.cues(
            segments: [segment(text, start: 0, end: 600)],
            speakers: [])

        XCTAssertGreaterThan(cues.count, 100)
        XCTAssertEqual(cues.map(\.text).joined(separator: " "), text)
    }

    func testMixedSpacedAndUnspacedCueWrapsBalancedWithinLineCap() {
        let text = "OK 今日は新しい会議の予定を確認します。明日の朝にまた確認しましょう。今日の会議は以上です。"
        XCTAssertGreaterThan(text.count, SubtitleExport.maximumLineCharacters)
        let cues = SubtitleExport.cues(
            segments: [segment(text, start: 0, end: 5)],
            speakers: [])

        XCTAssertEqual(cues.count, 1)
        let lines = cues[0].displayText.components(separatedBy: "\n")
        XCTAssertEqual(lines.count, 2)
        for line in lines {
            XCTAssertLessThanOrEqual(line.count, SubtitleExport.maximumLineCharacters)
        }
        XCTAssertEqual(lines.joined(), text)
    }

    func testMixedSpacedAndUnspacedCueWithSpeakerPrefixFitsBothLinesWithinLineCap() {
        let fernando = Speaker(meetingID: meeting, label: "S1", displayName: "Fernando")
        let text = "OK 今日は新しい会議の予定を確認します。明日の朝にまた確認しましょう。今日の会議は以上です。来週の準備と資料の確認お願いします。"
        XCTAssertEqual(text.count, 65)
        let cues = SubtitleExport.cues(
            segments: [segment(text, start: 0, end: 5, speaker: fernando.id)],
            speakers: [fernando])

        XCTAssertEqual(cues.count, 1)
        let lines = cues[0].displayText.components(separatedBy: "\n")
        XCTAssertEqual(lines.count, 2)
        for line in lines {
            XCTAssertLessThanOrEqual(line.count, SubtitleExport.maximumLineCharacters)
        }
        XCTAssertEqual(lines.joined(), "Fernando: \(text)")
    }

    func testFollowingShortRowNeverMergesIntoSplitContinuationAndRepeatsSpeaker() {
        let ana = Speaker(meetingID: meeting, label: "S1", displayName: "Ana")
        let longText = "Esta fila es suficientemente larga para dividirse en dos subtitulos distintos y claros ahora."
        let cues = SubtitleExport.cues(
            segments: [
                segment(longText, start: 0, end: 7, speaker: ana.id),
                segment("si", start: 7, end: 7.5, speaker: ana.id),
            ],
            speakers: [ana])

        XCTAssertGreaterThanOrEqual(cues.count, 3)
        XCTAssertEqual(cues[0].speaker, "Ana")
        XCTAssertNil(cues[cues.count - 2].speaker)
        XCTAssertEqual(cues.last?.speaker, "Ana")
        XCTAssertEqual(cues.last?.text, "si")
    }

    func testOverlappingAndUnsortedAlignedWordsFallBackWithoutTruncatingDuration() {
        let nestedWords = [
            TimedWord(text: "longword", startTime: 0.0, endTime: 10.0),
            TimedWord(text: "nested", startTime: 0.5, endTime: 1.5),
            TimedWord(text: "after", startTime: 1.6, endTime: 2.5),
        ]
        let nested = TranscriptSegment(
            meetingID: meeting, channel: .system, text: TimedWord.joinedText(nestedWords),
            startTime: 0.0, endTime: 10.0, isFinal: true, words: nestedWords)
        let nestedCues = SubtitleExport.cues(segments: [nested], speakers: [])
        XCTAssertEqual(nestedCues.first?.start, 0.0)
        XCTAssertEqual(nestedCues.last?.end, 10.0)
        for cue in nestedCues {
            XCTAssertLessThanOrEqual(cue.end - cue.start, SubtitleExport.maximumCueSeconds + 0.0001)
        }

        let unsortedWords = [
            TimedWord(text: "one", startTime: 0.0, endTime: 3.0),
            TimedWord(text: "two", startTime: 3.0, endTime: 6.0),
            TimedWord(text: "three", startTime: 6.0, endTime: 9.0),
            TimedWord(text: "late", startTime: 2.0, endTime: 4.0),
        ]
        let unsorted = TranscriptSegment(
            meetingID: meeting, channel: .system, text: TimedWord.joinedText(unsortedWords),
            startTime: 0.0, endTime: 9.0, isFinal: true, words: unsortedWords)
        let unsortedCues = SubtitleExport.cues(segments: [unsorted], speakers: [])
        XCTAssertEqual(unsortedCues.first?.start, 0.0)
        XCTAssertEqual(unsortedCues.last?.end, 9.0)
        for cue in unsortedCues {
            XCTAssertLessThanOrEqual(cue.end - cue.start, SubtitleExport.maximumCueSeconds + 0.0001)
        }
    }

    func testPauseBreakInFirstSecondRespectsMinimumCueFloor() {
        let words = [
            TimedWord(text: "a", startTime: 0.0, endTime: 0.2),
            TimedWord(text: "b", startTime: 0.2, endTime: 0.4),
            TimedWord(text: "c", startTime: 0.8, endTime: 3.5),
            TimedWord(text: "d", startTime: 3.5, endTime: 6.2),
        ]
        let seg = TranscriptSegment(
            meetingID: meeting, channel: .system, text: TimedWord.joinedText(words),
            startTime: 0.0, endTime: 6.2, isFinal: true, words: words)

        let cues = SubtitleExport.cues(segments: [seg], speakers: [])
        XCTAssertGreaterThanOrEqual(cues[0].end - cues[0].start, SubtitleExport.minimumCueSeconds)
        XCTAssertEqual(cues[0].text, "a b c")
    }

    func testHugeFiniteDurationOverflowNeverEmitsNaNTimestamps() {
        let text = String(repeating: "palabra ", count: 14).trimmingCharacters(in: .whitespaces)
        let seg = segment(
            text,
            start: -Double.greatestFiniteMagnitude,
            end: Double.greatestFiniteMagnitude)

        let cues = SubtitleExport.cues(segments: [seg], speakers: [])
        XCTAssertGreaterThanOrEqual(cues.count, 2)
        for cue in cues {
            XCTAssertFalse(cue.start.isNaN)
            XCTAssertFalse(cue.end.isNaN)
        }
    }
}
