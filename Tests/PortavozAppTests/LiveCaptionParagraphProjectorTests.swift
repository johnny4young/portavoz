import Foundation
import PortavozCore
import XCTest

@testable import portavoz_app

final class LiveCaptionParagraphProjectorTests: XCTestCase {
    private let meetingID = MeetingID()

    private func row(
        _ text: String,
        channel: AudioChannel,
        start: TimeInterval,
        end: TimeInterval
    ) -> TranscriptSegment {
        TranscriptSegment(
            meetingID: meetingID,
            channel: channel,
            text: text,
            startTime: start,
            endTime: end,
            isFinal: true)
    }

    func testParagraphCapNeverSplitsASubwordContinuation() {
        let long = row(String(repeating: "palabra ", count: 52) + "anal", channel: .microphone, start: 0, end: 30)
        var continuation = row("izando", channel: .microphone, start: 30.1, end: 30.4)
        continuation.liveUpdateMode = .tokenContinuation

        let result = LiveCaptionParagraphProjector.project(
            captions: [long, continuation], liveSpeakerLabels: [:], translations: [:])

        XCTAssertEqual(result.segments.count, 1)
        XCTAssertTrue(result.segments[0].text.hasSuffix("analizando"))
    }

    func testConsecutiveMicrophoneRowsBecomeOneDisplayParagraph() {
        let first = row("I reviewed the plan.", channel: .microphone, start: 0, end: 1)
        let second = row("The release is tomorrow.", channel: .microphone, start: 1.3, end: 2)

        let result = LiveCaptionParagraphProjector.project(
            captions: [first, second],
            liveSpeakerLabels: [:],
            translations: [
                first.id: "Revisé el plan.",
                second.id: "El lanzamiento es mañana.",
            ])

        XCTAssertEqual(result.segments.count, 1)
        XCTAssertEqual(result.segments[0].id, first.id)
        XCTAssertEqual(
            result.segments[0].text,
            "I reviewed the plan. The release is tomorrow.")
        XCTAssertEqual(
            result.translations[first.id],
            "Revisé el plan. El lanzamiento es mañana.")
    }

    func testConsecutiveRowsWithSameStableRemoteVoiceBecomeOneParagraph() {
        let first = row("The schema is ready.", channel: .system, start: 0, end: 1)
        let second = row("I will open the PR.", channel: .system, start: 1.2, end: 2)

        let result = LiveCaptionParagraphProjector.project(
            captions: [first, second],
            liveSpeakerLabels: [first.id: "S1", second.id: "S1"],
            translations: [:])

        XCTAssertEqual(result.segments.count, 1)
        XCTAssertEqual(result.segments[0].text, "The schema is ready. I will open the PR.")
    }

    func testGenericThemRowsNeverMergeBeforeDiarizationKnowsTheVoice() {
        let first = row("Did that answer the question?", channel: .system, start: 0, end: 1)
        let second = row("Yes, thank you.", channel: .system, start: 1.1, end: 2)

        let result = LiveCaptionParagraphProjector.project(
            captions: [first, second],
            liveSpeakerLabels: [:],
            translations: [:])

        XCTAssertEqual(result.segments.map(\.id), [first.id, second.id])
    }

    func testDifferentStableVoicesNeverMerge() {
        let first = row("Speaker one.", channel: .system, start: 0, end: 1)
        let second = row("Speaker two.", channel: .system, start: 1.1, end: 2)

        let result = LiveCaptionParagraphProjector.project(
            captions: [first, second],
            liveSpeakerLabels: [first.id: "S1", second.id: "S2"],
            translations: [:])

        XCTAssertEqual(result.segments.map(\.id), [first.id, second.id])
    }

    func testLongPauseStartsANewParagraphForTheSameVoice() {
        let first = row("First topic.", channel: .microphone, start: 0, end: 1)
        let second = row("Later topic.", channel: .microphone, start: 7, end: 8)

        let result = LiveCaptionParagraphProjector.project(
            captions: [first, second],
            liveSpeakerLabels: [:],
            translations: [:])

        XCTAssertEqual(result.segments.map(\.id), [first.id, second.id])
    }

    func testProjectionOwnsBoundedRecentSourceWindow() {
        let rows = (0..<(LiveCaptionParagraphProjector.maximumSourceRows + 25)).map {
            row(
                "Remote turn \($0).",
                channel: .system,
                start: TimeInterval($0 * 5),
                end: TimeInterval($0 * 5 + 1))
        }
        let firstRetained = rows[rows.count - LiveCaptionParagraphProjector.maximumSourceRows]
        let result = LiveCaptionParagraphProjector.project(
            captions: rows,
            liveSpeakerLabels: [:],
            translations: [
                rows[0].id: "Dropped.",
                firstRetained.id: "Retained.",
            ])

        XCTAssertEqual(
            result.segments.map(\.id),
            Array(rows.suffix(LiveCaptionParagraphProjector.maximumSourceRows)).map(\.id))
        XCTAssertNil(result.translations[rows[0].id])
        XCTAssertEqual(result.translations[firstRetained.id], "Retained.")
    }

