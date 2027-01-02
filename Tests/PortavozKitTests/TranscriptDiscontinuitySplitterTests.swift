import ApplicationKit
import Foundation
import PortavozCore
import StorageKit
import TranscriptionKit
import XCTest
@testable import DiarizationKit

final class TranscriptDiscontinuitySplitterTests: XCTestCase {
    private func makeReport(
        systemDiscontinuities: [CaptureDiscontinuity] = [],
        micDiscontinuities: [CaptureDiscontinuity] = [],
        sampleRate: Double = 48_000
    ) throws -> CaptureReport {
        var channels: [CaptureChannelReport] = []
        if !systemDiscontinuities.isEmpty {
            let align = systemDiscontinuities
                .filter { $0.reason == .initialOffset }
                .reduce(Int64(0)) { $0 + $1.frameCount }
            let pad = systemDiscontinuities
                .filter { $0.reason != .initialOffset }
                .reduce(Int64(0)) { $0 + $1.frameCount }
            let maxEnd = systemDiscontinuities.map(\.endFrame).max() ?? 0
            channels.append(CaptureChannelReport(
                channel: .system,
                acceptedFrames: maxEnd + 480_000,
                paddingFrames: pad,
                rejectedFrames: 0,
                writtenFrames: maxEnd + 480_000,
                sampleRate: sampleRate,
                alignmentPaddingFrames: align > 0 ? align : nil,
                discontinuities: systemDiscontinuities))
        }
        if !micDiscontinuities.isEmpty {
            let align = micDiscontinuities
                .filter { $0.reason == .initialOffset }
                .reduce(Int64(0)) { $0 + $1.frameCount }
            let pad = micDiscontinuities
                .filter { $0.reason != .initialOffset }
                .reduce(Int64(0)) { $0 + $1.frameCount }
            let maxEnd = micDiscontinuities.map(\.endFrame).max() ?? 0
            channels.append(CaptureChannelReport(
                channel: .microphone,
                acceptedFrames: maxEnd + 480_000,
                paddingFrames: pad,
                rejectedFrames: 0,
                writtenFrames: maxEnd + 480_000,
                sampleRate: sampleRate,
                alignmentPaddingFrames: align > 0 ? align : nil,
                discontinuities: micDiscontinuities))
        }
        return try CaptureReport(channels: channels)
    }

    func testNilReportAndNonOverlappingGapsReturnSegmentsUntouched() throws {
        let meetingID = MeetingID()
        let seg = TranscriptSegment(
            meetingID: meetingID, channel: .system, text: "Hello world",
            startTime: 1, endTime: 4, isFinal: true)
        let nilResult = TranscriptDiscontinuitySplitter.split([seg], captureReport: nil)
        XCTAssertEqual(nilResult.map(\.id), [seg.id])
        XCTAssertEqual(nilResult.map(\.text), [seg.text])

        let report = try makeReport(systemDiscontinuities: [
            CaptureDiscontinuity(startFrame: 480_000, frameCount: 48_000, reason: .clockJump)
        ])
        let nonOverlapping = TranscriptDiscontinuitySplitter.split([seg], captureReport: report)
        XCTAssertEqual(nonOverlapping.map(\.id), [seg.id])
        XCTAssertEqual(nonOverlapping.map(\.startTime), [seg.startTime])
        XCTAssertEqual(nonOverlapping.map(\.endTime), [seg.endTime])
    }

    func testSegmentWhollyInsideGapIsDroppedUnlessIDIsPreservedForCompanionProvenance() throws {
        let meetingID = MeetingID()
        // Gap on .system from 5.0 s to 10.0 s.
        let report = try makeReport(systemDiscontinuities: [
            CaptureDiscontinuity(startFrame: 240_000, frameCount: 240_000, reason: .recovery)
        ])
        let dropped = TranscriptSegment(
            meetingID: meetingID, channel: .system, text: "Hallucination in silence",
            startTime: 6.0, endTime: 9.0, isFinal: true)
        let preserved = TranscriptSegment(
            meetingID: meetingID, channel: .system, text: "Referenced live question",
            startTime: 6.0, endTime: 9.0, isFinal: true)

        let result = TranscriptDiscontinuitySplitter.split(
            [dropped, preserved],
            captureReport: report,
            preservedIDs: [preserved.id])

        XCTAssertEqual(result.count, 1)
        XCTAssertEqual(result[0].id, preserved.id)
        XCTAssertEqual(result[0].text, preserved.text)
        XCTAssertEqual(result[0].startTime, preserved.startTime)
        XCTAssertEqual(result[0].endTime, preserved.endTime)
        XCTAssertGreaterThan(result[0].endTime, result[0].startTime)
    }

    func testLeadingAndTrailingEdgesClampWithoutChangingIdentity() throws {
        let meetingID = MeetingID()
        // Gap on .system from 5.0 s to 7.0 s.
        let report = try makeReport(systemDiscontinuities: [
            CaptureDiscontinuity(startFrame: 240_000, frameCount: 96_000, reason: .routeChange)
        ])
        let leading = TranscriptSegment(
            meetingID: meetingID, channel: .system, text: "Before gap",
            startTime: 2.0, endTime: 6.0, isFinal: true)
        let trailing = TranscriptSegment(
            meetingID: meetingID, channel: .system, text: "After gap",
            startTime: 6.0, endTime: 9.0, isFinal: true)

        let result = TranscriptDiscontinuitySplitter.split([leading, trailing], captureReport: report)

        XCTAssertEqual(result.count, 2)
        XCTAssertEqual(result[0].id, leading.id)
        XCTAssertEqual(result[0].startTime, 2.0, accuracy: 1e-6)
        XCTAssertEqual(result[0].endTime, 5.0, accuracy: 1e-6)
        XCTAssertEqual(result[1].id, trailing.id)
        XCTAssertEqual(result[1].startTime, 7.0, accuracy: 1e-6)
        XCTAssertEqual(result[1].endTime, 9.0, accuracy: 1e-6)
    }

    func testMultiGapSplitConservesWordsSplitsRawTextPreservesFirstIDAndIsolatesChannels() throws {
        let meetingID = MeetingID()
        // Two gaps on .system: [2..4) and [6..8).
        let report = try makeReport(systemDiscontinuities: [
            CaptureDiscontinuity(startFrame: 96_000, frameCount: 96_000, reason: .routeChange),
            CaptureDiscontinuity(startFrame: 288_000, frameCount: 96_000, reason: .clockJump)
        ])
        // Surviving intervals: [0..2) (2 s), [4..6) (2 s), [8..10) (2 s) -> 6 words split 2 / 2 / 2.
        let systemSeg = TranscriptSegment(
            meetingID: meetingID,
            channel: .system,
            text: "one FastAPI three four five six",
            rawText: "one fast api three four five six",
            startTime: 0.0,
            endTime: 10.0,
            isFinal: true)
        // Microphone segment spanning the exact same timestamps must stay untouched.
        let micSeg = TranscriptSegment(
            meetingID: meetingID,
            channel: .microphone,
            text: "Microphone stays continuous across system gaps",
            startTime: 0.0,
            endTime: 10.0,
            isFinal: true)

        let result = TranscriptDiscontinuitySplitter.split([systemSeg, micSeg], captureReport: report)

        let systemPieces = result.filter { $0.channel == .system }
        let micPieces = result.filter { $0.channel == .microphone }
        XCTAssertEqual(micPieces.map(\.id), [micSeg.id])
        XCTAssertEqual(micPieces.map(\.text), [micSeg.text])
        XCTAssertEqual(micPieces.map(\.startTime), [micSeg.startTime])
        XCTAssertEqual(micPieces.map(\.endTime), [micSeg.endTime])
        XCTAssertEqual(systemPieces.count, 3)
        XCTAssertEqual(systemPieces[0].id, systemSeg.id)
        XCTAssertNotEqual(systemPieces[1].id, systemSeg.id)
        XCTAssertNotEqual(systemPieces[2].id, systemSeg.id)
        XCTAssertEqual(systemPieces.map(\.text), ["one FastAPI", "three four", "five six"])
        XCTAssertEqual(systemPieces[0].rawText, "one fast api")
        XCTAssertNil(systemPieces[1].rawText)
        XCTAssertNil(systemPieces[2].rawText)
        XCTAssertEqual(systemPieces[0].startTime, 0.0, accuracy: 1e-6)
        XCTAssertEqual(systemPieces[0].endTime, 2.0, accuracy: 1e-6)
        XCTAssertEqual(systemPieces[1].startTime, 4.0, accuracy: 1e-6)
        XCTAssertEqual(systemPieces[1].endTime, 6.0, accuracy: 1e-6)
        XCTAssertEqual(systemPieces[2].startTime, 8.0, accuracy: 1e-6)
        XCTAssertEqual(systemPieces[2].endTime, 10.0, accuracy: 1e-6)
    }

