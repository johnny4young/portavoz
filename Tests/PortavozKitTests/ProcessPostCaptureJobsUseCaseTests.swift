@testable import ApplicationKit
import DiarizationKit
import Foundation
import os
import IntelligenceKit
import PortavozCore
import StorageKit
import TranscriptionKit
import XCTest

private let processPostCaptureNow = Date(timeIntervalSince1970: 1_784_337_600)

final class ProcessPostCaptureJobsUseCaseTests: XCTestCase {
    private var now: Date { processPostCaptureNow }

    func testTranscriptionOwnsFilteringAttributionFollowUpAndResourceRelease() async throws {
        let fixture = Fixture(now: now)
        let systemAsset = fixture.asset(channel: .system, sha256: "system-sha")
        let microphoneAsset = fixture.asset(channel: .microphone, sha256: "microphone-sha")
        let assets = [systemAsset, microphoneAsset]
        let fingerprint = try XCTUnwrap(InitialTranscriptionOperationFingerprint.compute(
            meetingID: fixture.meeting.id,
            transcriptRevision: fixture.meeting.transcriptRevision,
            assets: assets))
        let job = fixture.job(kind: .transcription, fingerprint: fingerprint)
        let system = fixture.segment(
            channel: .system, text: "Hello", language: "en", start: 0)
        let systemMark = fixture.segment(
            channel: .system, text: "?", language: "en", start: 0.5)
        let noise = fixture.segment(
            channel: .microphone, text: ".", language: "es", start: 1)
        let microphone = fixture.segment(
            channel: .microphone, text: "Gracias", language: "es", start: 2)
        let store = WorkflowStoreFake(
            jobs: [job],
            details: [fixture.meeting.id: fixture.detail()],
            assets: [fixture.meeting.id: assets])
        let capabilities = WorkflowCapabilitiesFake(
            transcriptions: [
                .system: fixture.transcription([system, systemMark]),
                .microphone: fixture.transcription([noise, microphone])
            ])
        let events = EventRecorder()
        let workflow = ProcessPostCaptureJobs(
            store: store,
            capabilities: capabilities,
            heartbeatInterval: .seconds(3_600),
            now: { processPostCaptureNow })

        let result = await workflow.execute(.init(owner: "test-owner") { event in
            await events.record(event)
        })

        XCTAssertEqual(result.processedJobCount, 1)
        XCTAssertTrue(result.durableStateChanged)
        XCTAssertTrue(result.issues.isEmpty)
        let storedPublication = await store.transcriptionPublication()
        let publication = try XCTUnwrap(storedPublication)
        XCTAssertEqual(publication.artifact.language, nil)
        // Punctuation-only rows are dropped on both channels.
        XCTAssertEqual(publication.artifact.segments.map(\.text), ["Hello", "Gracias"])
        XCTAssertEqual(publication.artifact.segments.map(\.language), ["en", "es"])
        XCTAssertEqual(publication.followUps.count, 1)
        XCTAssertEqual(publication.followUps.first?.kind, .diarization)
        XCTAssertEqual(publication.followUps.first?.priority, 20)
        let channels = await capabilities.transcribedChannels()
        let releaseCount = await capabilities.releaseCount()
        let actions = await capabilities.actionMeetingIDs()
        let recordedEvents = await events.snapshot()
        XCTAssertEqual(channels, [.system, .microphone])
        XCTAssertEqual(releaseCount, 1)
        XCTAssertTrue(actions.isEmpty)
        XCTAssertEqual(recordedEvents, [
            .started(kind: .transcription, attempt: 1),
            .finished(
                kind: .transcription,
                attempt: 1,
                outcome: .succeeded,
                durableStateChanged: true)
        ])
    }

    func testPostCaptureKeepsHighConfidenceNumericMicrophoneReply() async throws {
        let fixture = Fixture(now: now)
        let microphoneAsset = fixture.asset(channel: .microphone, sha256: "microphone-sha")
        let assets = [microphoneAsset]
        let fingerprint = try XCTUnwrap(InitialTranscriptionOperationFingerprint.compute(
            meetingID: fixture.meeting.id,
            transcriptRevision: fixture.meeting.transcriptRevision,
            assets: assets))
        let job = fixture.job(kind: .transcription, fingerprint: fingerprint)
        let punctuation = TranscriptSegment(
            meetingID: fixture.meeting.id, channel: .microphone, text: ".",
            language: "es", startTime: 1, endTime: 1.4, confidence: 0.97, isFinal: true)
        let lowConfidenceNumber = TranscriptSegment(
            meetingID: fixture.meeting.id, channel: .microphone, text: "50.",
            language: "es", startTime: 2, endTime: 2.5, confidence: 0.2, isFinal: true)
        let number = TranscriptSegment(
            meetingID: fixture.meeting.id, channel: .microphone, text: "50.",
            language: "es", startTime: 3, endTime: 3.5, confidence: 0.97, isFinal: true)
        let store = WorkflowStoreFake(
            jobs: [job],
            details: [fixture.meeting.id: fixture.detail()],
            assets: [fixture.meeting.id: assets])
        let capabilities = WorkflowCapabilitiesFake(
            transcriptions: [.microphone: fixture.transcription([punctuation, lowConfidenceNumber, number])])
        let workflow = ProcessPostCaptureJobs(
            store: store,
            capabilities: capabilities,
            heartbeatInterval: .seconds(3_600),
            now: { processPostCaptureNow })

        let result = await workflow.execute(.init(owner: "test-owner"))

        XCTAssertEqual(result.processedJobCount, 1)
        let storedPublication = await store.transcriptionPublication()
        let published = try XCTUnwrap(storedPublication)
        XCTAssertEqual(published.artifact.segments.map(\.text), ["50."])
        XCTAssertEqual(published.artifact.segments.map(\.channel), [.microphone])
        XCTAssertEqual(published.artifact.segments.map(\.startTime), [3])
    }

    func testPostCaptureSplitsBeforeNormalizingVocabulary() async throws {
        let glossary = [GlossaryEntry(canonical: "FastAPI", kind: .product)]
        let lexicon = VocabularyLexicon { word, _ in
            ["we", "use", "works"].contains(word.lowercased())
        }
        let fixture = Fixture(now: now)
        let systemAsset = fixture.asset(channel: .system, sha256: "system-sha")
        let assets = [systemAsset]
        let fingerprint = try XCTUnwrap(InitialTranscriptionOperationFingerprint.compute(
            meetingID: fixture.meeting.id,
            transcriptRevision: fixture.meeting.transcriptRevision,
            assets: assets))
        let job = fixture.job(kind: .transcription, fingerprint: fingerprint)

        // Gap [2..4) sits between "fast" and "api": splitting first prevents rewriting across lost audio.
        let report = try CaptureReport(channels: [CaptureChannelReport(
            channel: .system,
            acceptedFrames: 480_000,
            paddingFrames: 96_000,
            rejectedFrames: 0,
            writtenFrames: 480_000,
            sampleRate: 48_000,
            discontinuities: [
                CaptureDiscontinuity(startFrame: 96_000, frameCount: 96_000, reason: .routeChange)
            ])])
        var meetingWithGap = fixture.meeting
        meetingWithGap.captureReport = report
        let detailWithGap = MeetingDetail(
            meeting: meetingWithGap, speakers: [], segments: [], summaries: [])

        let words = [
            TimedWord(text: "we", startTime: 0.0, endTime: 0.5),
            TimedWord(text: "fast", startTime: 1.0, endTime: 1.8),
            TimedWord(text: "api", startTime: 4.2, endTime: 5.0),
            TimedWord(text: "works", startTime: 5.0, endTime: 5.8)
        ]
        let segment = TranscriptSegment(
            meetingID: fixture.meeting.id,
            channel: .system,
            text: TimedWord.joinedText(words),
            language: "en",
            startTime: 0.0,
            endTime: 6.0,
            confidence: 0.95,
            isFinal: true,
            words: words)
        let store = WorkflowStoreFake(
            jobs: [job],
            details: [fixture.meeting.id: detailWithGap],
            assets: [fixture.meeting.id: assets])
        let capabilities = WorkflowCapabilitiesFake(
            transcriptions: [.system: fixture.transcription([segment])],
            glossary: glossary,
            lexicon: lexicon)
        let workflow = ProcessPostCaptureJobs(
            store: store,
            capabilities: capabilities,
            heartbeatInterval: .seconds(3_600),
            now: { processPostCaptureNow })

        _ = await workflow.execute(.init(owner: "test-owner") { _ in })
        let storedPublication = await store.transcriptionPublication()
        let publication = try XCTUnwrap(storedPublication)
        XCTAssertEqual(publication.artifact.segments.map(\.text), ["we fast", "api works"])
        XCTAssertNil(publication.artifact.segments[0].rawText)
        XCTAssertNil(publication.artifact.segments[1].rawText)
    }

    func testSpeakerEchoLeavesMeAndRecoversWhatTheSystemTranscriptMissed() async throws {
        let fixture = Fixture(now: now)
        let assets = [
            fixture.asset(channel: .system, sha256: "system-sha"),
            fixture.asset(channel: .microphone, sha256: "microphone-sha")
        ]
        let fingerprint = try XCTUnwrap(InitialTranscriptionOperationFingerprint.compute(
            meetingID: fixture.meeting.id,
            transcriptRevision: fixture.meeting.transcriptRevision,
            assets: assets))
        let remote = fixture.segment(
            channel: .system, text: "Wir haben keine Site-ID", language: "de", start: 4)
        let duplicatedEcho = fixture.segment(
            channel: .microphone, text: "We don't have a site ID", language: "en", start: 4)
        let missedRemote = fixture.segment(
            channel: .microphone, text: "I can create it for staging", language: "en", start: 4.5)
        let mine = fixture.segment(
            channel: .microphone, text: "Let me know in the chat", language: "en", start: 12)
        // Echo explains every frame before 10 s; after it, the microphone is near end.
        let frames = 1_000
        let profile = MicrophoneEchoProfile(
            frameDuration: 0.016,
            microphoneEnergy: Array(repeating: 1, count: frames),
            nearEndEnergy: (0..<frames).map { $0 < 625 ? 0.001 : 1 })
        let store = WorkflowStoreFake(
            jobs: [fixture.job(kind: .transcription, fingerprint: fingerprint)],
            details: [fixture.meeting.id: fixture.detail()],
            assets: [fixture.meeting.id: assets])
        let capabilities = WorkflowCapabilitiesFake(
            transcriptions: [
                .system: fixture.transcription([remote]),
                .microphone: fixture.transcription([duplicatedEcho, missedRemote, mine])
            ],
            echoProfile: profile)
        let workflow = ProcessPostCaptureJobs(
            store: store,
            capabilities: capabilities,
            heartbeatInterval: .seconds(3_600),
            now: { processPostCaptureNow })

        _ = await workflow.execute(.init(owner: "test-owner") { _ in })

        let storedPublication = await store.transcriptionPublication()
        let segments = try XCTUnwrap(storedPublication).artifact.segments
        XCTAssertEqual(segments.map(\.text), [
            "Wir haben keine Site-ID", "I can create it for staging", "Let me know in the chat"
        ])
        XCTAssertEqual(segments.map(\.channel), [.system, .system, .microphone])
    }