    func testVolatilePreviewCannotMergeWithCanonicalParagraphOrInheritTranslation() {
        let final = row("I had two questions.", channel: .microphone, start: 0, end: 1)
        var preview = row("Another...", channel: .microphone, start: 1, end: 2)
        preview.isFinal = false
        preview.liveUpdateMode = .rangeRevision
        let result = LiveCaptionParagraphProjector.project(
            captions: [final], liveSpeakerLabels: [:],
            translations: [final.id: "Tenía dos preguntas."],
            volatilePreviews: [preview])
        XCTAssertEqual(result.segments.map(\.text), [final.text, preview.text])
        XCTAssertEqual(result.translations.count, 1)
        XCTAssertNil(result.translations[preview.id])
    }
    func testStableTokenRowsStillGroupWhileTokenPreviewRemainsSeparate() {
        var first = row("First statement.", channel: .microphone, start: 0, end: 1)
        first.liveUpdateMode = .tokenDelta
        var second = row("Next statement.", channel: .microphone, start: 1.2, end: 2)
        second.liveUpdateMode = .tokenDelta
        var preview = row(" unfinished", channel: .microphone, start: 2, end: 2.2)
        preview.isFinal = false
        preview.liveUpdateMode = .tokenPreview
        let result = LiveCaptionParagraphProjector.project(
            captions: [first, second], liveSpeakerLabels: [:],
            translations: [first.id: "Primera frase.", second.id: "Siguiente frase."], volatilePreviews: [preview])
        XCTAssertEqual(result.segments.map(\.text), ["First statement. Next statement.", " unfinished"])
        XCTAssertEqual(result.segments.map(\.id), [first.id, preview.id])
        XCTAssertEqual(result.translations[first.id], "Primera frase. Siguiente frase.")
        XCTAssertNil(result.translations[preview.id])
        XCTAssertEqual(first.text, "First statement.")
        XCTAssertEqual(second.text, "Next statement.")
    }

    func testOwnedContinuationKeepsItsBoundaryWhenDisplayParagraphsGroup() {
        var first = row("meet", channel: .microphone, start: 0, end: 1)
        first.liveUpdateMode = .tokenDelta
        var second = row("ing.", channel: .microphone, start: 1, end: 2)
        second.liveUpdateMode = .tokenContinuation
        let result = LiveCaptionParagraphProjector.project(
            captions: [first, second], liveSpeakerLabels: [:], translations: [:])
        XCTAssertEqual(result.segments.map(\.text), ["meeting."])
        XCTAssertEqual(result.segments.first?.id, first.id)
    }

    func testLabelledRemoteSentenceBridgesShortMicBackchannelWithoutDroppingIt() {
        let first = row("We should move the launch to", channel: .system, start: 0, end: 2.0)
        let backchannel = row("Mm-hmm.", channel: .microphone, start: 2.1, end: 2.8)
        let second = row("next Thursday after QA.", channel: .system, start: 2.9, end: 4.5)

        let result = LiveCaptionParagraphProjector.project(
            captions: [first, backchannel, second],
            liveSpeakerLabels: [first.id: "S1", second.id: "S1"],
            translations: [
                first.id: "Deberíamos mover el lanzamiento al",
                backchannel.id: "Ajá.",
                second.id: "próximo jueves tras QA.",
            ])

        XCTAssertEqual(result.segments.map(\.id), [first.id, backchannel.id])
        XCTAssertEqual(
            result.segments[0].text,
            "We should move the launch to next Thursday after QA.")
        XCTAssertEqual(result.segments[0].endTime, 4.5)
        XCTAssertEqual(result.segments[1].text, "Mm-hmm.")
        XCTAssertEqual(
            result.translations[first.id],
            "Deberíamos mover el lanzamiento al próximo jueves tras QA.")
        XCTAssertEqual(result.translations[backchannel.id], "Ajá.")
    }

    func testBridgedRemoteSentenceStaysActiveSoTheViewKeepsFollowingIt() {
        let first = row("We should move the launch to", channel: .system, start: 0, end: 2.0)
        let backchannel = row("Mm-hmm.", channel: .microphone, start: 2.1, end: 2.8)
        let second = row("next Thursday after QA.", channel: .system, start: 2.9, end: 4.5)
        let labels = [first.id: "S1", second.id: "S1"]

        let beforeBridge = LiveCaptionParagraphProjector.project(
            captions: [first, backchannel], liveSpeakerLabels: labels, translations: [:])
        XCTAssertEqual(beforeBridge.activeID, backchannel.id)

        let bridged = LiveCaptionParagraphProjector.project(
            captions: [first, backchannel, second], liveSpeakerLabels: labels, translations: [:])
        XCTAssertEqual(bridged.segments.last?.id, backchannel.id)
        XCTAssertEqual(bridged.activeID, first.id)
        XCTAssertEqual(bridged.activeEndTime, 4.5)
    }