    func testSpeakerTurnSplittingSubtractsSystemDiscontinuities() throws {
        // System gap [10..15).
        let report = try makeReport(systemDiscontinuities: [
            CaptureDiscontinuity(startFrame: 480_000, frameCount: 240_000, reason: .recovery)
        ])
        let turns = [
            SpeakerTurn(voiceLabel: "Speaker 1", startTime: 5, endTime: 20, confidence: 0.9),
            SpeakerTurn(voiceLabel: "Speaker 2", startTime: 11, endTime: 14, confidence: 0.8)
        ]

        let split = TranscriptDiscontinuitySplitter.split(turns, captureReport: report)

        XCTAssertEqual(split.count, 2)
        XCTAssertEqual(split[0].voiceLabel, "Speaker 1")
        XCTAssertEqual(split[0].startTime, 5, accuracy: 1e-6)
        XCTAssertEqual(split[0].endTime, 10, accuracy: 1e-6)
        XCTAssertEqual(split[1].voiceLabel, "Speaker 1")
        XCTAssertEqual(split[1].startTime, 15, accuracy: 1e-6)
        XCTAssertEqual(split[1].endTime, 20, accuracy: 1e-6)
    }

    func testStopRecordingSplitsCrossGapCaptionsWhilePreservingCompanionProvenanceIDs() async throws {
        let fixture = StopRecordingFixture()
        let store = try MeetingStore.inMemory()
        let reservedAssets = fixture.assets
        try await store.beginRecording(fixture.shell, assets: reservedAssets)

        // Gap on .system from 5.0 s to 8.0 s.
        let report = try makeReport(systemDiscontinuities: [
            CaptureDiscontinuity(startFrame: 240_000, frameCount: 144_000, reason: .routeChange)
        ])
        let spanning = TranscriptSegment(
            meetingID: fixture.meetingID, channel: .system, text: "Before dropout after dropout",
            language: "en", startTime: 2.0, endTime: 11.0, confidence: 0.95, isFinal: true)
        let cited = TranscriptSegment(
            meetingID: fixture.meetingID, channel: .system, text: "Question cited by Companion",
            language: "en", startTime: 6.0, endTime: 7.0, confidence: 0.95, isFinal: true)
        let cardID = UUID()
        let card = CompanionCard(
            id: cardID, question: "What did they ask?", answer: "Referenced answer.",
            kind: .context, source: "transcript", askedAt: 6.5,
            evidence: CompanionCardEvidence(
                cardID: cardID, sourceTranscriptRevision: 0, questionSegmentIDs: [cited.id]))

        let useCase = StopRecording(
            audioFiles: NoOpStopDependencies(), store: store,
            lifecycle: NoOpStopDependencies(), now: { fixture.now })
        let capture = StopRecordingCapture(
            publishedFiles: [.system: fixture.publishedFile(), .microphone: fixture.publishedFile()],
            captureReport: report)
        let result = await useCase.execute(StopRecordingRequest(
            recordingShell: fixture.shell, reservedAssets: reservedAssets,
            captions: [spanning, cited], contextItems: [], companionCards: [card],
            capture: capture, voiceprint: nil))

        guard case .completed = result else {
            return XCTFail("Expected completed StopRecording outcome")
        }
        let loadedDetail = try await store.detail(fixture.meetingID)
        let detail = try XCTUnwrap(loadedDetail)
        let unreferenced = detail.segments.filter { $0.id != cited.id }
        XCTAssertEqual(unreferenced.count, 2)
        for seg in unreferenced {
            XCTAssertFalse(seg.startTime < 8.0 && seg.endTime > 5.0)
        }
        let keptCited = try XCTUnwrap(detail.segments.first { $0.id == cited.id })
        XCTAssertEqual(keptCited.startTime, 6.0, accuracy: 1e-6)
        XCTAssertEqual(keptCited.endTime, 7.0, accuracy: 1e-6)
    }

    func testStopRecordingReportsWholeCaptureDropCountsWithoutCountingPreservedIDs() async throws {
        let fixture = StopRecordingFixture()
        let store = try MeetingStore.inMemory()
        let reservedAssets = fixture.assets
        try await store.beginRecording(fixture.shell, assets: reservedAssets)
        let report = try makeReport(systemDiscontinuities: [
            CaptureDiscontinuity(startFrame: 240_000, frameCount: 144_000, reason: .routeChange) // [5..8)
        ])
        let ghostWords = [
            TimedWord(text: "ghost", startTime: 5.6, endTime: 6.0),
            TimedWord(text: "caption", startTime: 6.1, endTime: 6.5)
        ]
        let swallowed = TranscriptSegment(
            meetingID: fixture.meetingID, channel: .system, text: TimedWord.joinedText(ghostWords),
            language: "en", startTime: 5.5, endTime: 6.6, confidence: 0.95, isFinal: true, words: ghostWords)
        let cited = TranscriptSegment(
            meetingID: fixture.meetingID, channel: .system, text: "Question cited by Companion",
            language: "en", startTime: 6.0, endTime: 7.0, confidence: 0.95, isFinal: true)
        let cardID = UUID()
        let card = CompanionCard(
            id: cardID, question: "What did they ask?", answer: "Referenced answer.",
            kind: .context, source: "transcript", askedAt: 6.5,
            evidence: CompanionCardEvidence(
                cardID: cardID, sourceTranscriptRevision: 0, questionSegmentIDs: [cited.id]))
        let recorder = RecordingTranscriptDiagnostics()

        let result = await StopRecording(
            audioFiles: NoOpStopDependencies(), store: store,
            lifecycle: NoOpStopDependencies(), now: { fixture.now },
            diagnostics: recorder
        ).execute(StopRecordingRequest(
            recordingShell: fixture.shell, reservedAssets: reservedAssets,
            captions: [swallowed, cited], contextItems: [], companionCards: [card],
            capture: StopRecordingCapture(
                publishedFiles: [.system: fixture.publishedFile(), .microphone: fixture.publishedFile()],
                captureReport: report),
            voiceprint: nil))

        guard case .completed = result else {
            return XCTFail("Expected completed StopRecording outcome")
        }
        XCTAssertEqual(recorder.events(), [RecordedSplitDiagnostic(
            workflow: .stopRecording, channel: nil, hadDiscontinuities: true,
            droppedWordCount: 2, droppedSegmentCount: 1)])
    }