    func testDiarizationUsesTheSameVoiceprintAsItsInputFingerprint() async throws {
        let fixture = Fixture(now: now)
        let systemAsset = fixture.asset(channel: .system, sha256: "system-sha")
        let segment = fixture.segment(
            channel: .system,
            text: "Conserva la identidad exacta.",
            language: "es",
            start: 0)
        let voiceprint = Voiceprint(
            embedding: [0.25, 0.5, 0.75],
            createdAt: now.addingTimeInterval(-300))
        let fingerprint = try XCTUnwrap(DiarizationOperationFingerprint.compute(
            meetingID: fixture.meeting.id,
            transcriptRevision: fixture.meeting.transcriptRevision,
            segments: [segment],
            systemAsset: systemAsset,
            voiceprint: voiceprint))
        let job = fixture.job(kind: .diarization, fingerprint: fingerprint)
        let store = WorkflowStoreFake(
            jobs: [job],
            details: [fixture.meeting.id: fixture.detail(segments: [segment])],
            assets: [fixture.meeting.id: [systemAsset]])
        let capabilities = WorkflowCapabilitiesFake(voiceprint: voiceprint)
        let workflow = ProcessPostCaptureJobs(
            store: store,
            capabilities: capabilities,
            heartbeatInterval: .seconds(3_600),
            now: { processPostCaptureNow })

        let result = await workflow.execute(.init(owner: "test-owner"))

        XCTAssertEqual(result.processedJobCount, 1)
        XCTAssertTrue(result.issues.isEmpty)
        let receivedVoiceprints = await capabilities.diarizationVoiceprints()
        let received = try XCTUnwrap(receivedVoiceprints.first ?? nil)
        XCTAssertEqual(received.embedding, voiceprint.embedding)
        XCTAssertEqual(received.createdAt, voiceprint.createdAt)
    }

    func testRealStoreDrainsDiarizationThenSummaryWithOneAtomicProvenanceChain() async throws {
        let fixture = Fixture(now: now)
        let store = try MeetingStore.inMemory()
        let speaker = Speaker(meetingID: fixture.meeting.id, label: "S1")
        let segment = fixture.segment(
            speakerID: speaker.id,
            channel: .system,
            text: "Conserva el idioma hablado.",
            language: "es",
            start: 0)
        try await store.save(fixture.meeting)
        try await store.save([speaker])
        try await store.save([segment])
        let request = try StopRecordingJobFactory.initialDiarizationRequest(
            meeting: fixture.meeting,
            segments: [segment],
            assets: [],
            voiceprint: nil)
        _ = try await store.enqueueProcessingJobs(
            for: fixture.meeting.id,
            requests: [request],
            at: now)
        let provider = RecordingSummaryProvider(providerID: "durable-test")
        let capabilities = WorkflowCapabilitiesFake(
            provider: PostCaptureSummaryProviderSelection(
                provider: provider,
                providerID: "durable-test",
                modelID: "test-model",
                modelRevision: "test-revision"),
            preferences: PostCaptureSummaryPreferences(
                outputLanguage: "es",
                vocabulary: ["Portavoz"]))
        let workflow = ProcessPostCaptureJobs(
            store: store,
            capabilities: capabilities,
            heartbeatInterval: .seconds(3_600),
            now: { processPostCaptureNow })

        let result = await workflow.execute(.init(owner: "real-store-owner"))

        XCTAssertEqual(result.processedJobCount, 2)
        XCTAssertTrue(result.issues.isEmpty)
        let jobs = try await store.processingJobs(for: fixture.meeting.id)
        XCTAssertEqual(jobs.map(\.kind), [.diarization, .summary])
        XCTAssertEqual(jobs.map(\.state), [.succeeded, .succeeded])
        let storedSummary = try await store.summary(fixture.meeting.id)
        let summary = try XCTUnwrap(storedSummary)
        XCTAssertEqual(summary.draft.language, "es")
        XCTAssertEqual(summary.draft.markdown, "Summary in es")
        let runs = try await store.generationRuns(for: fixture.meeting.id)
        XCTAssertEqual(runs.count, 1)
        XCTAssertEqual(runs.first?.providerID, "durable-test")
        XCTAssertEqual(runs.first?.outcome, .succeeded)
        XCTAssertTrue(runs.first?.configJSON.contains("\"workflow\":\"post-capture\"") == true)
        let providerRequests = await provider.requests()
        XCTAssertEqual(providerRequests.count, 1)
        XCTAssertEqual(providerRequests.first?.targetLanguage, "es")
        XCTAssertEqual(providerRequests.first?.glossary, ["Portavoz"])
        XCTAssertEqual(providerRequests.first?.segments.map(\.language), ["es"])
        let actionIDs = await capabilities.actionMeetingIDs()
        let releaseCount = await capabilities.releaseCount()
        XCTAssertEqual(actionIDs, [fixture.meeting.id])
        XCTAssertEqual(releaseCount, 1)
    }

    func testRealStorePersistsWordTimingsFromTranscriptionToWordTimedDiarization() async throws {
        let fixture = Fixture(now: now)
        let store = try MeetingStore.inMemory()
        var meeting = fixture.meeting
        let directory = "Audio/\(meeting.id.rawValue.uuidString)"
        meeting.audioDirectory = directory
        meeting.endedAt = nil
        meeting.lifecycleState = .recording
        let pending = AudioAsset.pendingCapture(
            meetingID: meeting.id, channel: .system,
            relativePath: AudioCapturePath.stagingRelativePath(directory: directory, channel: .system),
            at: meeting.startedAt)
        try await store.beginRecording(meeting, assets: [pending])

        meeting.endedAt = fixture.meeting.endedAt
        meeting.lifecycleState = .captured
        var systemAsset = pending
        systemAsset.relativePath = AudioCapturePath.publishedRelativePath(
            directory: directory, channel: .system)
        systemAsset.container = "caf"
        systemAsset.codec = "pcm-s16le"
        systemAsset.sampleRate = 16_000
        systemAsset.channelCount = 1
        systemAsset.durationSeconds = 30
        systemAsset.byteCount = 960_000
        systemAsset.sha256 = String(repeating: "a", count: 64)
        systemAsset.healthStatus = .healthy
        systemAsset.peakDBFS = -6
        systemAsset.rmsDBFS = -18

        let transcriptionFingerprint = try XCTUnwrap(InitialTranscriptionOperationFingerprint.compute(
            meetingID: meeting.id,
            transcriptRevision: meeting.transcriptRevision,
            assets: [systemAsset]))
        let transcriptionRequest = ProcessingJobRequest(
            kind: .transcription,
            inputFingerprint: transcriptionFingerprint,
            priority: 30)
        try await store.installCapturedSnapshot(
            CapturedMeetingSnapshot(
                meeting: meeting, assets: [systemAsset], speakers: [], segments: [],
                contextItems: [], companionCards: []),
            enqueue: [transcriptionRequest],
            at: now)

        // 5 fast words in [0.2..2.2] (S1) + 1 slow word in [8.0..9.5] (S2).
        // Proportional split across [0..5] / [5..10] would yield 3/3; persisted
        // v74 segmentWords must hydrate in Job 2 and split 5/1.
        let words = [
            TimedWord(text: "we", startTime: 0.2, endTime: 0.5),
            TimedWord(text: "can", startTime: 0.55, endTime: 0.8),
            TimedWord(text: "ship", startTime: 0.85, endTime: 1.2),
            TimedWord(text: "this", startTime: 1.25, endTime: 1.6),
            TimedWord(text: "today", startTime: 1.65, endTime: 2.2),
            TimedWord(text: "agreed", startTime: 8.0, endTime: 9.5),
        ]
        let rawSegment = TranscriptSegment(
            meetingID: meeting.id,
            channel: .system,
            text: TimedWord.joinedText(words),
            language: "en",
            startTime: 0,
            endTime: 10,
            confidence: 0.95,
            isFinal: true,
            words: words)
        let turns = [
            SpeakerTurn(voiceLabel: "S1", startTime: 0, endTime: 5),
            SpeakerTurn(voiceLabel: "S2", startTime: 5, endTime: 10),
        ]
        let diagnostics = RecordingTranscriptDiagnostics()
        let capabilities = WorkflowCapabilitiesFake(
            transcriptions: [.system: fixture.transcription([rawSegment])],
            turns: turns)
        let workflow = ProcessPostCaptureJobs(
            store: store,
            capabilities: capabilities,
            heartbeatInterval: .seconds(3_600),
            now: { processPostCaptureNow },
            diagnostics: diagnostics)

        let result = await workflow.execute(.init(owner: "word-timed-roundtrip"))

        XCTAssertEqual(result.processedJobCount, 2)
        XCTAssertTrue(result.issues.isEmpty)

        // Plain detail() stays unhydrated; segments reflect exact 5/1 word-timed attribution.
        let rawDetail = try await store.detail(meeting.id)
        let detail = try XCTUnwrap(rawDetail)
        XCTAssertEqual(detail.segments.map(\.text), ["we can ship this today", "agreed"])
        XCTAssertTrue(detail.segments.allSatisfy { $0.words == nil })

        // Post-capture detail hydrates the split pieces' persisted words too.
        let rawHydrated = try await store.postCaptureDetail(meeting.id)
        let hydrated = try XCTUnwrap(rawHydrated)
        XCTAssertEqual(hydrated.segments[0].words, Array(words.prefix(5)))
        XCTAssertEqual(hydrated.segments[1].words, Array(words.suffix(1)))

        let attributionEvents = diagnostics.attributionEvents()
        XCTAssertEqual(attributionEvents.count, 1)
        XCTAssertEqual(attributionEvents[0].workflow, .postCapture)
        XCTAssertEqual(attributionEvents[0].metrics.multiTurnSegmentCount, 1)
        XCTAssertEqual(attributionEvents[0].metrics.wordTimedCount, 1)
    }

    func testNamesLandBeforeTheSummaryIsBuiltAndTheSummarySeesThem() async throws {
        let fixture = Fixture(now: now)
        let store = try await realStoreAwaitingDiarization(fixture)
        let provider = RecordingSummaryProvider(providerID: "durable-test")
        let capabilities = WorkflowCapabilitiesFake(
            provider: PostCaptureSummaryProviderSelection(
                provider: provider,
                providerID: "durable-test",
                modelID: "test-model",
                modelRevision: nil),
            turns: [SpeakerTurn(voiceLabel: "S1", startTime: 0, endTime: 1)])
        let naming = NamingBeforeSummaryFake(store: store, capabilities: capabilities, name: "Ana")
        let workflow = ProcessPostCaptureJobs(
            store: store,
            capabilities: capabilities,
            naming: naming,
            heartbeatInterval: .seconds(3_600),
            now: { processPostCaptureNow })

        let result = await workflow.execute(.init(owner: "real-store-owner"))

        XCTAssertTrue(result.issues.isEmpty)
        let observed = await naming.observations()
        XCTAssertEqual(observed.map(\.hadSummary), [false], "naming runs once, before any summary exists")
        let requests = await provider.requests()
        XCTAssertEqual(requests.count, 1)
        XCTAssertEqual(
            requests.first?.speakers.filter { !$0.isMe }.compactMap(\.displayName), ["Ana"],
            "the summary request is built from the named cast")
        // The rename supersedes the predicted summary; the lane re-admits it against the named cast.
        let jobs = try await store.processingJobs(for: fixture.meeting.id)
        XCTAssertEqual(jobs.map(\.kind), [.diarization, .summary, .summary])
        XCTAssertEqual(jobs.map(\.state), [.succeeded, .cancelled, .succeeded])
        let actions = await capabilities.actionMeetingIDs()
        XCTAssertEqual(actions, [fixture.meeting.id])
    }

