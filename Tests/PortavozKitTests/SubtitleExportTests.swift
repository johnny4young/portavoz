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

    func testInlineTextCollapsesLongDashRunsInOnePass() {
        let longArrow = String(repeating: "-", count: 5_000) + ">"
        let dashesOnly = String(repeating: "-", count: 5_000)

        XCTAssertEqual(SubtitleExport.inlineText(longArrow), "->")
        XCTAssertEqual(SubtitleExport.inlineText(dashesOnly), dashesOnly)
        XCTAssertEqual(SubtitleExport.inlineText("a -> b --x> c"), "a -> b --x> c")
    }

    func testTimestampGuardsNonFiniteNegativeAndOutOfRangeValues() {
        XCTAssertEqual(SubtitleExport.timestamp(.nan, separator: "."), "00:00:00.000")
        XCTAssertEqual(SubtitleExport.timestamp(.infinity, separator: ","), "00:00:00,000")
        XCTAssertEqual(SubtitleExport.timestamp(-.infinity, separator: "."), "00:00:00.000")
        XCTAssertEqual(SubtitleExport.timestamp(-42.5, separator: ","), "00:00:00,000")
        XCTAssertEqual(SubtitleExport.timestamp(0, separator: "."), "00:00:00.000")
        XCTAssertEqual(SubtitleExport.timestamp(9.223372036854776e15, separator: ","), "2562047788015:12:54,784")
        XCTAssertEqual(SubtitleExport.timestamp(.greatestFiniteMagnitude, separator: "."), "2562047788015:12:54.784")
    }

    func testCuesNeverInvertWhenTimesAreNonFinite() {
        let infEnd = SubtitleExport.render(
            .vtt, segments: [segment("inf end", start: 5, end: .infinity)], speakers: [])
        let nanEnd = SubtitleExport.render(
            .vtt, segments: [segment("nan end", start: 8, end: .nan)], speakers: [])
        let nanStart = SubtitleExport.render(
            .vtt, segments: [segment("nan start", start: .nan, end: 2)], speakers: [])

        XCTAssertTrue(infEnd.contains("00:00:05.000 --> 00:00:05.000"), infEnd)
        XCTAssertTrue(nanEnd.contains("00:00:08.000 --> 00:00:08.000"), nanEnd)
        XCTAssertTrue(nanStart.contains("00:00:00.000 --> 00:00:02.000"), nanStart)
    }

    func testVTTTranslationLanguageCannotInjectNewlinesOrCues() {
        let injected = "es\n\n00:00:00.000 --> 00:00:01.000\nInjected"
        let vtt = SubtitleExport.render(
            .vtt,
            segments: [segment("hola", start: 0, end: 1)],
            speakers: [],
            translationLanguage: injected)
        let header = vtt.components(separatedBy: "\n\n")[1]

        XCTAssertTrue(header.hasPrefix("NOTE Portavoz "))
        XCTAssertFalse(header.contains("\n"))
        XCTAssertFalse(header.contains("-->"))
        XCTAssertFalse(vtt.contains("00:00:00.000 --> 00:00:01.000\nInjected"))

        let blank = SubtitleExport.render(
            .vtt,
            segments: [segment("hola", start: 0, end: 1)],
            speakers: [],
            translationLanguage: " \n\t ")
        XCTAssertFalse(blank.contains("NOTE Portavoz"))
    }
}