    func testRefineMeetingPassesDiscontinuitiesAndSplitsRefinedSegmentsAndTurns() async throws {
        let meetingID = MeetingID()
        let startedAt = Date(timeIntervalSince1970: 1_783_695_600)
        let report = try makeReport(systemDiscontinuities: [
            CaptureDiscontinuity(startFrame: 240_000, frameCount: 96_000, reason: .routeChange)
        ])
        let meeting = Meeting(
            id: meetingID,
            title: "Refine gap split",
            startedAt: startedAt,
            endedAt: startedAt.addingTimeInterval(20),
            audioDirectory: "Audio/test",
            lifecycleState: .ready,
            captureReport: report)
        let detail = MeetingDetail(meeting: meeting, speakers: [], segments: [], summaries: [])

        let processor = DiscontinuityCapturingRefineProcessor(
            systemSegments: [
                TranscriptSegment(
                    meetingID: meetingID,
                    channel: .system,
                    text: "One two three four",
                    language: "en",
                    startTime: 3.0,
                    endTime: 9.0,
                    isFinal: true)
            ],
            turns: [
                SpeakerTurn(voiceLabel: "Speaker 1", startTime: 3.0, endTime: 9.0, confidence: 0.9)
            ])
        let audioFiles = StaticRefineAudioFiles(audio: RefineMeetingAudio(
            system: RefineMeetingAudioChannel(
                fileURL: URL(fileURLWithPath: "/tmp/system.caf"),
                isSilent: false,
                contentFingerprint: String(repeating: "a", count: 64)),
            microphone: nil))
        let useCase = RefineMeeting(
            audioFiles: audioFiles,
            preferences: StaticRefinePreferences(),
            processor: processor,
            store: NoOpRefineStore(),
            now: { startedAt.addingTimeInterval(30) })

        let draft = try await useCase.execute(RefineMeetingRequest(
            detail: detail,
            progress: { _ in }))

        let passed = await processor.recordedDiscontinuities(for: .system)
        XCTAssertEqual(passed.count, 1)
        XCTAssertEqual(passed[0].lowerBound, 5.0, accuracy: 1e-6)
        XCTAssertEqual(passed[0].upperBound, 7.0, accuracy: 1e-6)
        XCTAssertEqual(draft.segments.count, 2)
        for seg in draft.segments {
            XCTAssertFalse(seg.startTime < 7.0 && seg.endTime > 5.0)
        }
        let normalizedCalls = await processor.normalizedBatches()
        XCTAssertEqual(normalizedCalls.count, 1)
        XCTAssertEqual(normalizedCalls[0].count, 2, "normalizeSegments must run after discontinuity splitting")
    }

    func testWordTimedSplitPlacesUnevenSpeechOnTheCorrectSideOfTheGap() throws {
        // Gap at [3..5). Eight rapid words spoken in [0..2), pause [2..3), two slow words in [5..9).
        let report = try makeReport(systemDiscontinuities: [
            CaptureDiscontinuity(startFrame: 144_000, frameCount: 96_000, reason: .routeChange)
        ])
        let words: [TimedWord] = [
            TimedWord(text: "one", startTime: 0.0, endTime: 0.25),
            TimedWord(text: "two", startTime: 0.25, endTime: 0.5),
            TimedWord(text: "three", startTime: 0.5, endTime: 0.75),
            TimedWord(text: "four", startTime: 0.75, endTime: 1.0),
            TimedWord(text: "five", startTime: 1.0, endTime: 1.25),
            TimedWord(text: "six", startTime: 1.25, endTime: 1.5),
            TimedWord(text: "seven", startTime: 1.5, endTime: 1.75),
            TimedWord(text: "eight", startTime: 1.75, endTime: 2.0),
            TimedWord(text: "nine", startTime: 5.5, endTime: 7.0),
            TimedWord(text: "ten", startTime: 7.0, endTime: 9.0)
        ]
        let segment = TranscriptSegment(
            meetingID: MeetingID(),
            channel: .system,
            text: TimedWord.joinedText(words),
            startTime: 0.0,
            endTime: 9.0,
            isFinal: true,
            words: words)

        let result = TranscriptDiscontinuitySplitter.split([segment], captureReport: report)
        XCTAssertEqual(result.count, 2)
        XCTAssertEqual(result[0].id, segment.id)
        XCTAssertEqual(result[0].text, "one two three four five six seven eight")
        XCTAssertEqual(result[0].startTime, 0.0, accuracy: 1e-6)
        XCTAssertEqual(result[0].endTime, 2.0, accuracy: 1e-6)
        XCTAssertEqual(result[0].words?.count, 8)
        XCTAssertEqual(result[1].text, "nine ten")
        XCTAssertEqual(result[1].startTime, 5.5, accuracy: 1e-6)
        XCTAssertEqual(result[1].endTime, 9.0, accuracy: 1e-6)
        XCTAssertEqual(result[1].words?.count, 2)
    }

    func testSubSignificantInteriorGapsStayWholeInBothTimedAndUnalignedRoutesWhileEdgesTrim() throws {
        // 25 ms jitter at [2.0..2.025) and 300 ms rebuild at [4.0..4.3) are both < 0.5 s;
        // 200 ms leading edge gap at [0.0..0.2) still trims startTime.
        let report = try makeReport(systemDiscontinuities: [
            CaptureDiscontinuity(startFrame: 0, frameCount: 9_600, reason: .initialOffset),
            CaptureDiscontinuity(startFrame: 96_000, frameCount: 1_200, reason: .clockJump),
            CaptureDiscontinuity(startFrame: 192_000, frameCount: 14_400, reason: .routeChange)
        ])
        let words = [
            TimedWord(text: "Keep", startTime: 0.1, endTime: 1.5),
            TimedWord(text: "this", startTime: 1.5, endTime: 3.0),
            TimedWord(text: "sentence", startTime: 3.0, endTime: 4.0),
            TimedWord(text: "together", startTime: 4.3, endTime: 6.0)
        ]
        let timed = TranscriptSegment(
            meetingID: MeetingID(), channel: .system, text: TimedWord.joinedText(words),
            startTime: 0.0, endTime: 6.0, isFinal: true, words: words)
        let unaligned = TranscriptSegment(
            meetingID: MeetingID(), channel: .system, text: "Keep this sentence together",
            startTime: 0.0, endTime: 6.0, isFinal: true)

        let timedResult = TranscriptDiscontinuitySplitter.split([timed], captureReport: report)
        XCTAssertEqual(timedResult.count, 1)
        XCTAssertEqual(timedResult[0].id, timed.id)
        XCTAssertEqual(timedResult[0].startTime, 0.2, accuracy: 1e-6)
        XCTAssertEqual(timedResult[0].endTime, 6.0, accuracy: 1e-6)
        XCTAssertEqual(timedResult[0].words, words)

        let unalignedResult = TranscriptDiscontinuitySplitter.split([unaligned], captureReport: report)
        XCTAssertEqual(unalignedResult.count, 1)
        XCTAssertEqual(unalignedResult[0].startTime, 0.2, accuracy: 1e-6)
        XCTAssertEqual(unalignedResult[0].endTime, 6.0, accuracy: 1e-6)
        XCTAssertEqual(unalignedResult[0].text, unaligned.text)
    }