    func testARenameWhileTheSummaryRunsReplacesItWithTheCurrentCast() async throws {
        let fixture = Fixture(now: now)
        let store = try await realStoreAwaitingDiarization(fixture)
        // The user undoes the name while the named summary is being written.
        let provider = RecordingSummaryProvider(providerID: "durable-test") { request in
            for var speaker in request.speakers where speaker.displayName != nil {
                speaker.displayName = nil
                try await store.save([speaker])
            }
        }
        let capabilities = WorkflowCapabilitiesFake(
            provider: PostCaptureSummaryProviderSelection(
                provider: provider, providerID: "durable-test", modelID: "test-model", modelRevision: nil),
            turns: [SpeakerTurn(voiceLabel: "S1", startTime: 0, endTime: 1)])
        let workflow = ProcessPostCaptureJobs(
            store: store,
            capabilities: capabilities,
            naming: NamingBeforeSummaryFake(store: store, capabilities: capabilities, name: "Ana"),
            heartbeatInterval: .seconds(3_600),
            now: { processPostCaptureNow })

        let result = await workflow.execute(.init(owner: "real-store-owner"))

        XCTAssertTrue(result.issues.isEmpty)
        let requests = await provider.requests()
        XCTAssertEqual(requests.map { $0.speakers.compactMap(\.displayName) }, [["Ana"], []])
        // The label-cast job cancelled before naming runs again instead of being lost.
        let jobs = try await store.processingJobs(for: fixture.meeting.id)
        XCTAssertEqual(jobs.map(\.state), [.succeeded, .succeeded, .cancelled])
        let storedSummary = try await store.summary(fixture.meeting.id)
        XCTAssertEqual(storedSummary?.draft.fingerprint, requests.last.map {
            SummaryFingerprint.compute(request: $0, providerID: "durable-test")
        })
    }

    func testARequeuedSummaryRunsAgainForACastAnEarlierJobSaw() async throws {
        let fixture = Fixture(now: now)
        let store = try await realStoreAwaitingDiarization(fixture)
        let provider = RecordingSummaryProvider(providerID: "durable-test")
        let capabilities = WorkflowCapabilitiesFake(
            provider: PostCaptureSummaryProviderSelection(
                provider: provider, providerID: "durable-test", modelID: "test-model", modelRevision: nil),
            turns: [SpeakerTurn(voiceLabel: "S1", startTime: 0, endTime: 1)])
        let workflow = ProcessPostCaptureJobs(
            store: store,
            capabilities: capabilities,
            naming: NamingBeforeSummaryFake(store: store, capabilities: capabilities, name: "Ana"),
            heartbeatInterval: .seconds(3_600),
            now: { processPostCaptureNow })
        _ = await workflow.execute(.init(owner: "real-store-owner"))
        // Undo returns the cast to the labels the cancelled first summary job saw.
        let detail = try await store.postCaptureDetail(fixture.meeting.id)
        for var speaker in detail?.speakers ?? [] where speaker.displayName != nil {
            speaker.displayName = nil
            try await store.save([speaker])
        }

        let queued = try await workflow.requeueSummary(for: fixture.meeting.id)
        _ = await workflow.execute(.init(owner: "real-store-owner"))

        XCTAssertTrue(queued)
        let requests = await provider.requests()
        XCTAssertEqual(requests.map { $0.speakers.compactMap(\.displayName) }, [["Ana"], []])
        let jobs = try await store.processingJobs(for: fixture.meeting.id)
        XCTAssertEqual(jobs.map(\.state), [.succeeded, .succeeded, .succeeded])
    }

    func testARequeuedSummaryKeepsTheStructureLanguageAndDetailTheUserChose() async throws {
        let fixture = Fixture(now: now)
        let store = try await realStoreAwaitingDiarization(fixture)
        let provider = RecordingSummaryProvider(providerID: "durable-test")
        let capabilities = WorkflowCapabilitiesFake(
            provider: PostCaptureSummaryProviderSelection(
                provider: provider, providerID: "durable-test", modelID: "test-model", modelRevision: nil),
            turns: [SpeakerTurn(voiceLabel: "S1", startTime: 0, endTime: 1)])
        let workflow = ProcessPostCaptureJobs(
            store: store, capabilities: capabilities, heartbeatInterval: .seconds(3_600),
            now: { processPostCaptureNow })
        _ = await workflow.execute(.init(owner: "real-store-owner"))
        // The user then regenerated it as a detailed 1:1 in Spanish.
        let stored = try await store.postCaptureDetail(fixture.meeting.id)
        let revision = try XCTUnwrap(stored).meeting.transcriptRevision
        let config = #"{"detail":"detailed","sourceCorrectionRevision":"accepted","sourceTranscriptRevision":"#
            + "\(revision)" + #","workflow":"manual-regeneration"}"#
        let chosen = SummaryDraft(
            meetingID: fixture.meeting.id, recipeID: Recipe.oneOnOne.id, language: "es",
            markdown: "Resumen 1:1", actionItems: [])
        _ = try await store.saveSummary(chosen, generationRun: GenerationRun(
            meetingID: fixture.meeting.id, kind: .summary, providerID: "durable-test", modelID: "test-model",
            inputFingerprint: "manual", configJSON: config,
            outputLanguage: "es", startedAt: now, finishedAt: now, outcome: .succeeded))

        let queued = try await workflow.requeueSummary(for: fixture.meeting.id)
        _ = await workflow.execute(.init(owner: "real-store-owner"))

        XCTAssertTrue(queued)
        let requests = await provider.requests()
        let rewritten = try XCTUnwrap(requests.last)
        XCTAssertEqual(rewritten.recipe.id, Recipe.oneOnOne.id)
        XCTAssertEqual(rewritten.targetLanguage, "es")
        XCTAssertEqual(rewritten.detail, .detailed)
    }

    func testAQuitBeforeNamingFinishedIsResumedBeforeTheSummary() async throws {
        let fixture = Fixture(now: now)
        let store = try await realStoreAwaitingDiarization(fixture)
        let turns = [SpeakerTurn(voiceLabel: "S1", startTime: 0, endTime: 1)]
        // The app quits after diarization publishes, before naming or the summary ran.
        let quitting = WorkflowCapabilitiesFake(
            provider: PostCaptureSummaryProviderSelection(
                provider: CancelledSummaryProvider(), providerID: "durable-test",
                modelID: "test-model", modelRevision: nil),
            turns: turns)
        _ = await ProcessPostCaptureJobs(
            store: store, capabilities: quitting, heartbeatInterval: .seconds(3_600),
            now: { processPostCaptureNow }
        ).execute(.init(owner: "first-launch"))
        let provider = RecordingSummaryProvider(providerID: "durable-test")
        let relaunched = WorkflowCapabilitiesFake(
            provider: PostCaptureSummaryProviderSelection(
                provider: provider, providerID: "durable-test", modelID: "test-model", modelRevision: nil),
            turns: turns)
        let naming = NameSpeakersBeforeSummary(
            library: .local(store: store), voices: nil,
            candidates: OneOnOneCalendarFake(), proposer: nil, proposals: store,
            ownerName: { nil }, now: { processPostCaptureNow })

        let result = await ProcessPostCaptureJobs(
            store: store, capabilities: relaunched, naming: naming,
            heartbeatInterval: .seconds(3_600), now: { processPostCaptureNow }
        ).execute(.init(owner: "second-launch"))

        XCTAssertTrue(result.issues.isEmpty)
        let requests = await provider.requests()
        XCTAssertEqual(requests.last?.speakers.compactMap(\.displayName), ["Ana"])
        let owed = try await store.pendingSpeakerNamingRevision(for: fixture.meeting.id)
        XCTAssertNil(owed, "the resumed pass settles what diarization owed")
    }

    func testWithoutASummaryNamingStillRunsBeforeThePostMeetingAction() async throws {
        let fixture = Fixture(now: now)
        let store = try await realStoreAwaitingDiarization(fixture)
        let capabilities = WorkflowCapabilitiesFake(turns: [SpeakerTurn(voiceLabel: "S1", startTime: 0, endTime: 1)])
        let naming = NamingBeforeSummaryFake(store: store, capabilities: capabilities, name: "Ana")
        let workflow = ProcessPostCaptureJobs(
            store: store,
            capabilities: capabilities,
            naming: naming,
            heartbeatInterval: .seconds(3_600),
            now: { processPostCaptureNow })

        let result = await workflow.execute(.init(owner: "real-store-owner"))

        XCTAssertEqual(result.processedJobCount, 1)
        let observed = await naming.observations()
        XCTAssertEqual(observed.map(\.actionsBefore), [0], "the post-meeting action sees the names")
        let actions = await capabilities.actionMeetingIDs()
        XCTAssertEqual(actions, [fixture.meeting.id])
    }

    func testPostCaptureNamingKeepsTheGenericSummaryReplacementAndRunsPostMeetingActionOnce() async throws {
        let fixture = Fixture(now: now)
        let store = try await realStoreAwaitingDiarization(fixture)
        let provider = RecordingSummaryProvider(providerID: "durable-test")
        let capabilities = WorkflowCapabilitiesFake(
            provider: PostCaptureSummaryProviderSelection(
                provider: provider, providerID: "durable-test", modelID: "test-model", modelRevision: nil),
            turns: [SpeakerTurn(voiceLabel: "S1", startTime: 0, endTime: 1)])
        let workflow = ProcessPostCaptureJobs(
            store: store,
            capabilities: capabilities,
            naming: NamingBeforeSummaryFake(store: store, capabilities: capabilities, name: "Ana"),
            heartbeatInterval: .seconds(3_600),
            now: { processPostCaptureNow })

        _ = await workflow.execute(.init(owner: "real-store-owner"))
        let firstActions = await capabilities.actionMeetingIDs()
        XCTAssertEqual(firstActions, [fixture.meeting.id])

        // Undo-driven summary regeneration must not run the post-meeting action a second time.
        let detail = try await store.postCaptureDetail(fixture.meeting.id)
        for var speaker in detail?.speakers ?? [] where speaker.displayName != nil {
            speaker.displayName = nil
            try await store.save([speaker])
        }
        let requeued = try await workflow.requeueSummary(for: fixture.meeting.id)
        XCTAssertTrue(requeued)
        _ = await workflow.execute(.init(owner: "real-store-owner"))
        let secondActions = await capabilities.actionMeetingIDs()
        XCTAssertEqual(secondActions, [fixture.meeting.id], "secondary summary runs do not re-fire post-meeting actions")

        // Post-capture speaker naming must not consume the 1-slot non-name drift budget.
        let drifted = try await store.enqueueProcessingJobs(
            for: fixture.meeting.id,
            requests: [ProcessingJobRequest(kind: .summary, inputFingerprint: "summary:predicted-drift")],
            at: now.addingTimeInterval(20))
        let claimed = try await store.claimNextProcessingJob(
            kinds: [.summary], owner: "real-store-owner", leaseDuration: 30, at: now.addingTimeInterval(21))
        XCTAssertEqual(claimed?.id, drifted.first?.id)
        let cancellation = try await store.cancelProcessingJob(
            try XCTUnwrap(claimed).id,
            owner: "real-store-owner",
            reason: ProcessingJobFailure(code: "processing.input.superseded", message: "drifted"),
            enqueue: [ProcessingJobRequest(kind: .summary, inputFingerprint: "summary:durable-drift")],
            at: now.addingTimeInterval(22))
        XCTAssertEqual(cancellation.enqueuedJobs.map(\.inputFingerprint), ["summary:durable-drift"])
    }

