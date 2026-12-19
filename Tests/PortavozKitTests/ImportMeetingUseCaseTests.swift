import ApplicationKit
import DiarizationKit
import Foundation
import GRDB
import IntelligenceKit
import PortavozCore
import TranscriptionKit
import XCTest
import os

@testable import StorageKit

final class ImportMeetingUseCaseTests: XCTestCase {
    func testHappyPathPreservesOrderPoliciesAttributionSummaryAndRelease() async throws {
        let fixture = ImportFixture()
        let dependencies = ImportDependencies(
            preferences: .init(
                transcriptLanguage: .fixed(.spanish),
                summaryLanguage: .followSpokenLanguage,
                summaryFallbackLanguage: .english,
                vocabulary: ["Portavoz"],
                glossaryEntries: [GlossaryEntry(canonical: "Portavoz", kind: .product)]),
            transcription: fixture.spanishTranscription,
            turns: [SpeakerTurn(voiceLabel: "S1", startTime: 0, endTime: 8)])
        let useCase = fixture.useCase(dependencies: dependencies)

        let result = try await useCase(fixture.request(dependencies: dependencies))

        let state = await dependencies.state()
        XCTAssertEqual(result, fixture.meetingID)
        XCTAssertEqual(state.progress, [
            .preparingModels,
            .preparingWhisper(size: "1.6 GB", percent: 42),
            .transcribing,
            .identifyingSpeakers,
            .generatingSummary,
        ])
        XCTAssertEqual(state.events, [
            "preferences", "copy", "prepare-transcriber",
            "transcribe", "prepare-diarizer", "diarize", "install",
            "summarize", "save-summary", "release",
        ])
        XCTAssertEqual(state.copiedSource, fixture.source)
        XCTAssertEqual(state.transcriptionLanguageHint, "es")
        XCTAssertEqual(state.transcriptionVocabulary, ["Portavoz"])
        XCTAssertEqual(state.installed?.meeting.id, fixture.meetingID)
        XCTAssertEqual(state.installed?.meeting.title, fixture.title)
        XCTAssertEqual(state.installed?.meeting.startedAt, fixture.now)
        XCTAssertEqual(
            state.installed?.meeting.endedAt,
            fixture.now.addingTimeInterval(fixture.spanishTranscription.audioDuration))
        XCTAssertEqual(state.installed?.meeting.language, "es")
        XCTAssertEqual(state.installed?.meeting.audioDirectory, fixture.audio.relativeDirectory)
        XCTAssertEqual(state.installed?.speakers.map(\.label), ["S1"])
        XCTAssertEqual(state.installed?.segments.map(\.text), [
            "Primero revisamos el presupuesto.",
            "Después acordamos el lanzamiento.",
        ])
        XCTAssertTrue(state.installed?.segments.allSatisfy { $0.speakerID != nil } == true)
        XCTAssertEqual(state.summaryRequest?.targetLanguage, "es")
        XCTAssertEqual(state.summaryRequest?.glossary, ["Portavoz"])
        XCTAssertEqual(state.summaryRequest?.glossaryEntries.map(\.kind), [.product])
        XCTAssertEqual(state.savedSummary?.meetingID, fixture.meetingID)
        let summaryRequest = try XCTUnwrap(state.summaryRequest)
        let run = try XCTUnwrap(state.savedSummaryRun)
        XCTAssertEqual(run.id, fixture.generationRunID)
        XCTAssertEqual(run.providerID, ImportSummaryProviderStub.testProviderID)
        XCTAssertEqual(run.modelID, ImportSummaryProviderStub.testModelID)
        XCTAssertEqual(run.modelRevision, ImportSummaryProviderStub.testModelRevision)
        XCTAssertEqual(
            run.inputFingerprint,
            SummaryFingerprint.compute(
                request: summaryRequest,
                providerID: ImportSummaryProviderStub.testProviderID))
        XCTAssertEqual(run.outputLanguage, "es")
        XCTAssertEqual(run.startedAt, fixture.now)
        XCTAssertEqual(run.finishedAt, fixture.now)
        XCTAssertEqual(run.outcome, .succeeded)
        XCTAssertEqual(
            run.configJSON,
            #"{"operation":"generate","recipeID":"general","sourceTranscriptRevision":0,"workflow":"audio-import"}"#)
        XCTAssertEqual(
            run.metricsJSON,
            #"{"actionItemCount":0,"outputUTF8Bytes":18}"#)
        for privateText in ["presupuesto", "lanzamiento", "Portavoz", "Imported summary"] {
            XCTAssertFalse(run.configJSON.contains(privateText))
            XCTAssertFalse(run.metricsJSON?.contains(privateText) == true)
        }
        XCTAssertTrue(state.standaloneRuns.isEmpty)
        XCTAssertEqual(state.releaseCount, 1)
        XCTAssertTrue(state.discardedAudio.isEmpty)
    }

    func testMixedTranscriptKeepsRecognitionAutomaticAndUsesSummaryFallback() async throws {
        let fixture = ImportFixture()
        let mixed = FileTranscription(
            text: "Hola. We agree.",
            segments: [
                fixture.segment(
                    text: "Esta intervención permanece en español.",
                    language: "es",
                    start: 0,
                    end: 3),
                fixture.segment(
                    text: "This contribution remains in English.",
                    language: "en",
                    start: 3,
                    end: 6),
            ],
            audioDuration: 6,
            processingTime: 1)
        let dependencies = ImportDependencies(
            preferences: .init(
                transcriptLanguage: .automatic,
                summaryLanguage: .followSpokenLanguage,
                summaryFallbackLanguage: .spanish,
                vocabulary: []),
            transcription: mixed,
            turns: [])

        _ = try await fixture.useCase(dependencies: dependencies)(
            fixture.request(dependencies: dependencies))

        let state = await dependencies.state()
        XCTAssertNil(state.transcriptionLanguageHint)
        XCTAssertNil(state.installed?.meeting.language)
        XCTAssertEqual(state.summaryRequest?.targetLanguage, "es")
        XCTAssertTrue(state.installed?.segments.allSatisfy { $0.speakerID == nil } == true)
    }

    func testDiarizationFailureDegradesToUnattributedTranscript() async throws {
        let fixture = ImportFixture()
        let dependencies = ImportDependencies(
            transcription: fixture.spanishTranscription,
            failures: [.diarization])

        let meetingID = try await fixture.useCase(dependencies: dependencies)(
            fixture.request(dependencies: dependencies))

        let state = await dependencies.state()
        XCTAssertEqual(meetingID, fixture.meetingID)
        XCTAssertTrue(state.installed?.speakers.isEmpty == true)
        XCTAssertTrue(state.installed?.segments.allSatisfy { $0.speakerID == nil } == true)
        XCTAssertEqual(state.releaseCount, 1)
        XCTAssertTrue(state.discardedAudio.isEmpty)
    }

    func testSummaryGenerationFailureDoesNotDiscardCommittedMeeting() async throws {
        let fixture = ImportFixture()
        let dependencies = ImportDependencies(
            transcription: fixture.spanishTranscription,
            failures: [.summaryGeneration])

        _ = try await fixture.useCase(dependencies: dependencies)(
            fixture.request(dependencies: dependencies))

        let state = await dependencies.state()
        XCTAssertNotNil(state.installed)
        XCTAssertNil(state.savedSummary)
        XCTAssertEqual(state.standaloneRuns.count, 1)
        XCTAssertEqual(state.standaloneRuns.first?.outcome, .failed)
        XCTAssertEqual(state.standaloneRuns.first?.metricsJSON, #"{"failureCategory":"unknown"}"#)
        XCTAssertTrue(state.discardedAudio.isEmpty)
        XCTAssertEqual(state.releaseCount, 1)
    }

    func testSummaryFailureCategoryIsRecordedAndReported() async throws {
        let fixture = ImportFixture()
        let dependencies = ImportDependencies(
            transcription: fixture.spanishTranscription,
            failures: [.summaryTruncation])
        let reported = OSAllocatedUnfairLock<[SummaryGenerationFailureEvent]>(initialState: [])

        _ = try await fixture.useCase(dependencies: dependencies) { event in
            reported.withLock { $0.append(event) }
        }(fixture.request(dependencies: dependencies))

        let state = await dependencies.state()
        XCTAssertNotNil(state.installed)
        XCTAssertEqual(state.standaloneRuns.map(\.outcome), [.failed])
        XCTAssertEqual(state.standaloneRuns.first?.metricsJSON, #"{"failureCategory":"truncated"}"#)
        XCTAssertEqual(reported.withLock { $0.map(\.category) }, [.truncated])
        XCTAssertEqual(reported.withLock { $0.first?.durationMilliseconds }, 0)
    }

    func testSummaryPersistenceFailureDoesNotFailCommittedMeeting() async throws {
        let fixture = ImportFixture()
        let dependencies = ImportDependencies(
            transcription: fixture.spanishTranscription,
            failures: [.summaryPersistence])

        let meetingID = try await fixture.useCase(dependencies: dependencies)(
            fixture.request(dependencies: dependencies))

        let state = await dependencies.state()
        XCTAssertEqual(meetingID, fixture.meetingID)
        XCTAssertNotNil(state.installed)
        XCTAssertNil(state.savedSummary)
        XCTAssertEqual(state.standaloneRuns.count, 1)
        XCTAssertEqual(state.standaloneRuns.first?.outcome, .failed)
        XCTAssertEqual(
            state.standaloneRuns.first?.metricsJSON,
            #"{"actionItemCount":0,"outputUTF8Bytes":18}"#)
        XCTAssertTrue(state.discardedAudio.isEmpty)
        XCTAssertEqual(state.releaseCount, 1)
    }

    func testSummaryCancellationIsRecordedWithoutFailingCommittedMeeting() async throws {
        let fixture = ImportFixture()
        let dependencies = ImportDependencies(
            transcription: fixture.spanishTranscription,
            failures: [.summaryCancellation])

        let meetingID = try await fixture.useCase(dependencies: dependencies)(
            fixture.request(dependencies: dependencies))

        let state = await dependencies.state()
        XCTAssertEqual(meetingID, fixture.meetingID)
        XCTAssertNotNil(state.installed)
        XCTAssertNil(state.savedSummary)
        XCTAssertEqual(state.standaloneRuns.count, 1)
        XCTAssertEqual(state.standaloneRuns.first?.outcome, .cancelled)
        XCTAssertTrue(state.discardedAudio.isEmpty)
        XCTAssertEqual(state.releaseCount, 1)
    }

    func testUnavailableSummaryProviderCreatesNoSyntheticAttempt() async throws {
        let fixture = ImportFixture()
        let dependencies = ImportDependencies(
            transcription: fixture.spanishTranscription,
            failures: [.summaryUnavailable])

        let meetingID = try await fixture.useCase(dependencies: dependencies)(
            fixture.request(dependencies: dependencies))

        let state = await dependencies.state()
        XCTAssertEqual(meetingID, fixture.meetingID)
        XCTAssertNotNil(state.installed)
        XCTAssertNil(state.summaryRequest)
        XCTAssertNil(state.savedSummaryRun)
        XCTAssertTrue(state.standaloneRuns.isEmpty)
        XCTAssertFalse(state.events.contains("summarize"))
        XCTAssertEqual(state.releaseCount, 1)
    }

    func testTranscriberPreparationFailureDiscardsCopyWithoutSchedulingRelease() async {
        let fixture = ImportFixture()
        let dependencies = ImportDependencies(
            transcription: fixture.spanishTranscription,
            failures: [.transcriberPreparation])

        await XCTAssertThrowsErrorAsync {
            _ = try await fixture.useCase(dependencies: dependencies)(
                fixture.request(dependencies: dependencies))
        }

        let state = await dependencies.state()
        XCTAssertEqual(state.discardedAudio, [fixture.audio])
        XCTAssertEqual(state.releaseCount, 0)
        XCTAssertNil(state.installed)
    }

    func testDiarizerPreparationFailureKeepsRecognizedWordsWithoutInventingSpeakers() async throws {
        let fixture = ImportFixture()
        let silent = FileTranscription(text: "", segments: [], audioDuration: 8, processingTime: 0)
        let cases = [(fixture.spanishTranscription, [
            "Primero revisamos el presupuesto.", "Después acordamos el lanzamiento.",
        ]), (silent, [])]
        for (transcription, expected) in cases {
            let dependencies = ImportDependencies(transcription: transcription, failures: [.diarizerPreparation])
            let result = try await fixture.useCase(dependencies: dependencies)(
                fixture.request(dependencies: dependencies))

            let state = await dependencies.state()
            XCTAssertEqual(result, fixture.meetingID)
            XCTAssertEqual(state.installed?.segments.map(\.text), expected)
            XCTAssertTrue(state.installed?.speakers.isEmpty == true)
            XCTAssertFalse(state.events.contains("diarize"), "Do not invoke an unprepared capability")
            XCTAssertTrue(state.discardedAudio.isEmpty)
            XCTAssertEqual(state.releaseCount, 1)
        }
    }

    func testCancellationDuringOptionalAttributionCannotPublish() async {
        let fixture = ImportFixture()
        for failure in [ImportFailure.diarizerPreparationCancellation, .diarizationCancellation] {
            let dependencies = ImportDependencies(transcription: fixture.spanishTranscription, failures: [failure])
            do {
                _ = try await fixture.useCase(dependencies: dependencies)(
                    fixture.request(dependencies: dependencies))
                XCTFail("Cancellation must not become successful degraded attribution")
            } catch { XCTAssertTrue(error is CancellationError) }

            let state = await dependencies.state()
            XCTAssertTrue(state.events.contains("transcribe"))
            XCTAssertEqual(state.events.contains("diarize"), failure == .diarizationCancellation)
            XCTAssertNil(state.installed)
            XCTAssertEqual(state.discardedAudio, [fixture.audio])
            XCTAssertEqual(state.releaseCount, 1)
        }
    }

    func testCancelledOptionalCapabilityReturningNormallyCannotPublish() async {
        let fixture = ImportFixture()
        for failure in [ImportFailure.diarizerPreparationTaskCancellation, .diarizationTaskCancellation] {
            let dependencies = ImportDependencies(transcription: fixture.spanishTranscription, failures: [failure])
            // Cancel the child task without throwing from the capability: native
            // operations may finish successfully after cancellation is requested.
            let task = Task {
                try await fixture.useCase(dependencies: dependencies)(fixture.request(dependencies: dependencies))
            }
            do {
                _ = try await task.value
                XCTFail("A cancelled import must not publish a late successful capability result")
            } catch { XCTAssertTrue(error is CancellationError) }

            let state = await dependencies.state()
            XCTAssertEqual(state.events.contains("diarize"), failure == .diarizationTaskCancellation)
            XCTAssertNil(state.installed)
            XCTAssertEqual(state.discardedAudio, [fixture.audio])
            XCTAssertEqual(state.releaseCount, 1)
        }
    }

    func testTranscriptionOrStorageFailureRollsBackCopiedAudio() async {
        for failure in [ImportFailure.transcription, .aggregatePersistence] {
            let fixture = ImportFixture()
            let dependencies = ImportDependencies(
                transcription: fixture.spanishTranscription,
                failures: [failure])

            await XCTAssertThrowsErrorAsync {
                _ = try await fixture.useCase(dependencies: dependencies)(
                    fixture.request(dependencies: dependencies))
            }

            let state = await dependencies.state()
            XCTAssertEqual(state.discardedAudio, [fixture.audio], "failure: \(failure)")
            XCTAssertEqual(state.releaseCount, 1, "failure: \(failure)")
        }
    }

    func testRollbackFailureDoesNotMaskRequiredImportFailure() async {
        let fixture = ImportFixture()
        let dependencies = ImportDependencies(
            transcription: fixture.spanishTranscription,
            failures: [.transcription, .audioDiscard])

        do {
            _ = try await fixture.useCase(dependencies: dependencies)(
                fixture.request(dependencies: dependencies))
            XCTFail("transcription failure must escape")
        } catch {
            XCTAssertTrue(error is ImportDependencyError)
        }
        let state = await dependencies.state()
        XCTAssertEqual(state.discardAttempts, 1)
    }

    func testRealStoreAdapterPersistsAggregateAndSummary() async throws {
        let fixture = ImportFixture()
        let store = try MeetingStore.inMemory()
        let dependencies = ImportDependencies(transcription: fixture.spanishTranscription)
        let useCase = ImportMeeting(
            audioFiles: dependencies,
            preferences: dependencies,
            processor: dependencies,
            store: store,
            summaryProviders: dependencies,
            makeMeetingID: { fixture.meetingID },
            makeGenerationRunID: { fixture.generationRunID },
            now: { fixture.now })

        _ = try await useCase(fixture.request(dependencies: dependencies))

        let detail = try await store.detail(fixture.meetingID)
        let summary = try await store.summary(fixture.meetingID)
        let run = try await store.generationRun(forSummary: fixture.meetingID)
        XCTAssertEqual(detail?.meeting.title, fixture.title)
        XCTAssertEqual(detail?.speakers.map(\.label), ["S1"])
        XCTAssertEqual(detail?.segments.count, 2)
        XCTAssertEqual(summary?.draft.markdown, "# Imported summary")
        XCTAssertEqual(run?.id, fixture.generationRunID)
        XCTAssertEqual(run?.providerID, ImportSummaryProviderStub.testProviderID)
    }

    func testRealStoreSummaryRollbackRetainsMeetingAndFailedAttempt() async throws {
        let fixture = ImportFixture()
        let store = try MeetingStore.inMemory()
        let dependencies = ImportDependencies(transcription: fixture.spanishTranscription)
        try await store.database.write { db in
            try db.execute(sql: """
                CREATE TRIGGER reject_import_summary
                BEFORE INSERT ON summary
                BEGIN
                    SELECT RAISE(ABORT, 'injected import summary failure');
                END
                """)
        }
        let useCase = ImportMeeting(
            audioFiles: dependencies,
            preferences: dependencies,
            processor: dependencies,
            store: store,
            summaryProviders: dependencies,
            makeMeetingID: { fixture.meetingID },
            makeGenerationRunID: { fixture.generationRunID },
            now: { fixture.now })

        let meetingID = try await useCase(fixture.request(dependencies: dependencies))

        let detail = try await store.detail(meetingID)
        let summary = try await store.summary(meetingID)
        let runs = try await store.generationRuns(for: meetingID)
        XCTAssertNotNil(detail)
        XCTAssertNil(summary)
        XCTAssertEqual(runs.count, 1)
        XCTAssertEqual(runs.first?.id, fixture.generationRunID)
        XCTAssertEqual(runs.first?.outcome, .failed)
        XCTAssertEqual(
            runs.first?.metricsJSON,
            #"{"actionItemCount":0,"outputUTF8Bytes":18}"#)
    }

    func testImportedAggregateTransactionRollsBackWhenChildInsertFails() async throws {
        let fixture = ImportFixture()
        let store = try MeetingStore.inMemory()
        let speaker = Speaker(meetingID: fixture.meetingID, label: "S1")
        var segment = fixture.spanishTranscription.segments[0]
        segment.speakerID = speaker.id
        let meeting = Meeting(
            id: fixture.meetingID,
            title: fixture.title,
            startedAt: fixture.now,
            endedAt: fixture.now.addingTimeInterval(8),
            language: "es",
            audioDirectory: fixture.audio.relativeDirectory)
        try await store.database.write { db in
            try db.execute(sql: """
                CREATE TRIGGER reject_import_segment
                BEFORE INSERT ON segment
                BEGIN
                    SELECT RAISE(ABORT, 'injected import child failure');
                END
                """)
        }

        do {
            try await store.saveImportedMeeting(
                meeting,
                speakers: [speaker],
                segments: [segment])
            XCTFail("child failure must reject the whole imported aggregate")
        } catch {
            let detail = try await store.detail(fixture.meetingID)
            let meetings = try await store.meetings()
            XCTAssertNil(detail)
            XCTAssertFalse(meetings.contains { $0.id == fixture.meetingID })
        }
    }

    func testImportedAggregateRejectsChildrenOutsideItsOwnershipBoundary() async throws {
        let fixture = ImportFixture()
        let store = try MeetingStore.inMemory()
        let meeting = Meeting(
            id: fixture.meetingID,
            title: fixture.title,
            startedAt: fixture.now,
            endedAt: fixture.now.addingTimeInterval(8),
            language: "es",
            audioDirectory: fixture.audio.relativeDirectory)
        let foreignSpeaker = Speaker(meetingID: MeetingID(), label: "S1")
        var unknownSpeakerSegment = fixture.spanishTranscription.segments[0]
        unknownSpeakerSegment.speakerID = SpeakerID()

        for children in [
            ([foreignSpeaker], [TranscriptSegment]()),
            ([Speaker](), [unknownSpeakerSegment]),
        ] {
            do {
                try await store.saveImportedMeeting(
                    meeting,
                    speakers: children.0,
                    segments: children.1)
                XCTFail("foreign imported children must be rejected")
            } catch let error as StorageError {
                guard case .invalidImportedMeeting = error else {
                    return XCTFail("unexpected storage error: \(error)")
                }
            }
        }

        let meetings = try await store.meetings()
        XCTAssertTrue(meetings.isEmpty)
    }

    func testRecordedAtPreservesSourceTimestampInsteadOfImportTime() async throws {
        let fixture = ImportFixture()
        let recordedAt = Date(timeIntervalSince1970: 1_700_000_000)
        let dependencies = ImportDependencies(transcription: fixture.spanishTranscription)
        let request = ImportMeetingRequest(
            sourceURL: fixture.source,
            title: fixture.title,
            recordedAt: recordedAt
        ) { phase in
            await dependencies.record(progress: phase)
        }

        _ = try await fixture.useCase(dependencies: dependencies)(request)

        let state = await dependencies.state()
        XCTAssertEqual(
            state.installed?.meeting.startedAt,
            recordedAt.addingTimeInterval(-fixture.spanishTranscription.audioDuration),
            "a modification date marks the end of the recording")
        XCTAssertEqual(state.installed?.meeting.endedAt, recordedAt)
        XCTAssertEqual(
            state.summaryRequest?.meetingDate,
            state.installed?.meeting.startedAt,
            "relative deadlines resolve against the recording, not the import")
    }

    func testSilentOrZeroDurationAudioSkipsSummaryGeneration() async throws {
        let fixture = ImportFixture()
        let emptyTranscript = FileTranscription(text: "", segments: [], audioDuration: 12, processingTime: 0)
        let zeroDuration = FileTranscription(
            text: "Hola",
            segments: fixture.spanishTranscription.segments,
            audioDuration: 0,
            processingTime: 0)

        for transcription in [emptyTranscript, zeroDuration] {
            let dependencies = ImportDependencies(transcription: transcription)
            _ = try await fixture.useCase(dependencies: dependencies)(
                fixture.request(dependencies: dependencies))

            let state = await dependencies.state()
            XCTAssertFalse(state.events.contains("summarize"))
            XCTAssertFalse(state.progress.contains(.generatingSummary))
            XCTAssertNil(state.savedSummary)
            XCTAssertEqual(state.releaseCount, 1)
        }
    }

    func testCancelledSummaryPersistsCancellationRunEvenWhenParentTaskIsCancelled() async throws {
        let fixture = ImportFixture()
        let dependencies = ImportDependencies(transcription: fixture.spanishTranscription)
        let store = CancellationAwareImportStore()
        // The provider cancels its own task; the cancelled run must still persist.
        let cancellableUseCase = ImportMeeting(
            audioFiles: dependencies,
            preferences: dependencies,
            processor: dependencies,
            store: store,
            summaryProviders: CancellingSummaryResolver(),
            makeMeetingID: { fixture.meetingID },
            makeGenerationRunID: { fixture.generationRunID },
            now: { fixture.now })

        let parentTask = Task {
            try await cancellableUseCase.execute(fixture.request(dependencies: dependencies))
        }
        _ = try await parentTask.value

        let savedRuns = await store.savedRuns
        XCTAssertEqual(savedRuns.map(\.outcome), [.cancelled])
    }
}

private actor CancellationAwareImportStore: ImportMeetingStore {
    private(set) var savedRuns: [GenerationRun] = []

    func installImportedMeeting(
        _ meeting: Meeting,
        speakers: [Speaker],
        segments: [TranscriptSegment]
    ) async throws -> Int {
        meeting.transcriptRevision
    }

    func saveImportedSummary(_ draft: SummaryDraft, generationRun: GenerationRun) async throws {
        try Task.checkCancellation()
        savedRuns.append(generationRun)
    }

    func saveImportedSummaryRun(_ run: GenerationRun) async throws {
        // Mirrors GRDB's cancellation-aware write behavior.
        try Task.checkCancellation()
        savedRuns.append(run)
    }
}

private struct CancellingSummaryResolver: ImportMeetingSummaryProviderResolver {
    func resolveImportMeetingSummaryProvider() async -> ImportMeetingSummaryProviderResolution {
        .available(CancellingSummaryProvider())
    }
}

private struct CancellingSummaryProvider: ImportMeetingSummaryProvider {
    let providerID = "cancel-test"
    let modelID = "cancel-model"
    let modelRevision: String? = nil

    func summarize(_ request: SummaryRequest) async throws -> SummaryDraft {
        withUnsafeCurrentTask { $0?.cancel() }
        throw CancellationError()
    }
}

private struct ImportFixture: Sendable {
    let meetingID = MeetingID(rawValue: UUID(uuidString: "A1000000-0000-0000-0000-000000000001")!)
    let generationRunID = GenerationRunID(rawValue: UUID(
        uuidString: "A2000000-0000-0000-0000-000000000002")!)
    let source = URL(fileURLWithPath: "/tmp/quarterly.m4a")
    let title = "Imported · quarterly"
    let now = Date(timeIntervalSince1970: 1_750_000_000)

    var audio: ImportedMeetingAudio {
        ImportedMeetingAudio(
            fileURL: URL(fileURLWithPath: "/scratch/Audio/\(meetingID.rawValue)/system.m4a"),
            relativeDirectory: "Audio/\(meetingID.rawValue.uuidString)")
    }

    var spanishTranscription: FileTranscription {
        FileTranscription(
            text: "Primero revisamos. Después acordamos.",
            segments: [
                segment(
                    text: "Después acordamos el lanzamiento.",
                    language: "es",
                    start: 4,
                    end: 8),
                segment(
                    text: "Primero revisamos el presupuesto.",
                    language: "es",
                    start: 0,
                    end: 4),
            ],
            audioDuration: 8,
            processingTime: 1)
    }

    func segment(
        text: String,
        language: String,
        start: TimeInterval,
        end: TimeInterval
    ) -> TranscriptSegment {
        TranscriptSegment(
            meetingID: meetingID,
            channel: .system,
            text: text,
            language: language,
            startTime: start,
            endTime: end,
            isFinal: true)
    }

    func request(dependencies: ImportDependencies) -> ImportMeetingRequest {
        ImportMeetingRequest(sourceURL: source, title: title) { phase in
            await dependencies.record(progress: phase)
        }
    }

    func useCase(
        dependencies: ImportDependencies,
        onSummaryFailure: (@Sendable (SummaryGenerationFailureEvent) -> Void)? = nil
    ) -> ImportMeeting {
        ImportMeeting(
            audioFiles: dependencies,
            preferences: dependencies,
            processor: dependencies,
            store: dependencies,
            summaryProviders: dependencies,
            makeMeetingID: { meetingID },
            makeGenerationRunID: { generationRunID },
            now: { now },
            onSummaryFailure: onSummaryFailure)
    }
}

private enum ImportFailure: Hashable, Sendable {
    case transcriberPreparation
    case diarizerPreparation
    case diarizerPreparationCancellation
    case diarizerPreparationTaskCancellation
    case transcription
    case diarization
    case diarizationCancellation
    case diarizationTaskCancellation
    case aggregatePersistence
    case summaryUnavailable
    case summaryGeneration
    case summaryCancellation
    case summaryTruncation
    case summaryPersistence
    case audioDiscard
}

private struct ImportDependencyError: Error {}

private struct InstalledImport: Sendable {
    let meeting: Meeting
    let speakers: [Speaker]
    let segments: [TranscriptSegment]
}

private struct ImportDependencyState: Sendable {
    let events: [String]
    let progress: [ImportMeetingProgress]
    let copiedSource: URL?
    let discardedAudio: [ImportedMeetingAudio]
    let discardAttempts: Int
    let transcriptionLanguageHint: String?
    let transcriptionVocabulary: [String]
    let installed: InstalledImport?
    let summaryRequest: SummaryRequest?
    let savedSummary: SummaryDraft?
    let savedSummaryRun: GenerationRun?
    let standaloneRuns: [GenerationRun]
    let releaseCount: Int
}

private actor ImportDependencies:
    ImportMeetingAudioFiles,
    ImportMeetingPreferences,
    ImportMeetingProcessor,
    ImportMeetingStore,
    ImportMeetingSummaryProviderResolver
{
    private let preferences: ImportMeetingPreferencesSnapshot
    private let transcription: FileTranscription
    private let turns: [SpeakerTurn]
    private let failures: Set<ImportFailure>
    private var events: [String] = []
    private var progressEvents: [ImportMeetingProgress] = []
    private var copiedSource: URL?
    private var discardedAudio: [ImportedMeetingAudio] = []
    private var discardAttempts = 0
    private var transcriptionLanguageHint: String?
    private var transcriptionVocabulary: [String] = []
    private var installed: InstalledImport?
    private var summaryRequest: SummaryRequest?
    private var savedSummary: SummaryDraft?
    private var savedSummaryRun: GenerationRun?
    private var standaloneRuns: [GenerationRun] = []
    private var releaseCount = 0

    init(
        preferences: ImportMeetingPreferencesSnapshot = .init(
            transcriptLanguage: .automatic,
            summaryLanguage: .followSpokenLanguage,
            summaryFallbackLanguage: .english,
            vocabulary: []),
        transcription: FileTranscription,
        turns: [SpeakerTurn] = [
            SpeakerTurn(voiceLabel: "S1", startTime: 0, endTime: 8),
        ],
        failures: Set<ImportFailure> = []
    ) {
        self.preferences = preferences
        self.transcription = transcription
        self.turns = turns
        self.failures = failures
    }

    func record(progress: ImportMeetingProgress) {
        progressEvents.append(progress)
    }

    func importMeetingPreferences() -> ImportMeetingPreferencesSnapshot {
        events.append("preferences")
        return preferences
    }

    func copySystemAudio(
        from source: URL,
        meetingID: MeetingID
    ) -> ImportedMeetingAudio {
        events.append("copy")
        copiedSource = source
        return ImportedMeetingAudio(
            fileURL: URL(fileURLWithPath: "/scratch/Audio/\(meetingID.rawValue)/system.m4a"),
            relativeDirectory: "Audio/\(meetingID.rawValue.uuidString)")
    }

    func discardImportedAudio(_ audio: ImportedMeetingAudio) throws {
        events.append("discard")
        discardAttempts += 1
        if failures.contains(.audioDiscard) { throw ImportDependencyError() }
        discardedAudio.append(audio)
    }

    func prepareTranscriber(
        progress: @escaping ImportMeetingProgressHandler
    ) async throws {
        events.append("prepare-transcriber")
        if failures.contains(.transcriberPreparation) { throw ImportDependencyError() }
        await progress(.preparingWhisper(size: "1.6 GB", percent: 42))
    }

    func prepareDiarizer() throws {
        events.append("prepare-diarizer")
        if failures.contains(.diarizerPreparation) { throw ImportDependencyError() }
        if failures.contains(.diarizerPreparationCancellation) { throw CancellationError() }
        if failures.contains(.diarizerPreparationTaskCancellation) { withUnsafeCurrentTask { $0?.cancel() } }
    }

    func transcribe(
        audio: ImportedMeetingAudio,
        meetingID: MeetingID,
        languageHint: String?,
        vocabulary: [String]
    ) throws -> FileTranscription {
        events.append("transcribe")
        transcriptionLanguageHint = languageHint
        transcriptionVocabulary = vocabulary
        if failures.contains(.transcription) { throw ImportDependencyError() }
        return transcription
    }

    func diarize(audio: ImportedMeetingAudio) throws -> [SpeakerTurn] {
        events.append("diarize")
        if failures.contains(.diarization) { throw ImportDependencyError() }
        if failures.contains(.diarizationCancellation) { throw CancellationError() }
        if failures.contains(.diarizationTaskCancellation) { withUnsafeCurrentTask { $0?.cancel() } }
        return turns
    }

    func scheduleIdleRelease() {
        events.append("release")
        releaseCount += 1
    }

    func installImportedMeeting(
        _ meeting: Meeting,
        speakers: [Speaker],
        segments: [TranscriptSegment]
    ) throws -> Int {
        events.append("install")
        if failures.contains(.aggregatePersistence) { throw ImportDependencyError() }
        installed = InstalledImport(meeting: meeting, speakers: speakers, segments: segments)
        return meeting.transcriptRevision
    }

    func resolveImportMeetingSummaryProvider()
        -> ImportMeetingSummaryProviderResolution {
        if failures.contains(.summaryUnavailable) { return .unavailable }
        return .available(ImportSummaryProviderStub(dependencies: self))
    }

    func summarizeImportedMeeting(_ request: SummaryRequest) throws -> SummaryDraft {
        events.append("summarize")
        summaryRequest = request
        if failures.contains(.summaryCancellation) { throw CancellationError() }
        if failures.contains(.summaryGeneration) { throw ImportDependencyError() }
        if failures.contains(.summaryTruncation) { throw SummaryGenerationError.truncated }
        return SummaryDraft(
            meetingID: request.meetingID,
            recipeID: request.recipe.id,
            language: request.targetLanguage,
            markdown: "# Imported summary",
            actionItems: [])
    }

    func saveImportedSummary(
        _ draft: SummaryDraft,
        generationRun: GenerationRun
    ) throws {
        events.append("save-summary")
        if failures.contains(.summaryPersistence) { throw ImportDependencyError() }
        savedSummary = draft
        savedSummaryRun = generationRun
    }

    func saveImportedSummaryRun(_ run: GenerationRun) {
        events.append("save-summary-run")
        standaloneRuns.append(run)
    }

    func state() -> ImportDependencyState {
        ImportDependencyState(
            events: events,
            progress: progressEvents,
            copiedSource: copiedSource,
            discardedAudio: discardedAudio,
            discardAttempts: discardAttempts,
            transcriptionLanguageHint: transcriptionLanguageHint,
            transcriptionVocabulary: transcriptionVocabulary,
            installed: installed,
            summaryRequest: summaryRequest,
            savedSummary: savedSummary,
            savedSummaryRun: savedSummaryRun,
            standaloneRuns: standaloneRuns,
            releaseCount: releaseCount)
    }
}

private struct ImportSummaryProviderStub: ImportMeetingSummaryProvider {
    static let testProviderID = "import-test-provider"
    static let testModelID = "import-test-model"
    static let testModelRevision = "import-test-revision"

    let dependencies: ImportDependencies

    let providerID = Self.testProviderID
    let modelID = Self.testModelID
    let modelRevision: String? = Self.testModelRevision

    func summarize(_ request: SummaryRequest) async throws -> SummaryDraft {
        try await dependencies.summarizeImportedMeeting(request)
    }
}

private func XCTAssertThrowsErrorAsync(
    _ expression: () async throws -> Void,
    file: StaticString = #filePath,
    line: UInt = #line
) async {
    do {
        try await expression()
        XCTFail("expected expression to throw", file: file, line: line)
    } catch {
        // Expected.
    }
}