    func testWordTimedSplitKeepsEdgeDriftDiscardsDeepGapWordsAndClampsInvertedOrder() throws {
        // Wide 5 s gap at [2.0..7.0).
        let report = try makeReport(systemDiscontinuities: [
            CaptureDiscontinuity(startFrame: 96_000, frameCount: 240_000, reason: .recovery)
        ])
        let words: [TimedWord] = [
            TimedWord(text: "before", startTime: 0.5, endTime: 1.8),
            // 0.15 s drift into gap (<= 0.25 s tolerance) -> attaches to first span.
            TimedWord(text: "edge", startTime: 2.1, endTime: 2.15),
            // Deep inside digital silence (> 0.25 s from both edges) -> discarded.
            TimedWord(text: "ghost", startTime: 4.0, endTime: 4.5),
            // Real post-gap word followed by a slightly inverted timestamp -> clamped monotonically.
            TimedWord(text: "after", startTime: 7.2, endTime: 7.6),
            TimedWord(text: "inverted", startTime: 1.9, endTime: 1.95)
        ]
        let segment = TranscriptSegment(
            meetingID: MeetingID(), channel: .system, text: TimedWord.joinedText(words),
            startTime: 0.5, endTime: 8.5, isFinal: true, words: words)

        let result = TranscriptDiscontinuitySplitter.split([segment], captureReport: report)
        XCTAssertEqual(result.count, 2)
        XCTAssertEqual(result[0].text, "before edge")
        XCTAssertEqual(result[1].text, "after inverted")
    }

    func testInterpolatedWordTimingsFallBackToProportionalSplitWithoutDroppingText() throws {
        // Wide 5 s gap at [2.0..7.0). Interpolated middle words sit inside [2..7) and must NOT be dropped.
        let report = try makeReport(systemDiscontinuities: [
            CaptureDiscontinuity(startFrame: 96_000, frameCount: 240_000, reason: .recovery)
        ])
        let words: [TimedWord] = [
            TimedWord(text: "one", startTime: 0.2, endTime: 1.0, isInterpolated: false),
            TimedWord(text: "two", startTime: 3.5, endTime: 4.5, isInterpolated: true),
            TimedWord(text: "three", startTime: 4.5, endTime: 5.5, isInterpolated: true),
            TimedWord(text: "four", startTime: 7.5, endTime: 8.5, isInterpolated: false)
        ]
        let segment = TranscriptSegment(
            meetingID: MeetingID(), channel: .system, text: TimedWord.joinedText(words),
            startTime: 0.0, endTime: 9.0, isFinal: true, words: words)

        let result = TranscriptDiscontinuitySplitter.split([segment], captureReport: report)
        XCTAssertEqual(result.count, 2)
        XCTAssertEqual(result.map(\.text).joined(separator: " "), "one two three four")
    }

    func testUnspacedJapaneseFallsBackToNLTokenizerWithoutDroppingTextOrInsertingSpaces() throws {
        // Gap at [3.0..5.0) splitting [0..8) into [0..3) and [5..8).
        let report = try makeReport(systemDiscontinuities: [
            CaptureDiscontinuity(startFrame: 144_000, frameCount: 96_000, reason: .routeChange)
        ])
        let text = "日本語の音声認識テストです"
        let segment = TranscriptSegment(
            meetingID: MeetingID(), channel: .system, text: text,
            language: "ja", startTime: 0.0, endTime: 8.0, isFinal: true)

        let result = TranscriptDiscontinuitySplitter.split([segment], captureReport: report)
        XCTAssertEqual(result.count, 2)
        XCTAssertFalse(result[0].text.isEmpty)
        XCTAssertFalse(result[1].text.isEmpty)
        XCTAssertEqual(result[0].text + result[1].text, text)
        XCTAssertFalse(result[0].text.contains(" "))
        XCTAssertFalse(result[1].text.contains(" "))

        // Leading CJK bracket stays attached to its word instead of becoming a punctuation-only segment.
        let quoted = TranscriptSegment(
            meetingID: MeetingID(), channel: .system, text: "「こんにちは」",
            language: "ja", startTime: 0.0, endTime: 8.0, isFinal: true)
        let quotedResult = TranscriptDiscontinuitySplitter.split([quoted], captureReport: report)
        XCTAssertTrue(quotedResult.allSatisfy { $0.text != "「" })
        XCTAssertEqual(quotedResult.map(\.text).joined(), "「こんにちは」")
    }

    func testSingleSpacedWordOnRouteBStaysIntactOnLongestSpan() throws {
        // Gap at [2.0..4.0) leaves [0..2) (2 s) and [4..9) (5 s); single Latin word must never split mid-word.
        let report = try makeReport(systemDiscontinuities: [
            CaptureDiscontinuity(startFrame: 96_000, frameCount: 96_000, reason: .routeChange)
        ])
        let segment = TranscriptSegment(
            meetingID: MeetingID(), channel: .system, text: "Hello",
            language: "en", startTime: 0.0, endTime: 9.0, isFinal: true)
        let result = TranscriptDiscontinuitySplitter.split([segment], captureReport: report)
        XCTAssertEqual(result.count, 1)
        XCTAssertEqual(result[0].text, "Hello")
        XCTAssertEqual(result[0].startTime, 4.0, accuracy: 1e-6)
        XCTAssertEqual(result[0].endTime, 9.0, accuracy: 1e-6)
    }

    func testEdgeTrimmedTimedSegmentDropsSilenceWordsAndKeepsTightBoundsOnInvertedOrEdgeWords() throws {
        // 1) Leading edge gap [0..7) drops a real-timed word deep in silence (0.5..1.0) and keeps real speech.
        let edgeReport = try makeReport(systemDiscontinuities: [
            CaptureDiscontinuity(startFrame: 0, frameCount: 336_000, reason: .initialOffset)
        ])
        let edgeWords = [
            TimedWord(text: "phantom", startTime: 0.5, endTime: 1.0),
            TimedWord(text: "real", startTime: 7.5, endTime: 8.0)
        ]
        let edgeSeg = TranscriptSegment(
            meetingID: MeetingID(), channel: .system, text: TimedWord.joinedText(edgeWords),
            startTime: 0.0, endTime: 10.0, isFinal: true, words: edgeWords)
        let trimmed = TranscriptDiscontinuitySplitter.split([edgeSeg], captureReport: edgeReport)
        XCTAssertEqual(trimmed.count, 1)
        XCTAssertEqual(trimmed[0].text, "real")
        XCTAssertEqual(trimmed[0].startTime, 7.5, accuracy: 1e-6)
        XCTAssertEqual(trimmed[0].endTime, 8.0, accuracy: 1e-6)

        // 2) Edge-only drift word and monotonically clamped inverted word keep tight bounds instead of full span.
        let gapReport = try makeReport(systemDiscontinuities: [
            CaptureDiscontinuity(startFrame: 720_000, frameCount: 48_000, reason: .routeChange) // [15..16)
        ])
        let tightWords = [
            TimedWord(text: "uh", startTime: 15.1, endTime: 15.2),
            TimedWord(text: "alpha", startTime: 16.5, endTime: 17.0),
            TimedWord(text: "beta", startTime: 14.8, endTime: 14.9)
        ]
        let tightSeg = TranscriptSegment(
            meetingID: MeetingID(), channel: .system, text: TimedWord.joinedText(tightWords),
            startTime: 0.0, endTime: 30.0, isFinal: true, words: tightWords)
        let tightResult = TranscriptDiscontinuitySplitter.split([tightSeg], captureReport: gapReport)
        XCTAssertEqual(tightResult.count, 2)
        XCTAssertEqual(tightResult[0].text, "uh")
        XCTAssertLessThan(tightResult[0].endTime - tightResult[0].startTime, 0.5)
        XCTAssertEqual(tightResult[1].text, "alpha beta")
        XCTAssertEqual(tightResult[1].startTime, 16.0, accuracy: 1e-6)
        XCTAssertEqual(tightResult[1].endTime, 17.0, accuracy: 1e-6)
    }