    func testSilentExtraSpeakerRenameDoesNotRejectSummaryPublication() async throws {
        let fixture = Fixture(now: now)
        let store = try await realStoreAwaitingDiarization(fixture)
        let silentSpeaker = Speaker(meetingID: fixture.meeting.id, label: "S9")
        let provider = RecordingSummaryProvider(providerID: "durable-test") { _ in
            var renamed = silentSpeaker
            renamed.displayName = "Bystander"
            try await store.save([renamed])
        }
        let capabilities = WorkflowCapabilitiesFake(
            provider: PostCaptureSummaryProviderSelection(
                provider: provider, providerID: "durable-test", modelID: "test-model", modelRevision: nil),
            turns: [SpeakerTurn(voiceLabel: "S1", startTime: 0, endTime: 1)])
        let naming = NamingBeforeSummaryFake(store: store, capabilities: capabilities, name: "Ana")
        try await store.save([silentSpeaker])
        let workflow = ProcessPostCaptureJobs(
            store: store,
            capabilities: capabilities,
            naming: naming,
            heartbeatInterval: .seconds(3_600),
            now: { processPostCaptureNow })

        let result = await workflow.execute(.init(owner: "real-store-owner"))

        XCTAssertTrue(result.issues.isEmpty)
        // Note: diarization replaces cast, so test silent speaker inserted before summary claim:
        let silent = Speaker(meetingID: fixture.meeting.id, label: "S9")
        try await store.save([silent])
        let postDetail = try await store.postCaptureDetail(fixture.meeting.id)
        var namedS1 = try XCTUnwrap(postDetail?.speakers.first { !$0.isMe && $0.label == "S1" })
        namedS1.displayName = "Bruno"
        try await store.save([namedS1])
        let silentRaceProvider = RecordingSummaryProvider(providerID: "durable-test") { _ in
            var renamedSilent = silent
            renamedSilent.displayName = "Bystander"
            try await store.save([renamedSilent])
        }
        let secondWorkflow = ProcessPostCaptureJobs(
            store: store,
            capabilities: WorkflowCapabilitiesFake(
                provider: PostCaptureSummaryProviderSelection(
                    provider: silentRaceProvider, providerID: "durable-test",
                    modelID: "test-model", modelRevision: nil)),
            heartbeatInterval: .seconds(3_600),
            now: { processPostCaptureNow })
        _ = try await secondWorkflow.requeueSummary(for: fixture.meeting.id)
        _ = await secondWorkflow.execute(.init(owner: "real-store-owner"))
        let raceRequests = await silentRaceProvider.requests()
        XCTAssertEqual(raceRequests.count, 1, "renaming a speaker with no lexical segments must not discard the summary")
        let jobs = try await store.processingJobs(for: fixture.meeting.id)
        XCTAssertEqual(jobs.last?.state, .succeeded)
    }

    func testGovernorDeferredNamingSuspendsSummaryUntilCaptureEnds() async throws {
        let fixture = Fixture(now: now)
        let store = try await realStoreAwaitingDiarization(fixture)
        let capturing = LockedFlag(true)
        let provider = RecordingSummaryProvider(providerID: "durable-test")
        let capabilities = WorkflowCapabilitiesFake(
            provider: PostCaptureSummaryProviderSelection(
                provider: provider, providerID: "durable-test", modelID: "test-model", modelRevision: nil),
            turns: [SpeakerTurn(voiceLabel: "S1", startTime: 0, endTime: 1)])
        let clock = AskManualClock()
        let deferredVoices = HangingVoiceMatchesFake(clock: clock)
        let naming = NameSpeakersBeforeSummary(
            library: .local(store: store),
            voices: deferredVoices,
            candidates: EmptyNameCandidatesFake(),
            proposer: nil,
            proposals: store,
            ownerName: { nil },
            budget: .init(deterministic: .milliseconds(20), model: .milliseconds(20)),
            clock: clock.clock,
            now: { processPostCaptureNow },
            isDeferred: { _ in capturing.get() },
            onReport: { _ in })
        let workflow = ProcessPostCaptureJobs(
            store: store,
            capabilities: capabilities,
            naming: naming,
            heartbeatInterval: .seconds(3_600),
            now: { processPostCaptureNow })

        _ = await workflow.execute(.init(owner: "real-store-owner"))
        let duringCaptureSummary = try await store.summary(fixture.meeting.id)
        XCTAssertNil(duringCaptureSummary, "summary waits while post-capture naming is governor-deferred")

        capturing.set(false)
        await deferredVoices.allowImmediateMatch("Ana")
        _ = await workflow.execute(.init(owner: "real-store-owner"))

        let requests = await provider.requests()
        XCTAssertEqual(requests.last?.speakers.compactMap(\.displayName), ["Ana"])
        let owed = try await store.pendingSpeakerNamingRevision(for: fixture.meeting.id)
        XCTAssertNil(owed)
    }

    /// A captured meeting with one published system channel, so diarization
    /// produces a real unnamed remote voice before the summary is built.
    private func realStoreAwaitingDiarization(_ fixture: Fixture) async throws -> MeetingStore {
        let store = try MeetingStore.inMemory()
        var meeting = fixture.meeting
        let directory = "Audio/\(meeting.id.rawValue.uuidString)"
        meeting.audioDirectory = directory
        meeting.endedAt = nil
        meeting.lifecycleState = .recording
        let pending = AudioAsset.pendingCapture(
            meetingID: meeting.id, channel: .system,
            relativePath: AudioCapturePath.stagingRelativePath(directory: directory, channel: .system),
            at: meeting.startedAt)
        try await store.beginRecording(meeting, assets: [pending])

        meeting.endedAt = fixture.meeting.endedAt
        meeting.lifecycleState = .captured
        var asset = pending
        asset.relativePath = AudioCapturePath.publishedRelativePath(directory: directory, channel: .system)
        asset.container = "caf"
        asset.codec = "pcm-s16le"
        asset.sampleRate = 16_000
        asset.channelCount = 1
        asset.durationSeconds = 30
        asset.byteCount = 960_000
        asset.sha256 = String(repeating: "a", count: 64)
        asset.healthStatus = .healthy
        asset.peakDBFS = -6
        asset.rmsDBFS = -18
        let segment = fixture.segment(channel: .system, text: "Conserva el idioma hablado.", language: "es", start: 0)
        let request = try StopRecordingJobFactory.initialDiarizationRequest(
            meeting: meeting, segments: [segment], assets: [asset], voiceprint: nil)
        try await store.installCapturedSnapshot(
            CapturedMeetingSnapshot(meeting: meeting, assets: [asset], speakers: [], segments: [segment],
                                    contextItems: [], companionCards: []),
            enqueue: [request],
            at: now)
        return store
    }

    func testUnavailableSummaryRetriesAfterFiveSecondsWithoutInventingProvenance() async throws {
        let fixture = Fixture(now: now)
        let segment = fixture.segment(
            channel: .system, text: "Ready", language: "en", start: 0)
        let job = fixture.job(kind: .summary, fingerprint: "stale-unread", attempt: 1)
        let store = WorkflowStoreFake(
            jobs: [job],
            details: [fixture.meeting.id: fixture.detail(segments: [segment])])
        let capabilities = WorkflowCapabilitiesFake()
        let workflow = ProcessPostCaptureJobs(
            store: store,
            capabilities: capabilities,
            heartbeatInterval: .seconds(3_600),
            now: { processPostCaptureNow })

        let result = await workflow.execute(.init(owner: "test-owner"))

        XCTAssertEqual(result.processedJobCount, 1)
        XCTAssertTrue(result.durableStateChanged)
        let failures = await store.failureRecords()
        XCTAssertEqual(failures.count, 1)
        XCTAssertEqual(failures.first?.failure.code, "processing.summary.failed")
        XCTAssertEqual(failures.first?.retryAt, now.addingTimeInterval(5))
        let runs = await store.generationRuns()
        let actions = await capabilities.actionMeetingIDs()
        XCTAssertTrue(runs.isEmpty)
        XCTAssertTrue(actions.isEmpty)
    }

    func testExhaustedOptionalSummaryCancelsAndRunsPostMeetingAction() async throws {
        let fixture = Fixture(now: now)
        let segment = fixture.segment(
            channel: .system, text: "Ready", language: "en", start: 0)
        let job = fixture.job(
            kind: .summary,
            fingerprint: "provider-unavailable",
            attempt: 3,
            maxAttempts: 3)
        let store = WorkflowStoreFake(
            jobs: [job],
            details: [fixture.meeting.id: fixture.detail(segments: [segment])])
        let capabilities = WorkflowCapabilitiesFake()
        let workflow = ProcessPostCaptureJobs(
            store: store,
            capabilities: capabilities,
            heartbeatInterval: .seconds(3_600),
            now: { processPostCaptureNow })

        let result = await workflow.execute(.init(owner: "test-owner"))

        XCTAssertEqual(result.processedJobCount, 1)
        let cancellations = await store.cancellationRecords()
        XCTAssertEqual(cancellations.count, 1)
        XCTAssertEqual(cancellations.first?.reason.code, "processing.summary.unavailable")
        let actions = await capabilities.actionMeetingIDs()
        XCTAssertEqual(actions, [fixture.meeting.id])
    }

    func testSupersededSummaryReplacesTheAttemptWithTheDurableFingerprint() async throws {
        let fixture = Fixture(now: now)
        let segment = fixture.segment(
            channel: .system, text: "Current", language: "en", start: 0)
        let provider = RecordingSummaryProvider(providerID: "durable-test")
        let job = fixture.job(kind: .summary, fingerprint: "superseded-fingerprint")
        let store = WorkflowStoreFake(
            jobs: [job],
            details: [fixture.meeting.id: fixture.detail(segments: [segment])])
        let capabilities = WorkflowCapabilitiesFake(provider: PostCaptureSummaryProviderSelection(
            provider: provider,
            providerID: "durable-test",
            modelID: "test-model",
            modelRevision: nil))
        let workflow = ProcessPostCaptureJobs(
            store: store,
            capabilities: capabilities,
            heartbeatInterval: .seconds(3_600),
            now: { processPostCaptureNow })
        let durableFingerprint = SummaryOperationFingerprint.compute(
            request: SummaryRequest(
                meetingID: fixture.meeting.id,
                segments: [segment],
                speakers: [],
                recipe: .general,
                targetLanguage: "en"),
            providerID: "durable-test",
            transcriptRevision: fixture.meeting.transcriptRevision)

        _ = await workflow.execute(.init(owner: "test-owner"))

        let cancellations = await store.cancellationRecords()
        XCTAssertEqual(cancellations.first?.reason.code, "processing.input.superseded")
        // The stale attempt is replaced by one bound to what is durably true,
        // so a drifted prediction costs a retry, not the meeting's summary.
        XCTAssertEqual(cancellations.first?.replacements.map(\.kind), [.summary])
        XCTAssertEqual(
            cancellations.first?.replacements.map(\.inputFingerprint),
            [durableFingerprint])
        let providerRequests = await provider.requests()
        let runs = await store.generationRuns()
        let actions = await capabilities.actionMeetingIDs()
        XCTAssertTrue(providerRequests.isEmpty)
        XCTAssertTrue(runs.isEmpty)
        // The replacement still owes this meeting a summary; the completion
        // action belongs to the attempt that actually settles it.
        XCTAssertTrue(actions.isEmpty)
    }

