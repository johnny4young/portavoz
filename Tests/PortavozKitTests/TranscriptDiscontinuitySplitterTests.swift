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
    }
}

private actor DiscontinuityCapturingRefineProcessor: RefineMeetingProcessor {
    private let systemSegments: [TranscriptSegment]
    private let turns: [SpeakerTurn]
    private var capturedDiscontinuities: [AudioChannel: [Range<TimeInterval>]] = [:]

    init(systemSegments: [TranscriptSegment], turns: [SpeakerTurn]) {
        self.systemSegments = systemSegments
        self.turns = turns
    }

    func recordedDiscontinuities(for channel: AudioChannel) -> [Range<TimeInterval>] {
        capturedDiscontinuities[channel] ?? []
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