    func testTranscriptSegmentCodableExcludesTransientWords() throws {
        let segment = TranscriptSegment(
            meetingID: MeetingID(),
            channel: .system,
            text: "Hello world",
            startTime: 0.0,
            endTime: 1.0,
            isFinal: true,
            words: [
                TimedWord(text: "Hello", startTime: 0.0, endTime: 0.5),
                TimedWord(text: "world", startTime: 0.5, endTime: 1.0)
            ])
        let encoded = try JSONEncoder().encode(segment)
        let json = String(decoding: encoded, as: UTF8.self)
        XCTAssertFalse(json.contains("words"))
        XCTAssertFalse(json.contains("isInterpolated"))
        let decoded = try JSONDecoder().decode(TranscriptSegment.self, from: encoded)
        XCTAssertNil(decoded.words)
        XCTAssertEqual(decoded.text, segment.text)
    }

    func testRefineSplitBeforeNormalizeMatchesZeroGapBaselineAndBlocksCrossGapRewrite() async throws {
        let glossary = [GlossaryEntry(canonical: "FastAPI", kind: .product)]
        let lexicon = VocabularyLexicon { word, _ in
            ["we", "use", "works"].contains(word.lowercased())
        }
        let meetingID = MeetingID()
        let startedAt = Date(timeIntervalSince1970: 1_783_695_600)
        let audioFiles = StaticRefineAudioFiles(audio: RefineMeetingAudio(
            system: RefineMeetingAudioChannel(
                fileURL: URL(fileURLWithPath: "/tmp/system.caf"),
                isSilent: false,
                contentFingerprint: String(repeating: "b", count: 64)),
            microphone: nil))

        // 1) Zero gaps: split -> normalize produces identical output to direct normalization.
        let cleanWords = [
            TimedWord(text: "we", startTime: 0.0, endTime: 0.3),
            TimedWord(text: "use", startTime: 0.3, endTime: 0.6),
            TimedWord(text: "fast", startTime: 0.6, endTime: 1.0),
            TimedWord(text: "api", startTime: 1.0, endTime: 1.5)
        ]
        let cleanSegment = TranscriptSegment(
            meetingID: meetingID, channel: .system, text: TimedWord.joinedText(cleanWords),
            language: "en", startTime: 0.0, endTime: 1.5, isFinal: true, words: cleanWords)
        let directNormalized = VocabularyNormalizer.apply(
            glossary: glossary, corrections: [], to: [cleanSegment], lexicon: lexicon)
        let cleanMeeting = Meeting(
            id: meetingID, title: "Clean", startedAt: startedAt,
            endedAt: startedAt.addingTimeInterval(10), audioDirectory: "Audio/test",
            lifecycleState: .ready, captureReport: nil)
        let cleanProcessor = DiscontinuityCapturingRefineProcessor(
            systemSegments: [cleanSegment], turns: [], glossary: glossary, lexicon: lexicon)
        let cleanDraft = try await RefineMeeting(
            audioFiles: audioFiles, preferences: StaticRefinePreferences(),
            processor: cleanProcessor, store: NoOpRefineStore(),
            now: { startedAt.addingTimeInterval(20) }
        ).execute(RefineMeetingRequest(
            detail: MeetingDetail(meeting: cleanMeeting, speakers: [], segments: [], summaries: []),
            progress: { _ in }))
        XCTAssertEqual(cleanDraft.segments.map(\.text), directNormalized.map(\.text))
        XCTAssertEqual(cleanDraft.segments.map(\.rawText), directNormalized.map(\.rawText))
        XCTAssertEqual(cleanDraft.segments.first?.text, "we use FastAPI")

        // 2) Gap between "fast" and "api": split runs first so lost audio is never bridged into "FastAPI".
        let gapReport = try makeReport(systemDiscontinuities: [
            CaptureDiscontinuity(startFrame: 96_000, frameCount: 96_000, reason: .routeChange)
        ])
        let splitWords = [
            TimedWord(text: "we", startTime: 0.0, endTime: 0.5),
            TimedWord(text: "fast", startTime: 1.0, endTime: 1.8),
            TimedWord(text: "api", startTime: 4.2, endTime: 5.0),
            TimedWord(text: "works", startTime: 5.0, endTime: 5.8)
        ]
        let splitSegment = TranscriptSegment(
            meetingID: meetingID, channel: .system, text: TimedWord.joinedText(splitWords),
            language: "en", startTime: 0.0, endTime: 6.0, isFinal: true, words: splitWords)
        let gapMeeting = Meeting(
            id: meetingID, title: "Gapped", startedAt: startedAt,
            endedAt: startedAt.addingTimeInterval(10), audioDirectory: "Audio/test",
            lifecycleState: .ready, captureReport: gapReport)
        let gapProcessor = DiscontinuityCapturingRefineProcessor(
            systemSegments: [splitSegment], turns: [], glossary: glossary, lexicon: lexicon)
        let gapDraft = try await RefineMeeting(
            audioFiles: audioFiles, preferences: StaticRefinePreferences(),
            processor: gapProcessor, store: NoOpRefineStore(),
            now: { startedAt.addingTimeInterval(20) }
        ).execute(RefineMeetingRequest(
            detail: MeetingDetail(meeting: gapMeeting, speakers: [], segments: [], summaries: []),
            progress: { _ in }))
        XCTAssertEqual(gapDraft.segments.map(\.text), ["we fast", "api works"])
        XCTAssertNil(gapDraft.segments[0].rawText)
        XCTAssertNil(gapDraft.segments[1].rawText)
    }

    func testVocabularyRewritesDropStaleWordTimings() {
        let words = [
            TimedWord(text: "fast", startTime: 0.0, endTime: 0.5),
            TimedWord(text: "api", startTime: 0.5, endTime: 1.0)
        ]
        let segment = TranscriptSegment(
            meetingID: MeetingID(), channel: .system, text: "fast api", language: "en",
            startTime: 0.0, endTime: 1.0, isFinal: true, words: words)

        let normalized = VocabularyNormalizer.apply(
            glossary: [], corrections: [VocabularyCorrection(wrong: "fast api", right: "FastAPI")],
            to: [segment])
        XCTAssertEqual(normalized.first?.text, "FastAPI")
        XCTAssertNil(normalized.first?.words)

        let matched = VocabularyCorrectionMatcher([VocabularyCorrection(wrong: "fast api", right: "FastAPI")])
            .apply(to: [segment], fallbackLanguage: nil)
        XCTAssertEqual(matched.first?.text, "FastAPI")
        XCTAssertNil(matched.first?.words)
    }