    /// Enrolling a voiceprint between the enqueue and the run changes the
    /// diarization fingerprint. The stale attempt must be replaced by one bound
    /// to durable truth: cancelling it with no replacement leaves StorageKit
    /// with a job list that has no failure, which flips the meeting to `ready`
    /// without ever diarizing it.
    func testSupersededDiarizationReplacesTheAttemptWithTheDurableFingerprint() async throws {
        let fixture = Fixture(now: now)
        let systemAsset = fixture.asset(channel: .system, sha256: "system-sha")
        let segment = fixture.segment(
            channel: .system, text: "Habla el sistema.", language: "es", start: 0)
        let enrolled = Voiceprint(
            embedding: [0.1, 0.2, 0.3],
            createdAt: now.addingTimeInterval(-60))
        let job = fixture.job(kind: .diarization, fingerprint: "stale-diarization-fingerprint")
        let store = WorkflowStoreFake(
            jobs: [job],
            details: [fixture.meeting.id: fixture.detail(segments: [segment])],
            assets: [fixture.meeting.id: [systemAsset]])
        let capabilities = WorkflowCapabilitiesFake(voiceprint: enrolled)
        let workflow = ProcessPostCaptureJobs(
            store: store,
            capabilities: capabilities,
            heartbeatInterval: .seconds(3_600),
            now: { processPostCaptureNow })
        let durableFingerprint = try XCTUnwrap(DiarizationOperationFingerprint.compute(
            meetingID: fixture.meeting.id,
            transcriptRevision: fixture.meeting.transcriptRevision,
            segments: [segment],
            systemAsset: systemAsset,
            voiceprint: enrolled))

        _ = await workflow.execute(.init(owner: "test-owner"))

        let cancellations = await store.cancellationRecords()
        XCTAssertEqual(cancellations.first?.reason.code, "processing.input.superseded")
        XCTAssertEqual(cancellations.first?.replacements.map(\.kind), [.diarization])
        XCTAssertEqual(
            cancellations.first?.replacements.map(\.inputFingerprint),
            [durableFingerprint])
    }

    /// The same contract on the transcription lane. A recovery transcription
    /// whose assets changed must be re-admitted, not silently dropped: without
    /// a replacement the meeting reaches `ready` carrying only whatever
    /// provisional live captions it had.
    func testSupersededTranscriptionReplacesTheAttemptWithTheDurableFingerprint() async throws {
        let fixture = Fixture(now: now)
        let systemAsset = fixture.asset(channel: .system, sha256: "published-system-sha")
        let job = fixture.job(
            kind: .transcription,
            fingerprint: "stale-transcription-fingerprint")
        let store = WorkflowStoreFake(
            jobs: [job],
            details: [fixture.meeting.id: fixture.detail(segments: [])],
            assets: [fixture.meeting.id: [systemAsset]])
        let workflow = ProcessPostCaptureJobs(
            store: store,
            capabilities: WorkflowCapabilitiesFake(),
            heartbeatInterval: .seconds(3_600),
            now: { processPostCaptureNow })
        let durableFingerprint = try XCTUnwrap(
            InitialTranscriptionOperationFingerprint.compute(
                meetingID: fixture.meeting.id,
                transcriptRevision: fixture.meeting.transcriptRevision,
                assets: [systemAsset]))

        _ = await workflow.execute(.init(owner: "test-owner"))

        let cancellations = await store.cancellationRecords()
        XCTAssertEqual(cancellations.first?.reason.code, "processing.input.superseded")
        XCTAssertEqual(cancellations.first?.replacements.map(\.kind), [.transcription])
        XCTAssertEqual(
            cancellations.first?.replacements.map(\.inputFingerprint),
            [durableFingerprint])
    }

    func testATranscriptionWithoutSpeechIsNotReportedAsBroken() async throws {
        let fixture = Fixture(now: now)
        let systemAsset = fixture.asset(channel: .system, sha256: "published-system-sha")
        let fingerprint = try XCTUnwrap(InitialTranscriptionOperationFingerprint.compute(
            meetingID: fixture.meeting.id,
            transcriptRevision: fixture.meeting.transcriptRevision,
            assets: [systemAsset]))
        let empty = FileTranscription(text: "", segments: [], audioDuration: 60, processingTime: 1)
        for (transcriptions, code) in [
            ([AudioChannel.system: empty], ProcessingJobFailure.transcriptionFoundNoSpeechCode),
            ([:], "processing.transcription.failed")
        ] {
            let store = WorkflowStoreFake(
                jobs: [fixture.job(kind: .transcription, fingerprint: fingerprint)],
                details: [fixture.meeting.id: fixture.detail(segments: [])],
                assets: [fixture.meeting.id: [systemAsset]])
            _ = await ProcessPostCaptureJobs(
                store: store,
                capabilities: WorkflowCapabilitiesFake(transcriptions: transcriptions),
                heartbeatInterval: .seconds(3_600),
                now: { processPostCaptureNow }).execute(.init(owner: "test-owner"))
            let failures = await store.failureRecords()
            XCTAssertEqual(failures.map(\.failure.code), [code])
        }
    }

    func testSummaryPublicationLeaseLossRecordsCancelledAttemptWithoutFalseStateChange() async throws {
        let fixture = Fixture(now: now)
        let segment = fixture.segment(
            channel: .system, text: "Current", language: "en", start: 0)
        let provider = RecordingSummaryProvider(providerID: "durable-test")
        let summaryRequest = SummaryRequest(
            meetingID: fixture.meeting.id,
            segments: [segment],
            speakers: [],
            recipe: .general,
            targetLanguage: "en")
        let fingerprint = SummaryOperationFingerprint.compute(
            request: summaryRequest,
            providerID: "durable-test",
            transcriptRevision: fixture.meeting.transcriptRevision)
        let job = fixture.job(kind: .summary, fingerprint: fingerprint)
        let store = WorkflowStoreFake(
            jobs: [job],
            details: [fixture.meeting.id: fixture.detail(segments: [segment])],
            summaryPublicationError: .leaseLost(job.id))
        let capabilities = WorkflowCapabilitiesFake(provider: PostCaptureSummaryProviderSelection(
            provider: provider,
            providerID: "durable-test",
            modelID: "test-model",
            modelRevision: nil))
        let workflow = ProcessPostCaptureJobs(
            store: store,
            capabilities: capabilities,
            heartbeatInterval: .seconds(3_600),
            now: { processPostCaptureNow })

        let result = await workflow.execute(.init(owner: "test-owner"))

        XCTAssertEqual(result.processedJobCount, 1)
        XCTAssertFalse(result.durableStateChanged)
        let runs = await store.generationRuns()
        XCTAssertEqual(runs.count, 1)
        XCTAssertEqual(runs.first?.outcome, .cancelled)
        let failures = await store.failureRecords()
        let cancellations = await store.cancellationRecords()
        let actions = await capabilities.actionMeetingIDs()
        XCTAssertTrue(failures.isEmpty)
        XCTAssertTrue(cancellations.isEmpty)
        XCTAssertTrue(actions.isEmpty)
    }