    func testUnlabelledThemRowsNeverBridgeAcrossBackchannel() {
        let first = row("We should move the launch to", channel: .system, start: 0, end: 2.0)
        let backchannel = row("Sí.", channel: .microphone, start: 2.1, end: 2.6)
        let second = row("next Thursday after QA.", channel: .system, start: 2.7, end: 4.0)

        let result = LiveCaptionParagraphProjector.project(
            captions: [first, backchannel, second],
            liveSpeakerLabels: [:],
            translations: [:])

        XCTAssertEqual(result.segments.map(\.id), [first.id, backchannel.id, second.id])
    }

    func testMultiWordUserInterruptionOrSentenceEndStillBreaksParagraph() {
        let first = row("We should move the launch to", channel: .system, start: 0, end: 2.0)
        let interruption = row("Wait a second let me check", channel: .microphone, start: 2.1, end: 3.1)
        let second = row("next Thursday after QA.", channel: .system, start: 3.2, end: 4.5)

        let interrupted = LiveCaptionParagraphProjector.project(
            captions: [first, interruption, second],
            liveSpeakerLabels: [first.id: "S1", second.id: "S1"],
            translations: [:])
        XCTAssertEqual(interrupted.segments.map(\.id), [first.id, interruption.id, second.id])

        let ended = row("We shipped the build.", channel: .system, start: 0, end: 2.0)
        let backchannel = row("Nice.", channel: .microphone, start: 2.1, end: 2.6)
        let nextSentence = row("Now let us check metrics.", channel: .system, start: 2.7, end: 4.0)
        let splitAfterPeriod = LiveCaptionParagraphProjector.project(
            captions: [ended, backchannel, nextSentence],
            liveSpeakerLabels: [ended.id: "S1", nextSentence.id: "S1"],
            translations: [:])
        XCTAssertEqual(splitAfterPeriod.segments.map(\.id), [ended.id, backchannel.id, nextSentence.id])
    }

    func testDistinctRemoteInterjectionStillBreaksParagraph() {
        let first = row("We should move the launch to", channel: .system, start: 0, end: 2.0)
        let other = row("Sure.", channel: .system, start: 2.1, end: 2.6)
        let second = row("next Thursday.", channel: .system, start: 2.7, end: 3.8)

        let result = LiveCaptionParagraphProjector.project(
            captions: [first, other, second],
            liveSpeakerLabels: [first.id: "S1", other.id: "S2", second.id: "S1"],
            translations: [:])

        XCTAssertEqual(result.segments.map(\.id), [first.id, other.id, second.id])
    }

    func testSubsequentMicTurnDoesNotGlueOntoAlreadyBridgedBackchannel() {
        let remote1 = row("We could ship it", channel: .system, start: 0.0, end: 2.0)
        let mic1 = row("Yeah.", channel: .microphone, start: 2.1, end: 2.5)
        let remote2 = row("or delay until Friday.", channel: .system, start: 2.6, end: 4.0)
        let mic2 = row("Wait, let us not delay.", channel: .microphone, start: 4.2, end: 6.5)

        let result = LiveCaptionParagraphProjector.project(
            captions: [remote1, mic1, remote2, mic2],
            liveSpeakerLabels: [remote1.id: "S1", remote2.id: "S1"],
            translations: [:])

        XCTAssertEqual(result.segments.map(\.id), [remote1.id, mic1.id, mic2.id])
        XCTAssertEqual(result.segments[0].text, "We could ship it or delay until Friday.")
        XCTAssertEqual(result.segments[1].text, "Yeah.")
        XCTAssertEqual(result.segments[2].text, "Wait, let us not delay.")
    }

    func testQuotedAndCJKSentenceTerminatorsDoNotBridgeAcrossBackchannel() {
        let quoted = row("He said \"done.\"", channel: .system, start: 0.0, end: 2.0)
        let back1 = row("Okay.", channel: .microphone, start: 2.1, end: 2.5)
        let next1 = row("Next topic.", channel: .system, start: 2.6, end: 3.5)
        let quotedResult = LiveCaptionParagraphProjector.project(
            captions: [quoted, back1, next1],
            liveSpeakerLabels: [quoted.id: "S1", next1.id: "S1"],
            translations: [:])
        XCTAssertEqual(quotedResult.segments.map(\.id), [quoted.id, back1.id, next1.id])

        let cjk = row("準備は終わった。", channel: .system, start: 0.0, end: 2.0)
        let back2 = row("はい。", channel: .microphone, start: 2.1, end: 2.5)
        let next2 = row("次に行きましょう。", channel: .system, start: 2.6, end: 3.5)
        let cjkResult = LiveCaptionParagraphProjector.project(
            captions: [cjk, back2, next2],
            liveSpeakerLabels: [cjk.id: "S1", next2.id: "S1"],
            translations: [:])
        XCTAssertEqual(cjkResult.segments.map(\.id), [cjk.id, back2.id, next2.id])
    }

}