    func testTimedWordIntervalAlignmentCases() {
        let spans: [Range<TimeInterval>] = [0..<2, 5..<8]
        func word(_ start: TimeInterval, _ end: TimeInterval) -> TimedWord {
            TimedWord(text: "w", startTime: start, endTime: end)
        }
        let cases: [(name: String, word: TimedWord, expected: Int?)] = [
            ("inside first", word(0.5, 1.0), 0),
            ("larger overlap wins", word(1.5, 5.2), 0),
            ("drift exactly at tolerance", word(2.25, 2.3), 0),
            ("drift beyond tolerance", word(2.3, 2.4), nil),
            ("deep inside gap", word(3.5, 3.5), nil),
            ("zero duration inside", word(6.0, 6.0), 1),
            ("inverted end collapses to start", word(7.0, 6.5), 1),
            ("non-finite", word(.nan, 1.0), nil)
        ]
        for testCase in cases {
            XCTAssertEqual(
                TimedWordIntervalAlignment.assign([testCase.word], to: spans).first ?? nil,
                testCase.expected, testCase.name)
        }
        XCTAssertEqual(TimedWordIntervalAlignment.assign([], to: spans), [])
        XCTAssertEqual(TimedWordIntervalAlignment.assign([word(0, 1)], to: []), [nil])
    }

    func testSignificantGapsKeepsOnlyMergedGapsAtTheThreshold() {
        let threshold = CaptureDiscontinuity.significantGapSeconds
        XCTAssertEqual(TranscriptDiscontinuitySplitter.significantGaps(in: [0..<threshold]), [0..<threshold])
        XCTAssertEqual(TranscriptDiscontinuitySplitter.significantGaps(in: [0..<(threshold - 0.001)]), [])
        // Two touching sub-threshold gaps merge into one significant gap.
        XCTAssertEqual(
            TranscriptDiscontinuitySplitter.significantGaps(in: [1..<1.3, 1.3..<1.6]),
            [1..<1.6])
    }

    func testSplitWithMetricsCountsDroppedRealWordsSegmentsPreservedIDsAndNearEdgeSegments() throws {
        // Wide 5 s gap at [2.0..7.0).
        let report = try makeReport(systemDiscontinuities: [
            CaptureDiscontinuity(startFrame: 96_000, frameCount: 240_000, reason: .recovery)
        ])

        // A deep word inside the gap counts as a dropped word, not a dropped segment.
        let deepWords = [
            TimedWord(text: "before", startTime: 0.5, endTime: 1.8),
            TimedWord(text: "ghost", startTime: 4.0, endTime: 4.5),
            TimedWord(text: "after", startTime: 7.2, endTime: 7.8)
        ]
        let partialSeg = TranscriptSegment(
            meetingID: MeetingID(), channel: .system, text: TimedWord.joinedText(deepWords),
            startTime: 0.5, endTime: 7.8, isFinal: true, words: deepWords)
        let partial = TranscriptDiscontinuitySplitter.splitWithMetrics(
            [partialSeg], captureReport: report, channel: .system)
        XCTAssertTrue(partial.hadDiscontinuities)
        XCTAssertEqual(partial.segments.map(\.text), ["before", "after"])
        XCTAssertEqual(partial.droppedWordCount, 1)
        XCTAssertEqual(partial.droppedSegmentCount, 0)

        // Every real word deep inside silence drops the whole segment.
        let allGhostWords = [
            TimedWord(text: "phantom", startTime: 3.5, endTime: 4.0),
            TimedWord(text: "noise", startTime: 4.2, endTime: 4.8)
        ]
        let allGhostSeg = TranscriptSegment(
            meetingID: MeetingID(), channel: .system, text: TimedWord.joinedText(allGhostWords),
            startTime: 1.5, endTime: 7.5, isFinal: true, words: allGhostWords)
        let allGhost = TranscriptDiscontinuitySplitter.splitWithMetrics(
            [allGhostSeg], captureReport: report, channel: .system)
        XCTAssertTrue(allGhost.segments.isEmpty)
        XCTAssertEqual(allGhost.droppedWordCount, 2)
        XCTAssertEqual(allGhost.droppedSegmentCount, 1)

        // Untimed segments count only as dropped segments; words are never estimated.
        let unalignedInside = TranscriptSegment(
            meetingID: MeetingID(), channel: .system, text: "wholly inside silence",
            startTime: 3.0, endTime: 5.0, isFinal: true)
        let unalignedResult = TranscriptDiscontinuitySplitter.splitWithMetrics(
            [unalignedInside], captureReport: report, channel: .system)
        XCTAssertTrue(unalignedResult.segments.isEmpty)
        XCTAssertEqual(unalignedResult.droppedWordCount, 0)
        XCTAssertEqual(unalignedResult.droppedSegmentCount, 1)

        // A zero-duration segment inside the gap is dropped with its real words.
        let pointTimed = TranscriptSegment(
            meetingID: MeetingID(), channel: .system, text: "blip",
            startTime: 4.0, endTime: 4.0, isFinal: true,
            words: [TimedWord(text: "blip", startTime: 4.0, endTime: 4.0)])
        let pointResult = TranscriptDiscontinuitySplitter.splitWithMetrics(
            [pointTimed], captureReport: report, channel: .system)
        XCTAssertTrue(pointResult.segments.isEmpty)
        XCTAssertEqual(pointResult.droppedWordCount, 1)
        XCTAssertEqual(pointResult.droppedSegmentCount, 1)

        // Preserved Companion IDs are never trimmed or counted.
        let preserved = TranscriptDiscontinuitySplitter.splitWithMetrics(
            [allGhostSeg], captureReport: report, channel: .system, preservedIDs: [allGhostSeg.id])
        XCTAssertEqual(preserved.segments.count, 1)
        XCTAssertEqual(preserved.droppedWordCount, 0)
        XCTAssertEqual(preserved.droppedSegmentCount, 0)

        // A short segment wholly inside the gap is dropped even within the edge tolerance.
        let edgeWord = [TimedWord(text: "near", startTime: 2.05, endTime: 2.15)]
        let shortNearEdge = TranscriptSegment(
            meetingID: MeetingID(), channel: .system, text: "near",
            startTime: 2.05, endTime: 2.15, isFinal: true, words: edgeWord)
        let lateral = TranscriptDiscontinuitySplitter.splitWithMetrics(
            [shortNearEdge], captureReport: report, channel: .system)
        XCTAssertTrue(lateral.segments.isEmpty)
        XCTAssertEqual(lateral.droppedWordCount, 1)
        XCTAssertEqual(lateral.droppedSegmentCount, 1)

        // A scoped channel reports its own gaps or those of any segment it evaluates; nil means any channel.
        let micEmpty = TranscriptDiscontinuitySplitter.splitWithMetrics(
            [], captureReport: report, channel: .microphone)
        XCTAssertFalse(micEmpty.hadDiscontinuities)

        let micOnlyCaption = TranscriptSegment(
            meetingID: MeetingID(), channel: .microphone, text: "mic stays clear",
            startTime: 0.5, endTime: 1.5, isFinal: true)
        let wholeCapture = TranscriptDiscontinuitySplitter.splitWithMetrics(
            [micOnlyCaption], captureReport: report, channel: nil)
        XCTAssertTrue(wholeCapture.hadDiscontinuities)
        XCTAssertEqual(wholeCapture.droppedWordCount, 0)

        let mixedChannelBatch = TranscriptDiscontinuitySplitter.splitWithMetrics(
            [allGhostSeg], captureReport: report, channel: .microphone)
        XCTAssertTrue(mixedChannelBatch.hadDiscontinuities)
        XCTAssertEqual(mixedChannelBatch.droppedWordCount, 2)
        XCTAssertEqual(mixedChannelBatch.droppedSegmentCount, 1)
    }