    func testSummaryGenerationFailureRecordsItsCategoryAndReportsIt() async throws {
        let (runs, reported, _) = await runFailingSummary(SummaryGenerationError.truncated)
        XCTAssertEqual(runs.map(\.outcome), [.failed])
        XCTAssertEqual(runs.first?.metricsJSON, #"{"failureCategory":"truncated"}"#)
        XCTAssertEqual(reported, [SummaryGenerationFailureEvent(
            providerID: ThrowingSummaryProvider.providerID,
            modelID: "throwing-model",
            detail: .standard,
            durationMilliseconds: 0,
            category: .truncated)])
    }

    func testCancelledCategoryRecordsACancelledRun() async throws {
        let (runs, reported, _) = await runFailingSummary(URLError(.cancelled))
        XCTAssertEqual(runs.map(\.outcome), [.cancelled])
        XCTAssertEqual(runs.first?.metricsJSON, #"{"failureCategory":"cancelled"}"#)
        XCTAssertEqual(reported.map(\.category), [.cancelled])
    }

    func testDeferredSummaryWaitsWithoutRecordingAFailure() async throws {
        for delay in [60, nil] as [TimeInterval?] {
            let (runs, reported, store) = await runFailingSummary(DeferredLoadError(postCaptureRetryDelay: delay))
            XCTAssertEqual(runs.map(\.outcome), [.cancelled])
            XCTAssertEqual(reported.map(\.category), [.resourcesUnavailable])
            let suspensions = await store.suspensionRecords()
            XCTAssertEqual(suspensions.count, delay == nil ? 1 : 0, "only a capture conflict keeps its attempt")
            let waiting = await store.remainingJobIDs()
            XCTAssertEqual(waiting.count, 1, "only work that needs the refused model waits")
            let retries = await store.failureRecords()
            XCTAssertEqual(retries.prefix(1).map(\.retryAt), delay.map { [processPostCaptureNow.addingTimeInterval($0)] } ?? [])
        }
    }

    func testATranslationRunsWhileARecordingHoldsTheSummaryBack() async throws {
        let fixture = Fixture(now: now)
        let store = try await realStoreAwaitingDiarization(fixture)
        let recording = LockedFlag(true)
        let workflow = ProcessPostCaptureJobs(
            store: store,
            capabilities: WorkflowCapabilitiesFake(
                provider: PostCaptureSummaryProviderSelection(
                    provider: PressuredSummaryProvider(
                        pressured: recording, provider: RecordingSummaryProvider(providerID: "durable-test"),
                        delay: nil),
                    providerID: "durable-test", modelID: "test-model", modelRevision: nil),
                turns: [SpeakerTurn(voiceLabel: "S1", startTime: 0, endTime: 1)]),
            translation: TranscriptTranslationWorker(store: store, translator: PrefixTranslator()),
            heartbeatInterval: .seconds(3_600),
            now: { processPostCaptureNow })
        func summary() async throws -> ProcessingJob? {
            try await store.processingJobs(for: fixture.meeting.id).last { $0.kind == .summary }
        }
        _ = await workflow.execute(.init(owner: "real-store-owner"))
        let reading = try await store.transcriptTranslationReading(fixture.meeting.id)
        _ = try await RequestTranscriptTranslation(store: store)(XCTUnwrap(reading), into: "en", at: now)

        let result = await workflow.execute(.init(owner: "real-store-owner"))
        let translations = try await store.transcriptTranslations(for: fixture.meeting.id)
        XCTAssertEqual(translations.count, 1, "the recording refuses the summary's model, not the translation")
        XCTAssertNil(result.heldUntil, "the end of the recording wakes the summary")
        let held = try await summary()
        XCTAssertEqual(held?.state, .pending)
        XCTAssertEqual(held?.attempt, 0)

        recording.set(false)
        _ = await workflow.execute(.init(owner: "real-store-owner"))
        let done = try await summary()
        XCTAssertEqual(done?.state, .succeeded)
    }

    func testHostPressureBacksOffThenAsksForAttentionUntilARetry() async throws {
        for holdsNaming in [false, true] {
            let fixture = Fixture(now: now)
            let store = try await realStoreAwaitingDiarization(fixture)
            let pressured = LockedFlag(true)
            let provider = RecordingSummaryProvider(providerID: "durable-test")
            var actions = 0
            var heldUntil: Date?
            // A new workflow each time, as after a relaunch: only the store remembers.
            func run(after delay: TimeInterval) async throws -> ProcessingJob {
                let date = processPostCaptureNow.addingTimeInterval(delay)
                let capabilities = WorkflowCapabilitiesFake(
                        provider: PostCaptureSummaryProviderSelection(
                            provider: PressuredSummaryProvider(
                                pressured: holdsNaming ? LockedFlag(false) : pressured, provider: provider),
                            providerID: "durable-test", modelID: "test-model", modelRevision: nil),
                        turns: [SpeakerTurn(voiceLabel: "S1", startTime: 0, endTime: 1)])
                let workflow = ProcessPostCaptureJobs(
                    store: store,
                    capabilities: capabilities,
                    naming: holdsNaming ? PressuredNamingFake(pressured: pressured) : nil,
                    heartbeatInterval: .seconds(3_600),
                    now: { date })
                let result = await workflow.execute(.init(owner: "real-store-owner"))
                heldUntil = result.heldUntil
                actions += await capabilities.actionMeetingIDs().count
                let jobs = try await store.processingJobs(for: fixture.meeting.id)
                return try XCTUnwrap(jobs.last { $0.kind == .summary })
            }

            let first = try await run(after: 0)
            XCTAssertEqual(first.state, .pending)
            XCTAssertEqual(first.notBefore, now.addingTimeInterval(60))
            let early = try await run(after: 59)
            XCTAssertEqual(early.attempt, 1, "nothing runs before the wait ends")
            let second = try await run(after: 60)
            XCTAssertEqual(second.notBefore, now.addingTimeInterval(660), "the wait grows")
            XCTAssertEqual(heldUntil, now.addingTimeInterval(120), "other summaries wait for one minute only")
            XCTAssertEqual(actions, 0, "the action waits while a retry is due")
            let last = try await run(after: 660)
            XCTAssertEqual(last.state, .failed)
            XCTAssertEqual(actions, 1, "giving up still runs the user's Shortcut")
            let held = try await store.detail(fixture.meeting.id)?.meeting
            XCTAssertEqual(held?.lifecycleState, .needsAttention)
            XCTAssertEqual(held?.lastProcessingError, "processing.host.pressure")
            let refused = await provider.requests()
            XCTAssertTrue(refused.isEmpty)

            let retried = try await store.retryFailedProcessingJobs(
                for: fixture.meeting.id, at: now.addingTimeInterval(700))
            XCTAssertEqual(retried.map(\.attempt), [0])
            pressured.set(false)
            let done = try await run(after: 700)
            XCTAssertEqual(done.state, .succeeded)
            XCTAssertEqual(actions, 1, "the Shortcut already ran for this meeting")
            let ready = try await store.detail(fixture.meeting.id)?.meeting
            XCTAssertEqual(ready?.lifecycleState, .ready)
        }
    }

    private func runFailingSummary(
        _ error: any Error & Sendable
    ) async -> ([GenerationRun], [SummaryGenerationFailureEvent], WorkflowStoreFake) {
        let fixture = Fixture(now: now)
        let segment = fixture.segment(
            channel: .system, text: "Current", language: "en", start: 0)
        let summaryRequest = SummaryRequest(
            meetingID: fixture.meeting.id,
            segments: [segment],
            speakers: [],
            recipe: .general,
            targetLanguage: "en")
        let fingerprint = SummaryOperationFingerprint.compute(
            request: summaryRequest,
            providerID: ThrowingSummaryProvider.providerID,
            transcriptRevision: fixture.meeting.transcriptRevision)
        let job = fixture.job(kind: .summary, fingerprint: fingerprint)
        let store = WorkflowStoreFake(
            jobs: [
                job, fixture.job(kind: .summary, fingerprint: "next"),
                fixture.job(kind: .diarization, fingerprint: "unrelated")
            ],
            details: [fixture.meeting.id: fixture.detail(segments: [segment])])
        let capabilities = WorkflowCapabilitiesFake(provider: PostCaptureSummaryProviderSelection(
            provider: ThrowingSummaryProvider(error: error),
            providerID: ThrowingSummaryProvider.providerID,
            modelID: "throwing-model",
            modelRevision: nil))
        let reported = OSAllocatedUnfairLock<[SummaryGenerationFailureEvent]>(initialState: [])
        let workflow = ProcessPostCaptureJobs(
            store: store,
            capabilities: capabilities,
            heartbeatInterval: .seconds(3_600),
            now: { processPostCaptureNow },
            onSummaryFailure: { event in reported.withLock { $0.append(event) } })

        _ = await workflow.execute(.init(owner: "test-owner"))

        return (await store.generationRuns(), reported.withLock { $0 }, store)
    }

    func testCancellationSuspendsOwnedJobInsteadOfWaitingForLeaseExpiry() async throws {
        let fixture = Fixture(now: now)
        let segment = fixture.segment(
            channel: .system, text: "Current", language: "en", start: 0)
        let provider = CancelledSummaryProvider()
        let summaryRequest = SummaryRequest(
            meetingID: fixture.meeting.id,
            segments: [segment],
            speakers: [],
            recipe: .general,
            targetLanguage: "en")
        let fingerprint = SummaryOperationFingerprint.compute(
            request: summaryRequest,
            providerID: CancelledSummaryProvider.providerID,
            transcriptRevision: fixture.meeting.transcriptRevision)
        let job = fixture.job(kind: .summary, fingerprint: fingerprint)
        let untouchedJob = fixture.job(kind: .summary, fingerprint: fingerprint)
        let store = WorkflowStoreFake(
            jobs: [job, untouchedJob],
            details: [fixture.meeting.id: fixture.detail(segments: [segment])])
        let capabilities = WorkflowCapabilitiesFake(provider: PostCaptureSummaryProviderSelection(
            provider: provider,
            providerID: CancelledSummaryProvider.providerID,
            modelID: "cancel-test",
            modelRevision: nil))
        let events = EventRecorder()
        let workflow = ProcessPostCaptureJobs(
            store: store,
            capabilities: capabilities,
            heartbeatInterval: .seconds(3_600),
            now: { processPostCaptureNow })

        let result = await workflow.execute(.init(owner: "test-owner") { event in
            await events.record(event)
        })

        XCTAssertEqual(result.processedJobCount, 1)
        XCTAssertTrue(result.durableStateChanged)
        XCTAssertTrue(result.issues.isEmpty)
        let suspensions = await store.suspensionRecords()
        XCTAssertEqual(suspensions, [job.id])
        let remainingJobs = await store.remainingJobIDs()
        XCTAssertEqual(remainingJobs, [untouchedJob.id])
        let recordedEvents = await events.snapshot()
        XCTAssertEqual(recordedEvents, [
            .started(kind: .summary, attempt: 1),
            .finished(
                kind: .summary,
                attempt: 1,
                outcome: .suspended,
                durableStateChanged: true)
        ])
    }

    func testClaimAndFailurePreservationErrorsRemainTypedDiagnosticIssues() async throws {
        let fixture = Fixture(now: now)
        let claimStore = WorkflowStoreFake(claimError: .claimFailed)
        let capabilities = WorkflowCapabilitiesFake()
        let claimWorkflow = ProcessPostCaptureJobs(
            store: claimStore,
            capabilities: capabilities,
            now: { processPostCaptureNow })
        let claim = await claimWorkflow.execute(.init(owner: "test-owner"))
        XCTAssertEqual(claim.processedJobCount, 0)
        XCTAssertEqual(claim.issues.first?.stage, .claim)

        let job = fixture.job(kind: .summary, fingerprint: "unavailable")
        let segment = fixture.segment(
            channel: .system, text: "Current", language: "en", start: 0)
        let preservationStore = WorkflowStoreFake(
            jobs: [job],
            details: [fixture.meeting.id: fixture.detail(segments: [segment])],
            failurePreservationError: WorkflowFakeError.preservationFailed)
        let preservationWorkflow = ProcessPostCaptureJobs(
            store: preservationStore,
            capabilities: capabilities,
            heartbeatInterval: .seconds(3_600),
            now: { processPostCaptureNow })
        let preservation = await preservationWorkflow.execute(.init(owner: "test-owner"))
        XCTAssertEqual(
            preservation.issues.first?.stage,
            .failurePreservation(.summary))
        XCTAssertFalse(preservation.durableStateChanged)

        let purgedStore = WorkflowStoreFake(
            jobs: [job],
            details: [fixture.meeting.id: fixture.detail(segments: [segment])],
            failurePreservationError: StorageError.processingJobNotFound(job.id))
        let purgedWorkflow = ProcessPostCaptureJobs(
            store: purgedStore,
            capabilities: capabilities,
            heartbeatInterval: .seconds(3_600),
            now: { processPostCaptureNow })
        let purged = await purgedWorkflow.execute(.init(owner: "test-owner"))
        XCTAssertTrue(purged.issues.isEmpty)
        XCTAssertFalse(purged.durableStateChanged)
    }

    func testNextScheduledDateUsesSupportedKindsAndInjectedClock() async throws {
        let scheduled = now.addingTimeInterval(30)
        let store = WorkflowStoreFake(nextScheduledDate: scheduled)
        let workflow = ProcessPostCaptureJobs(
            store: store,
            capabilities: WorkflowCapabilitiesFake(),
            now: { processPostCaptureNow })

        let result = try await workflow.nextScheduledDate()

        XCTAssertEqual(result, scheduled)
        let request = await store.schedulingRequest()
        XCTAssertEqual(request?.kinds, ProcessPostCaptureJobs.supportedKinds)
        XCTAssertEqual(request?.after, now)
    }

    func testPostCaptureTranscriptionSplitsAcrossCaptureDiscontinuities() async throws {
        let fixture = Fixture(now: now)
        let report = try CaptureReport(channels: [
            CaptureChannelReport(
                channel: .system,
                acceptedFrames: 960_000,
                paddingFrames: 96_000,
                rejectedFrames: 0,
                writtenFrames: 960_000,
                sampleRate: 48_000,
                discontinuities: [
                    CaptureDiscontinuity(startFrame: 240_000, frameCount: 96_000, reason: .routeChange)
                ])
        ])
        var meeting = fixture.meeting
        meeting.captureReport = report
        let systemAsset = fixture.asset(channel: .system, sha256: "sys-sha-discontinuity")
        let fingerprint = try XCTUnwrap(InitialTranscriptionOperationFingerprint.compute(
            meetingID: meeting.id,
            transcriptRevision: meeting.transcriptRevision,
            assets: [systemAsset]))
        let job = fixture.job(kind: .transcription, fingerprint: fingerprint)
        let detail = MeetingDetail(meeting: meeting, speakers: [], segments: [], summaries: [])
        let store = WorkflowStoreFake(
            jobs: [job],
            details: [meeting.id: detail],
            assets: [meeting.id: [systemAsset]])

        let spanning = TranscriptSegment(
            meetingID: meeting.id,
            channel: .system,
            text: "Before gap after gap",
            language: "en",
            startTime: 3.0,
            endTime: 9.0,
            confidence: 0.95,
            isFinal: true)
        let capabilities = WorkflowCapabilitiesFake(
            transcriptions: [.system: fixture.transcription([spanning])],
            turns: [
                SpeakerTurn(voiceLabel: "Speaker 1", startTime: 3.0, endTime: 9.0, confidence: 0.9)
            ])
        let workflow = ProcessPostCaptureJobs(
            store: store,
            capabilities: capabilities,
            heartbeatInterval: .seconds(3_600),
            now: { processPostCaptureNow })

        _ = await workflow.execute(.init(owner: "test-owner"))

        let published = await store.transcriptionPublication()
        let segments = try XCTUnwrap(published?.artifact.segments)
        XCTAssertEqual(segments.count, 2)
        for seg in segments {
            XCTAssertFalse(seg.startTime < 7.0 && seg.endTime > 5.0)
        }
    }

    func testPostCaptureReportsDiscontinuityCountsForEachChannel() async throws {
        let fixture = Fixture(now: now)
        var meeting = fixture.meeting
        meeting.captureReport = try CaptureReport(channels: [
            CaptureChannelReport(
                channel: .system,
                acceptedFrames: 960_000,
                paddingFrames: 96_000,
                rejectedFrames: 0,
                writtenFrames: 960_000,
                sampleRate: 48_000,
                discontinuities: [
                    CaptureDiscontinuity(startFrame: 240_000, frameCount: 96_000, reason: .routeChange)
                ])
        ])
        let assets = [
            fixture.asset(channel: .system, sha256: "sys-sha-diagnostics"),
            fixture.asset(channel: .microphone, sha256: "mic-sha-diagnostics")
        ]
        let fingerprint = try XCTUnwrap(InitialTranscriptionOperationFingerprint.compute(
            meetingID: meeting.id,
            transcriptRevision: meeting.transcriptRevision,
            assets: assets))
        let store = WorkflowStoreFake(
            jobs: [fixture.job(kind: .transcription, fingerprint: fingerprint)],
            details: [meeting.id: MeetingDetail(meeting: meeting, speakers: [], segments: [], summaries: [])],
            assets: [meeting.id: assets])
        // The middle word sits deep inside the [5..7) gap, so only it is dropped.
        let systemWords = [
            TimedWord(text: "before", startTime: 3.0, endTime: 4.5),
            TimedWord(text: "ghost", startTime: 5.6, endTime: 6.4),
            TimedWord(text: "after", startTime: 7.5, endTime: 9.0)
        ]
        let system = TranscriptSegment(
            meetingID: meeting.id, channel: .system, text: TimedWord.joinedText(systemWords),
            language: "en", startTime: 3.0, endTime: 9.0, confidence: 0.95, isFinal: true,
            words: systemWords)
        let capabilities = WorkflowCapabilitiesFake(transcriptions: [
            .system: fixture.transcription([system]),
            .microphone: fixture.transcription([
                fixture.segment(channel: .microphone, text: "Gracias", language: "es", start: 2)
            ])
        ])
        let recorder = RecordingTranscriptDiagnostics()
        let workflow = ProcessPostCaptureJobs(
            store: store,
            capabilities: capabilities,
            heartbeatInterval: .seconds(3_600),
            now: { processPostCaptureNow },
            diagnostics: recorder)

        _ = await workflow.execute(.init(owner: "test-owner"))

        XCTAssertEqual(recorder.events(), [
            RecordedSplitDiagnostic(
                workflow: .postCapture, channel: .system, hadDiscontinuities: true,
                droppedWordCount: 1, droppedSegmentCount: 0),
            RecordedSplitDiagnostic(
                workflow: .postCapture, channel: .microphone, hadDiscontinuities: false,
                droppedWordCount: 0, droppedSegmentCount: 0)
        ])
    }
}

private struct Fixture {
    let now: Date
    let meeting: Meeting

    init(now: Date) {
        self.now = now
        meeting = Meeting(
            title: "Durable workflow",
            startedAt: now.addingTimeInterval(-60),
            endedAt: now,
            lifecycleState: .captured)
    }

    func detail(
        speakers: [Speaker] = [],
        segments: [TranscriptSegment] = []
    ) -> MeetingDetail {
        MeetingDetail(
            meeting: meeting,
            speakers: speakers,
            segments: segments,
            summaries: [])
    }

    func asset(channel: AudioChannel, sha256: String) -> AudioAsset {
        AudioAsset(
            meetingID: meeting.id,
            channel: channel,
            role: .capture,
            relativePath: "Audio/\(meeting.id.rawValue.uuidString)/\(channel.rawValue).caf",
            container: "caf",
            codec: "pcm",
            sampleRate: 16_000,
            channelCount: 1,
            durationSeconds: 30,
            byteCount: 960_000,
            sha256: sha256,
            healthStatus: .healthy,
            createdAt: now)
    }

    func segment(
        speakerID: SpeakerID? = nil,
        channel: AudioChannel,
        text: String,
        language: String,
        start: TimeInterval
    ) -> TranscriptSegment {
        TranscriptSegment(
            meetingID: meeting.id,
            speakerID: speakerID,
            channel: channel,
            text: text,
            language: language,
            startTime: start,
            endTime: start + 0.8,
            confidence: 0.95,
            isFinal: true)
    }

    func transcription(_ segments: [TranscriptSegment]) -> FileTranscription {
        FileTranscription(
            text: segments.map(\.text).joined(separator: " "),
            segments: segments,
            audioDuration: 30,
            processingTime: 1)
    }

    func job(
        kind: ProcessingJobKind,
        fingerprint: String,
        attempt: Int = 1,
        maxAttempts: Int = 3
    ) -> ProcessingJob {
        ProcessingJob(
            meetingID: meeting.id,
            kind: kind,
            inputFingerprint: fingerprint,
            state: .running,
            attempt: attempt,
            maxAttempts: maxAttempts,
            leaseOwner: "test-owner",
            leaseExpiresAt: now.addingTimeInterval(120),
            createdAt: now,
            startedAt: now,
            updatedAt: now)
    }
}

private enum WorkflowFakeError: Error, LocalizedError, Sendable {
    case claimFailed
    case preservationFailed

    var errorDescription: String? {
        switch self {
        case .claimFailed: "claim failed"
        case .preservationFailed: "failure preservation failed"
        }
    }
}

private enum SummaryPublicationError: Sendable {
    case leaseLost(ProcessingJobID)
}

private struct TranscriptionPublication: Sendable {
    let artifact: TranscriptionArtifact
    let followUps: [ProcessingJobRequest]
}

private struct FailureRecord: Sendable {
    let failure: ProcessingJobFailure
    let retryAt: Date?
}

private struct CancellationRecord: Sendable {
    let reason: ProcessingJobFailure
    let replacements: [ProcessingJobRequest]
}

private struct SchedulingRequest: Sendable {
    let kinds: Set<ProcessingJobKind>
    let after: Date
}

private actor WorkflowStoreFake: PostCaptureProcessingStore {
    private var jobs: [ProcessingJob]
    private let details: [MeetingID: MeetingDetail]
    private let assets: [MeetingID: [AudioAsset]]
    private let claimError: WorkflowFakeError?
    private let summaryPublicationError: SummaryPublicationError?
    private let failurePreservationError: (any Error & Sendable)?
    private let nextScheduledDate: Date?
    private var claimed: [ProcessingJobID: ProcessingJob] = [:]
    private var publishedTranscription: TranscriptionPublication?
    private var runs: [GenerationRun] = []
    private var failures: [FailureRecord] = []
    private var cancellations: [CancellationRecord] = []
    private var suspensions: [ProcessingJobID] = []
    private var scheduledRequest: SchedulingRequest?

    init(
        jobs: [ProcessingJob] = [],
        details: [MeetingID: MeetingDetail] = [:],
        assets: [MeetingID: [AudioAsset]] = [:],
        claimError: WorkflowFakeError? = nil,
        summaryPublicationError: SummaryPublicationError? = nil,
        failurePreservationError: (any Error & Sendable)? = nil,
        nextScheduledDate: Date? = nil
    ) {
        self.jobs = jobs
        self.details = details
        self.assets = assets
        self.claimError = claimError
        self.summaryPublicationError = summaryPublicationError
        self.failurePreservationError = failurePreservationError
        self.nextScheduledDate = nextScheduledDate
    }

    func claimPostCaptureJob(
        kinds: Set<ProcessingJobKind>,
        owner: String,
        leaseDuration: TimeInterval,
        at timestamp: Date
    ) throws -> ProcessingJob? {
        if let claimError { throw claimError }
        guard let next = jobs.firstIndex(where: { kinds.contains($0.kind) }) else { return nil }
        let job = jobs.remove(at: next)
        claimed[job.id] = job
        return job
    }

    func heartbeatPostCaptureJob(
        _ id: ProcessingJobID,
        owner: String,
        progress: Double,
        leaseDuration: TimeInterval,
        at timestamp: Date
    ) {}

    func suspendPostCaptureJob(
        _ id: ProcessingJobID,
        owner: String,
        at timestamp: Date
    ) {
        suspensions.append(id)
    }

    func postCaptureDetail(_ meetingID: MeetingID) -> MeetingDetail? {
        details[meetingID]
    }

    func postCaptureAudioAssets(_ meetingID: MeetingID) -> [AudioAsset] {
        assets[meetingID] ?? []
    }

    func postCaptureContextItems(_ meetingID: MeetingID) -> [ContextItem] { [] }

    func publishPostCaptureTranscription(
        _ jobID: ProcessingJobID,
        owner: String,
        artifact: TranscriptionArtifact,
        followUps: [ProcessingJobRequest],
        at timestamp: Date
    ) -> ProcessingArtifactCommit {
        publishedTranscription = TranscriptionPublication(
            artifact: artifact,
            followUps: followUps)
        return commit(jobID: jobID, meetingID: artifact.meetingID, followUps: followUps)
    }

    func publishPostCaptureDiarization(
        _ jobID: ProcessingJobID,
        owner: String,
        artifact: DiarizationArtifact,
        followUps: [ProcessingJobRequest],
        at timestamp: Date
    ) -> ProcessingArtifactCommit {
        commit(jobID: jobID, meetingID: artifact.meetingID, followUps: followUps)
    }

    func publishPostCaptureSummary(
        _ jobID: ProcessingJobID,
        owner: String,
        artifact: SummaryArtifact,
        at timestamp: Date
    ) throws -> Bool {
        if case .leaseLost(let id) = summaryPublicationError {
            throw StorageError.processingJobLeaseLost(id)
        }
        return true
    }

    func savePostCaptureGenerationRun(_ run: GenerationRun) {
        runs.append(run)
    }

    func failPostCaptureJob(
        _ jobID: ProcessingJobID,
        owner: String,
        failure: ProcessingJobFailure,
        retryAt: Date?,
        at timestamp: Date
    ) throws {
        if let failurePreservationError { throw failurePreservationError }
        failures.append(FailureRecord(failure: failure, retryAt: retryAt))
    }

    func cancelPostCaptureJob(
        _ jobID: ProcessingJobID,
        owner: String,
        reason: ProcessingJobFailure,
        enqueue replacements: [ProcessingJobRequest],
        at timestamp: Date
    ) throws -> ProcessingJobCancellation {
        if let failurePreservationError { throw failurePreservationError }
        cancellations.append(
            CancellationRecord(reason: reason, replacements: replacements))
        let cancelled = jobs.first { $0.id == jobID } ?? ProcessingJob(
            meetingID: MeetingID(), kind: .summary, inputFingerprint: "cancelled")
        return ProcessingJobCancellation(
            cancelledJob: cancelled,
            enqueuedJobs: replacements.map {
                ProcessingJob(
                    meetingID: cancelled.meetingID,
                    kind: $0.kind,
                    inputFingerprint: $0.inputFingerprint)
            })
    }

    func supersedeRenamedPostCaptureSummary(
        _ jobID: ProcessingJobID,
        owner: String,
        replacement: ProcessingJobRequest,
        reason: ProcessingJobFailure,
        at timestamp: Date
    ) throws -> ProcessingJobCancellation {
        try cancelPostCaptureJob(jobID, owner: owner, reason: reason, enqueue: [replacement], at: timestamp)
    }

    func requeuePostCaptureSummary(
        for meetingID: MeetingID, request: ProcessingJobRequest, at timestamp: Date
    ) -> Bool { false }
    func postCaptureCurrentSummaryStyle(_ meetingID: MeetingID) -> PostCaptureSummaryStyle? { nil }

    func nextPostCaptureProcessingDate(
        kinds: Set<ProcessingJobKind>,
        after timestamp: Date
    ) -> Date? {
        scheduledRequest = SchedulingRequest(kinds: kinds, after: timestamp)
        return nextScheduledDate
    }

    func transcriptionPublication() -> TranscriptionPublication? { publishedTranscription }
    func generationRuns() -> [GenerationRun] { runs }
    func failureRecords() -> [FailureRecord] { failures }
    func cancellationRecords() -> [CancellationRecord] { cancellations }
    func suspensionRecords() -> [ProcessingJobID] { suspensions }
    func remainingJobIDs() -> [ProcessingJobID] { jobs.map(\.id) }
    func schedulingRequest() -> SchedulingRequest? { scheduledRequest }

    private func commit(
        jobID: ProcessingJobID,
        meetingID: MeetingID,
        followUps: [ProcessingJobRequest]
    ) -> ProcessingArtifactCommit {
        let completed = claimed[jobID] ?? ProcessingJob(
            id: jobID,
            meetingID: meetingID,
            kind: .diarization,
            inputFingerprint: "fixture")
        let enqueued = followUps.map {
            ProcessingJob(
                meetingID: meetingID,
                kind: $0.kind,
                inputFingerprint: $0.inputFingerprint,
                priority: $0.priority,
                maxAttempts: $0.maxAttempts,
                notBefore: $0.notBefore)
        }
        return ProcessingArtifactCommit(
            completedJob: completed,
            enqueuedJobs: enqueued,
            artifactVersion: 1)
    }
}

actor WorkflowCapabilitiesFake:
    PostCaptureAudioProcessing,
    PostCaptureSummaryConfiguration,
    PostCaptureCompletionActions {
    private let transcriptions: [AudioChannel: FileTranscription]
    private let provider: PostCaptureSummaryProviderSelection?
    private let preferences: PostCaptureSummaryPreferences
    private let voiceprint: Voiceprint?
    private let echoProfile: MicrophoneEchoProfile?
    private var channels: [AudioChannel] = []
    private var diarizedVoiceprints: [Voiceprint?] = []
    private let turns: [SpeakerTurn]
    private let glossary: [GlossaryEntry]
    private let lexicon: VocabularyLexicon
    private var actions: [MeetingID] = []
    private var releases = 0

    init(
        transcriptions: [AudioChannel: FileTranscription] = [:],
        provider: PostCaptureSummaryProviderSelection? = nil,
        voiceprint: Voiceprint? = nil,
        echoProfile: MicrophoneEchoProfile? = nil,
        preferences: PostCaptureSummaryPreferences = PostCaptureSummaryPreferences(
            outputLanguage: "en",
            vocabulary: []),
        turns: [SpeakerTurn] = [],
        glossary: [GlossaryEntry] = [],
        lexicon: VocabularyLexicon = .system
    ) {
        self.turns = turns
        self.glossary = glossary
        self.lexicon = lexicon
        self.transcriptions = transcriptions
        self.provider = provider
        self.voiceprint = voiceprint
        self.echoProfile = echoProfile
        self.preferences = preferences
    }

    func transcribePostCaptureAudio(
        _ asset: AudioAsset,
        channel: AudioChannel,
        hints: TranscriptionHints
    ) throws -> FileTranscription {
        channels.append(channel)
        guard let result = transcriptions[channel] else {
            throw PostCaptureProcessingCapabilityError.audioUnavailable
        }
        return result
    }

    func currentPostCaptureVoiceprint() -> Voiceprint? { voiceprint }
    func diarizePostCaptureAudio(
        _ asset: AudioAsset,
        voiceprint: Voiceprint?
    ) -> [SpeakerTurn] {
        diarizedVoiceprints.append(voiceprint)
        return turns
    }
    func postCaptureMicrophoneEchoProfile(
        microphone: AudioAsset,
        system: AudioAsset
    ) -> MicrophoneEchoProfile? { echoProfile }

    func normalizePostCaptureSegments(_ segments: [TranscriptSegment]) async -> [TranscriptSegment] {
        guard !glossary.isEmpty else { return segments }
        return VocabularyNormalizer.apply(
            glossary: glossary, corrections: [], to: segments, lexicon: lexicon)
    }
    func postCaptureSummaryProvider() -> PostCaptureSummaryProviderSelection? { provider }

    func postCaptureSummaryPreferences(
        spokenLanguage: String?
    ) -> PostCaptureSummaryPreferences {
        preferences
    }

    func runPostMeetingAction(for meetingID: MeetingID) {
        actions.append(meetingID)
    }

    func schedulePostCaptureIdleRelease() {
        releases += 1
    }

    func transcribedChannels() -> [AudioChannel] { channels }
    func diarizationVoiceprints() -> [Voiceprint?] { diarizedVoiceprints }
    func actionMeetingIDs() -> [MeetingID] { actions }
    func releaseCount() -> Int { releases }
}

/// Naming the host holds back while `pressured` is up.
private struct PressuredNamingFake: PostCaptureSpeakerNaming {
    let pressured: LockedFlag

    func nameSpeakersBeforeSummary(_ meetingID: MeetingID) async -> SpeakerNamingDeferral? {
        pressured.get() ? SpeakerNamingDeferral(postCaptureRetryDelay: 60) : nil
    }

    func resumeSpeakerNamingIfPending(_ meetingID: MeetingID) async -> SpeakerNamingDeferral? {
        await nameSpeakersBeforeSummary(meetingID)
    }
}

/// Refuses like the host under critical pressure while `pressured` is up.
private struct PressuredSummaryProvider: SummaryProvider {
    let pressured: LockedFlag
    let provider: RecordingSummaryProvider
    var delay: TimeInterval? = 60

    func summarize(_ request: SummaryRequest) async throws -> SummaryDraft {
        if pressured.get() { throw DeferredLoadError(postCaptureRetryDelay: delay) }
        return try await provider.summarize(request)
    }
}

/// Names every unnamed remote voice through the real rename path and notes
/// what already existed when it ran.
private actor NamingBeforeSummaryFake: PostCaptureSpeakerNaming {
    struct Observation: Sendable {
        let hadSummary: Bool
        let actionsBefore: Int
    }

    private let store: MeetingStore
    private let capabilities: WorkflowCapabilitiesFake
    private let name: String
    private var observed: [Observation] = []

    init(store: MeetingStore, capabilities: WorkflowCapabilitiesFake, name: String) {
        self.store = store
        self.capabilities = capabilities
        self.name = name
    }

    @discardableResult
    func nameSpeakersBeforeSummary(_ meetingID: MeetingID) async -> SpeakerNamingDeferral? {
        let hadSummary = (try? await store.summary(meetingID)) != nil
        observed.append(Observation(
            hadSummary: hadSummary, actionsBefore: await capabilities.actionMeetingIDs().count))
        guard let detail = try? await QueryMeetingLibrary.local(store: store).detail(meetingID) else {
            return nil
        }
        for speaker in detail.speakers where !speaker.isMe && speaker.displayName == nil {
            _ = try? await RenameMeetingSpeaker.local(store: store).execute(.init(
                meetingID: meetingID, speakerID: speaker.id, expectedLabel: speaker.label,
                expectedDisplayName: nil, newName: name, ownerName: nil))
        }
        return nil
    }

    @discardableResult
    func resumeSpeakerNamingIfPending(_ meetingID: MeetingID) async -> SpeakerNamingDeferral? { nil }

    func observations() -> [Observation] { observed }
}

actor RecordingSummaryProvider: SummaryProvider {
    private let providerID: String
    private let citesEveryLine: Bool
    private var recorded: [SummaryRequest] = []
    private var whileFirstRuns: (@Sendable (SummaryRequest) async throws -> Void)?

    init(
        providerID: String,
        citesEveryLine: Bool = false,
        whileFirstRuns: (@Sendable (SummaryRequest) async throws -> Void)? = nil
    ) {
        self.providerID = providerID
        self.citesEveryLine = citesEveryLine
        self.whileFirstRuns = whileFirstRuns
    }

    /// A failing hook fails the summary, so a race the test meant to stage
    /// can never be silently skipped.
    func summarize(_ request: SummaryRequest) async throws -> SummaryDraft {
        recorded.append(request)
        if let hook = whileFirstRuns {
            whileFirstRuns = nil
            try await hook(request)
        }
        return SummaryDraft(
            meetingID: request.meetingID,
            recipeID: request.recipe.id,
            language: request.targetLanguage,
            markdown: "Summary in \(request.targetLanguage)",
            actionItems: [],
            fingerprint: SummaryFingerprint.compute(
                request: request,
                providerID: providerID),
            claims: citesEveryLine
                ? [SummaryClaim(kind: .overview, evidenceSegmentIDs: request.segments.map(\.id))] : [])
    }

    func requests() -> [SummaryRequest] { recorded }
}

private struct DeferredLoadError: PostCaptureDeferrableError {
    let postCaptureRetryDelay: TimeInterval?
}

private struct PrefixTranslator: TextTranslating {
    func translate(_ text: String, from source: String, to target: String) async throws -> String { "EN " + text }
}

private struct ThrowingSummaryProvider: SummaryProvider {
    static let providerID = "throwing-summary"
    let error: any Error & Sendable

    func summarize(_ request: SummaryRequest) throws -> SummaryDraft {
        throw error
    }
}

private actor CancelledSummaryProvider: SummaryProvider {
    static let providerID = "cancelled-summary"

    func summarize(_ request: SummaryRequest) throws -> SummaryDraft {
        throw CancellationError()
    }
}

private actor EventRecorder {
    private var events: [PostCaptureProcessingEvent] = []

    func record(_ event: PostCaptureProcessingEvent) {
        events.append(event)
    }

    func snapshot() -> [PostCaptureProcessingEvent] { events }
}

struct OneOnOneCalendarFake: MeetingNameCandidateProviding {
    func candidates(for meetingID: MeetingID, around date: Date) async -> MeetingNameCandidates {
        MeetingNameCandidates(events: [["Ana"]])
    }
}

private struct EmptyNameCandidatesFake: MeetingNameCandidateProviding {
    func candidates(for meetingID: MeetingID, around date: Date) async -> MeetingNameCandidates {
        MeetingNameCandidates(events: [])
    }
}

final class LockedFlag: @unchecked Sendable {
    private let lock = NSLock()
    private var value: Bool
    init(_ value: Bool) { self.value = value }
    func get() -> Bool { lock.withLock { value } }
    func set(_ next: Bool) { lock.withLock { value = next } }
}

/// Overruns the naming budget on a manual clock, so the deadline fires
/// without depending on the wall clock.
private actor HangingVoiceMatchesFake: MeetingVoiceMatching {
    private let clock: AskManualClock
    private var immediateName: String?

    init(clock: AskManualClock) {
        self.clock = clock
    }

    func allowImmediateMatch(_ name: String) {
        immediateName = name
    }

    func voiceMatches(for meetingID: MeetingID) async throws -> [MeetingVoiceSuggestion] {
        if let immediateName {
            return [MeetingVoiceSuggestion(speakerLabel: "S1", name: immediateName, distance: 0.2, speechSeconds: 12)]
        }
        clock.advance(by: .seconds(5))
        return []
    }
}