    func testRefineMeetingRecordsDiscontinuityMetricsInGenerationRunAndDiagnosticsPort() async throws {
        let meetingID = MeetingID()
        let startedAt = Date(timeIntervalSince1970: 1_783_695_600)
        let audioFiles = StaticRefineAudioFiles(audio: RefineMeetingAudio(
            system: RefineMeetingAudioChannel(
                fileURL: URL(fileURLWithPath: "/tmp/system.caf"),
                isSilent: false,
                contentFingerprint: String(repeating: "c", count: 64)),
            microphone: nil))

        func runRefine(
            report: CaptureReport?,
            segments: [TranscriptSegment]
        ) async throws -> (RefineDraft, [RecordedSplitDiagnostic]) {
            let meeting = Meeting(
                id: meetingID, title: "Metrics test", startedAt: startedAt,
                endedAt: startedAt.addingTimeInterval(20), audioDirectory: "Audio/test",
                lifecycleState: .ready, captureReport: report)
            let recorder = RecordingTranscriptDiagnostics()
            let processor = DiscontinuityCapturingRefineProcessor(systemSegments: segments, turns: [])
            let draft = try await RefineMeeting(
                audioFiles: audioFiles,
                preferences: StaticRefinePreferences(),
                processor: processor,
                store: NoOpRefineStore(),
                diagnostics: recorder,
                now: { startedAt.addingTimeInterval(30) }
            ).execute(RefineMeetingRequest(
                detail: MeetingDetail(meeting: meeting, speakers: [], segments: [], summaries: []),
                progress: { _ in }))
            return (draft, recorder.events())
        }

        // A clean capture omits the drop keys from metricsJSON.
        let cleanSeg = TranscriptSegment(
            meetingID: meetingID, channel: .system, text: "Hello world",
            language: "en", startTime: 0.0, endTime: 1.5, isFinal: true)
        let (cleanDraft, cleanEvents) = try await runRefine(report: nil, segments: [cleanSeg])
        let cleanJSON = try XCTUnwrap(cleanDraft.generationRun?.metricsJSON)
        XCTAssertFalse(cleanJSON.contains("droppedGapWords"))
        XCTAssertFalse(cleanJSON.contains("droppedGapSegments"))
        XCTAssertEqual(cleanEvents.count, 1)
        XCTAssertFalse(cleanEvents[0].hadDiscontinuities)

        // A gap with nothing dropped still records zeros, unlike a clean capture.
        let report = try makeReport(systemDiscontinuities: [
            CaptureDiscontinuity(startFrame: 96_000, frameCount: 240_000, reason: .recovery) // [2..7)
        ])
        let safeWords = [
            TimedWord(text: "before", startTime: 0.5, endTime: 1.5),
            TimedWord(text: "after", startTime: 7.5, endTime: 8.5)
        ]
        let safeSeg = TranscriptSegment(
            meetingID: meetingID, channel: .system, text: TimedWord.joinedText(safeWords),
            language: "en", startTime: 0.5, endTime: 8.5, isFinal: true, words: safeWords)
        let (zeroDropDraft, zeroDropEvents) = try await runRefine(report: report, segments: [safeSeg])
        let zeroDropJSON = try XCTUnwrap(zeroDropDraft.generationRun?.metricsJSON)
        XCTAssertTrue(zeroDropJSON.contains("\"droppedGapSegments\":0"))
        XCTAssertTrue(zeroDropJSON.contains("\"droppedGapWords\":0"))
        XCTAssertEqual(zeroDropEvents.first?.hadDiscontinuities, true)
        XCTAssertEqual(zeroDropEvents.first?.droppedWordCount, 0)

        // Exact counts are recorded without leaking dropped text.
        let mixedWords = [
            TimedWord(text: "before", startTime: 0.5, endTime: 1.5),
            TimedWord(text: "hallucinated", startTime: 4.0, endTime: 4.5),
            TimedWord(text: "after", startTime: 7.5, endTime: 8.5)
        ]
        let mixedSeg = TranscriptSegment(
            meetingID: meetingID, channel: .system, text: TimedWord.joinedText(mixedWords),
            language: "en", startTime: 0.5, endTime: 8.5, isFinal: true, words: mixedWords)
        let swallowedSeg = TranscriptSegment(
            meetingID: meetingID, channel: .system, text: "secret-swallowed",
            language: "en", startTime: 3.0, endTime: 5.0, isFinal: true,
            words: [TimedWord(text: "secret-swallowed", startTime: 3.5, endTime: 4.5)])
        let (dropDraft, dropEvents) = try await runRefine(
            report: report, segments: [mixedSeg, swallowedSeg])
        let dropJSON = try XCTUnwrap(dropDraft.generationRun?.metricsJSON)
        XCTAssertTrue(dropJSON.contains("\"droppedGapSegments\":1"))
        XCTAssertTrue(dropJSON.contains("\"droppedGapWords\":2"))
        XCTAssertFalse(dropJSON.contains("hallucinated"))
        XCTAssertFalse(dropJSON.contains("secret-swallowed"))
        XCTAssertEqual(dropEvents.first?.droppedWordCount, 2)
        XCTAssertEqual(dropEvents.first?.droppedSegmentCount, 1)
    }

    func testNonFiniteWordTimestampFallsBackToProportionalSplitting() throws {
        // Explicit A2 contract: shared `SegmentWordAlignment` treats any non-finite
        // word timestamp as unavailable, so the splitter falls back proportionally
        // rather than dropping the word.
        let report = try makeReport(systemDiscontinuities: [
            CaptureDiscontinuity(startFrame: 96_000, frameCount: 240_000, reason: .recovery) // [2..7)
        ])
        let words = [
            TimedWord(text: "one", startTime: 0.5, endTime: 1.0),
            TimedWord(text: "two", startTime: .nan, endTime: 1.8),
            TimedWord(text: "three", startTime: 7.2, endTime: 8.0),
            TimedWord(text: "four", startTime: 8.2, endTime: 8.8),
        ]
        let segment = TranscriptSegment(
            meetingID: MeetingID(), channel: .system, text: "one two three four",
            startTime: 0.0, endTime: 9.0, isFinal: true, words: words)

        let result = TranscriptDiscontinuitySplitter.splitWithMetrics(
            [segment], captureReport: report, channel: .system)

        XCTAssertEqual(result.droppedWordCount, 0)
        XCTAssertEqual(result.droppedSegmentCount, 0)
        XCTAssertEqual(result.segments.map(\.text).joined(separator: " "), "one two three four")
        XCTAssertTrue(result.segments.allSatisfy { $0.words == nil })
    }

    func testRefineMeetingRecordsSpeakerAttributionMetricsInDiagnosticsPort() async throws {
        let meetingID = MeetingID()
        let startedAt = Date(timeIntervalSince1970: 1_783_695_600)
        let audioFiles = StaticRefineAudioFiles(audio: RefineMeetingAudio(
            system: RefineMeetingAudioChannel(
                fileURL: URL(fileURLWithPath: "/tmp/system.caf"),
                isSilent: false,
                contentFingerprint: String(repeating: "d", count: 64)),
            microphone: nil))
        let words = [
            TimedWord(text: "first", startTime: 0.5, endTime: 1.2),
            TimedWord(text: "second", startTime: 6.0, endTime: 7.0),
        ]
        let aligned = TranscriptSegment(
            meetingID: meetingID, channel: .system, text: "first second",
            language: "en", startTime: 0, endTime: 8, isFinal: true, words: words)
        let turns = [
            SpeakerTurn(voiceLabel: "S1", startTime: 0, endTime: 4),
            SpeakerTurn(voiceLabel: "S2", startTime: 4, endTime: 8),
        ]
        let recorder = RecordingTranscriptDiagnostics()
        let processor = DiscontinuityCapturingRefineProcessor(
            systemSegments: [aligned], turns: turns)
        let meeting = Meeting(
            id: meetingID, title: "Attribution metrics", startedAt: startedAt,
            endedAt: startedAt.addingTimeInterval(10), audioDirectory: "Audio/test",
            lifecycleState: .ready)

        _ = try await RefineMeeting(
            audioFiles: audioFiles,
            preferences: StaticRefinePreferences(),
            processor: processor,
            store: NoOpRefineStore(),
            diagnostics: recorder,
            now: { startedAt.addingTimeInterval(20) }
        ).execute(RefineMeetingRequest(
            detail: MeetingDetail(meeting: meeting, speakers: [], segments: [], summaries: []),
            progress: { _ in }))

        let events = recorder.attributionEvents()
        XCTAssertEqual(events.count, 1)
        XCTAssertEqual(events[0].workflow, .refine)
        XCTAssertEqual(events[0].metrics.multiTurnSegmentCount, 1)
        XCTAssertEqual(events[0].metrics.wordTimedCount, 1)
    }

    func testUnspacedUnitsPreserveDecomposedLatinCombiningMarks() {
        let input = "今日はe\u{0301}会議です"
        let units = TranscriptDiscontinuitySplitter.unspacedUnits(for: input)
        XCTAssertEqual(units.joined(), input)
        XCTAssertEqual(units.reduce(0) { $0 + $1.count }, input.count)
        XCTAssertTrue(units.contains("e\u{0301}"))
    }
}

struct RecordedSplitDiagnostic: Equatable, Sendable {
    let workflow: TranscriptProcessingWorkflow
    let channel: AudioChannel?
    let hadDiscontinuities: Bool
    let droppedWordCount: Int
    let droppedSegmentCount: Int
}

struct RecordedAttributionDiagnostic: Equatable, Sendable {
    let workflow: TranscriptProcessingWorkflow
    let metrics: SpeakerAttributor.AttributionMetrics
}

final class RecordingTranscriptDiagnostics: TranscriptProcessingDiagnostics, @unchecked Sendable {
    private let lock = NSLock()
    private var recorded: [RecordedSplitDiagnostic] = []
    private var recordedAttribution: [RecordedAttributionDiagnostic] = []

    func recordDiscontinuitySplit(
        workflow: TranscriptProcessingWorkflow,
        channel: AudioChannel?,
        hadDiscontinuities: Bool,
        droppedWordCount: Int,
        droppedSegmentCount: Int
    ) {
        lock.withLock {
            recorded.append(RecordedSplitDiagnostic(
                workflow: workflow,
                channel: channel,
                hadDiscontinuities: hadDiscontinuities,
                droppedWordCount: droppedWordCount,
                droppedSegmentCount: droppedSegmentCount))
        }
    }

    func recordSpeakerAttribution(
        workflow: TranscriptProcessingWorkflow,
        metrics: SpeakerAttributor.AttributionMetrics
    ) {
        lock.withLock {
            recordedAttribution.append(RecordedAttributionDiagnostic(
                workflow: workflow,
                metrics: metrics))
        }
    }

    func events() -> [RecordedSplitDiagnostic] {
        lock.withLock { recorded }
    }

    func attributionEvents() -> [RecordedAttributionDiagnostic] {
        lock.withLock { recordedAttribution }
    }
}

private actor DiscontinuityCapturingRefineProcessor: RefineMeetingProcessor {
    private let systemSegments: [TranscriptSegment]
    private let turns: [SpeakerTurn]
    private let glossary: [GlossaryEntry]
    private let lexicon: VocabularyLexicon
    private var capturedDiscontinuities: [AudioChannel: [Range<TimeInterval>]] = [:]
    private var recordedNormalizedBatches: [[TranscriptSegment]] = []

    init(
        systemSegments: [TranscriptSegment],
        turns: [SpeakerTurn],
        glossary: [GlossaryEntry] = [],
        lexicon: VocabularyLexicon = .system
    ) {
        self.systemSegments = systemSegments
        self.turns = turns
        self.glossary = glossary
        self.lexicon = lexicon
    }

    func recordedDiscontinuities(for channel: AudioChannel) -> [Range<TimeInterval>] {
        capturedDiscontinuities[channel] ?? []
    }

    func normalizedBatches() -> [[TranscriptSegment]] {
        recordedNormalizedBatches
    }

    func normalizeSegments(_ segments: [TranscriptSegment]) async -> [TranscriptSegment] {
        recordedNormalizedBatches.append(segments)
        guard !glossary.isEmpty else { return segments }
        return VocabularyNormalizer.apply(
            glossary: glossary, corrections: [], to: segments, lexicon: lexicon)
    }

    func transcriptionProvider() async -> RefineMeetingTranscriptionProvider {
        RefineMeetingTranscriptionProvider(providerID: "test", modelID: "test", modelRevision: nil)
    }

    func prepare(progress: @escaping RefineMeetingProgressHandler) async throws {}

    func transcribe(
        fileURL: URL,
        hints: TranscriptionHints,
        channel: AudioChannel
    ) async throws -> FileTranscription {
        try await transcribe(fileURL: fileURL, hints: hints, channel: channel, discontinuities: [])
    }

    func transcribe(
        fileURL: URL,
        hints: TranscriptionHints,
        channel: AudioChannel,
        discontinuities: [Range<TimeInterval>]
    ) async throws -> FileTranscription {
        capturedDiscontinuities[channel] = discontinuities
        return FileTranscription(
            text: systemSegments.map(\.text).joined(separator: " "),
            segments: systemSegments,
            audioDuration: 20,
            processingTime: 0.1)
    }

    func diarize(fileURL: URL) async throws -> [SpeakerTurn] { turns }
    func scheduleIdleRelease() async {}
}

private struct StaticRefineAudioFiles: RefineMeetingAudioFiles {
    let audio: RefineMeetingAudio
    func resolveRefineAudio(_ relativeDirectory: String, meetingID: MeetingID) async throws -> RefineMeetingAudio {
        audio
    }
}

private struct StaticRefinePreferences: RefineMeetingPreferences {
    func refineMeetingPreferences() async -> RefineMeetingPreferencesSnapshot {
        RefineMeetingPreferencesSnapshot(transcriptLanguage: .automatic, vocabulary: [])
    }
}

private struct NoOpStopDependencies: StopRecordingAudioFiles, StopRecordingLifecycle {
    func captureFileExists(relativePath: String) async -> Bool { false }
    func kickPostCaptureProcessing() async {}
    func scheduleRecordingEngineRelease() async {}
}

private struct NoOpRefineStore: RefineMeetingStore {
    func installRefinedCast(
        meetingID: MeetingID,
        expectedTranscriptRevision: Int,
        language: String?,
        speakers: [Speaker],
        segments: [TranscriptSegment],
        generationRun: GenerationRun?
    ) async throws {}
    func saveRefineGenerationRun(_ run: GenerationRun) async throws {}
    func saveRefinedCompanionGenerationRun(_ run: GenerationRun, sourceTranscriptRevision: Int) async throws {}
    func replaceRefinedCompanionCards(
        _ cards: [CompanionCard],
        generated artifacts: [CompanionGenerationArtifact],
        for meetingID: MeetingID
    ) async throws {}
}
