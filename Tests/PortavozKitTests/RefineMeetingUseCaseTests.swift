import ApplicationKit
import DiarizationKit
import Foundation
import GRDB
import PortavozCore
import TranscriptionKit
import XCTest

@testable import StorageKit

final class RefineMeetingUseCaseTests: XCTestCase {
    func testDraftPreservesOrderLanguageFiltersAttributionComparisonAndRelease() async throws {
        let fixture = RefineFixture()
        let dependencies = RefineDependencies(
            preferences: .init(
                transcriptLanguage: .fixed(.spanish),
                vocabulary: ["Portavoz"]),
            audio: fixture.audio,
            systemTranscription: fixture.systemTranscription,
            microphoneTranscription: fixture.microphoneTranscription,
            turns: [SpeakerTurn(voiceLabel: "S1", startTime: 0, endTime: 5)])

        let draft = try await fixture.useCase(dependencies)(
            fixture.request(dependencies))

        let state = await dependencies.state()
        XCTAssertEqual(state.progress, [
            .preparingModels,
            .preparingWhisper(size: "1.6 GB", percent: 42),
            .transcribingParticipants(),
            .transcribed(
                channel: .system,
                audioDuration: fixture.systemTranscription.audioDuration,
                processingTime: fixture.systemTranscription.processingTime,
                speedFactor: fixture.systemTranscription.speedFactor),
            .transcribingMicrophone(),
            .transcribed(
                channel: .microphone,
                audioDuration: fixture.microphoneTranscription.audioDuration,
                processingTime: fixture.microphoneTranscription.processingTime,
                speedFactor: fixture.microphoneTranscription.speedFactor),
            .identifyingSpeakers,
        ])
        XCTAssertEqual(state.events, [
            "resolve-audio", "prepare", "resolve-audio", "preferences", "transcribe-system",
            "transcribe-microphone", "diarize", "release",
        ])
        XCTAssertEqual(state.languageHints, ["es", "es"])
        XCTAssertEqual(state.vocabularies, [["Portavoz"], ["Portavoz"]])
        XCTAssertEqual(draft.sourceTranscriptRevision, fixture.meeting.transcriptRevision)
        XCTAssertEqual(draft.language, "es")
        XCTAssertEqual(draft.segments.map(\.text), [
            "Revisamos el presupuesto trimestral y aprobamos el lanzamiento.",
            "Yo prepararé el despliegue mañana por la mañana.",
        ])
        XCTAssertEqual(draft.speakers.map(\.label), ["Me", "S1"])
        XCTAssertEqual(draft.oldSegmentCount, 1)
        XCTAssertEqual(draft.oldSpeakerCount, 1)
        XCTAssertEqual(draft.oldSpeechSeconds, 8)
        XCTAssertEqual(draft.meetingSeconds, 12)
        let run = try XCTUnwrap(draft.generationRun)
        XCTAssertEqual(run.id, fixture.generationRunID)
        XCTAssertEqual(run.kind, .transcript)
        XCTAssertEqual(run.providerID, "whisperkit/coreml")
        XCTAssertEqual(run.modelID, "whisper-large-v3-test")
        XCTAssertEqual(run.modelRevision, "test-revision")
        XCTAssertEqual(run.inputFingerprint.count, 64)
        XCTAssertEqual(
            run.configJSON,
            #"{"channels":["system","microphone"],"languageMode":"fixed","operation":"transcribe","sourceTranscriptRevision":4,"vocabularyCount":1,"workflow":"meeting-refine"}"#)
        XCTAssertEqual(run.outputLanguage, "es")
        XCTAssertEqual(run.outcome, .succeeded)
        XCTAssertEqual(
            run.metricsJSON,
            "{\"outputUTF8Bytes\":\(draft.segments.reduce(0) { $0 + $1.text.utf8.count }),"
                + "\"segmentCount\":2,\"speechMilliseconds\":8000}")
        XCTAssertFalse(run.configJSON.contains("Portavoz"))
        XCTAssertFalse(run.metricsJSON?.contains("presupuesto") == true)
        XCTAssertEqual(state.releaseCount, 1)
    }

    func testSpeakerEchoHeardOnlyByTheMicrophoneMovesToTheRemoteSide() async throws {
        let fixture = RefineFixture()
        // Echo explains the microphone from 6 s on; the remote row overlaps its start.
        let frames = 750
        let remote = fixture.segment(
            text: "Revisamos el presupuesto trimestral y aprobamos el lanzamiento.",
            language: "es", channel: .system, start: 0, end: 6.5)
        let dependencies = RefineDependencies(
            audio: fixture.audio,
            systemTranscription: FileTranscription(
                text: remote.text, segments: [remote], audioDuration: 12, processingTime: 1),
            microphoneTranscription: fixture.microphoneTranscription,
            turns: [SpeakerTurn(voiceLabel: "S1", startTime: 0, endTime: 10)],
            echoProfile: MicrophoneEchoProfile(
                frameDuration: 0.016,
                microphoneEnergy: Array(repeating: 1, count: frames),
                nearEndEnergy: (0..<frames).map { $0 < 375 ? 1 : 0.001 }))

        let draft = try await fixture.useCase(dependencies)(
            fixture.request(dependencies))

        XCTAssertEqual(draft.segments.map(\.text), [
            "Revisamos el presupuesto trimestral y aprobamos el lanzamiento.",
            "Yo prepararé el despliegue mañana por la mañana.",
        ])
        XCTAssertEqual(draft.segments.map(\.channel), [.system, .system])
        XCTAssertFalse(draft.speakers.contains { $0.isMe })
    }

    func testQuickQuietMicrophoneWordsSurviveAboveTheNoiseFloors() async throws {
        let fixture = RefineFixture()
        let base = fixture.microphoneTranscription
        let quick = [
            fixture.segment(
                text: "Sí.", language: "es", channel: .microphone,
                start: 10, end: 10.25, confidence: 0.25),
            fixture.segment(
                text: "Martes", language: "es", channel: .microphone,
                start: 11, end: 11.3, confidence: 0.5),
        ]
        let dependencies = RefineDependencies(
            audio: fixture.audio,
            systemTranscription: fixture.systemTranscription,
            microphoneTranscription: FileTranscription(
                text: base.text,
                segments: base.segments + quick,
                audioDuration: base.audioDuration,
                processingTime: base.processingTime),
            turns: [SpeakerTurn(voiceLabel: "S1", startTime: 0, endTime: 5)])

        let draft = try await fixture.useCase(dependencies)(
            fixture.request(dependencies))

        let microphone = draft.segments.filter { $0.channel == .microphone }.map(\.text)
        XCTAssertTrue(microphone.contains("Sí."), "\(microphone)")
        XCTAssertTrue(microphone.contains("Martes"), "\(microphone)")
    }

    func testRefineKeepsHighConfidenceNumericMicrophoneReply() async throws {
        let fixture = RefineFixture()
        let base = fixture.microphoneTranscription
        let replies = [
            fixture.segment(
                text: ".", language: "es", channel: .microphone,
                start: 10, end: 10.3, confidence: 0.97),
            fixture.segment(
                text: "50.", language: "es", channel: .microphone,
                start: 11, end: 11.4, confidence: 0.2),
            fixture.segment(
                text: "50.", language: "es", channel: .microphone,
                start: 12, end: 12.4, confidence: 0.97),
        ]
        let dependencies = RefineDependencies(
            audio: fixture.audio,
            systemTranscription: fixture.systemTranscription,
            microphoneTranscription: FileTranscription(
                text: base.text,
                segments: base.segments + replies,
                audioDuration: base.audioDuration,
                processingTime: base.processingTime),
            turns: [SpeakerTurn(voiceLabel: "S1", startTime: 0, endTime: 5)])

        let draft = try await fixture.useCase(dependencies)(
            fixture.request(dependencies))

        let numericRows = draft.segments.filter { $0.channel == .microphone && $0.text == "50." }
        XCTAssertEqual(numericRows.map(\.startTime), [12])
        XCTAssertFalse(draft.segments.contains { $0.channel == .microphone && $0.text == "." })
    }

    func testRefineForecastsTheConfirmedNameApplyWillCarry() async throws {
        let fixture = RefineFixture()
        let personID = PersonID()
        let linkedSpeaker = Speaker(
            meetingID: fixture.meetingID,
            label: "S1",
            displayName: "Ana",
            personID: personID)
        let current = TranscriptSegment(
            meetingID: fixture.meetingID,
            speakerID: linkedSpeaker.id,
            channel: .system,
            text: "Current confirmed observation.",
            language: "en",
            startTime: 0,
            endTime: 8,
            isFinal: true)
        let detail = MeetingDetail(
            meeting: fixture.meeting,
            speakers: [linkedSpeaker],
            segments: [current],
            summaries: [])
        let dependencies = RefineDependencies(
            audio: RefineMeetingAudio(system: fixture.audio.system, microphone: nil),
            systemTranscription: fixture.systemTranscription,
            microphoneTranscription: fixture.microphoneTranscription,
            turns: [SpeakerTurn(voiceLabel: "S1", startTime: 0, endTime: 5)])

        let draft = try await fixture.useCase(dependencies)(
            RefineMeetingRequest(detail: detail))

        XCTAssertTrue(draft.speakers.allSatisfy { $0.displayName == nil && $0.personID == nil },
                      "apply names the voices from the cast as it stands then")
        XCTAssertFalse(draft.speakers.contains { $0.id == linkedSpeaker.id })
        XCTAssertEqual(draft.oldNamedSpeakerCount, 1)
        XCTAssertEqual(draft.namedSpeakerCount, 1)
    }

    func testApplyNamesVoicesTheDraftLeftUnnamedAndReturnsTheNamedCast() async throws {
        let fixture = RefineFixture()
        let dependencies = RefineDependencies(
            audio: fixture.audio,
            systemTranscription: fixture.systemTranscription,
            microphoneTranscription: fixture.microphoneTranscription,
            turns: [],
            companionAvailable: false)
        let draft = fixture.draft()
        await dependencies.setPersistedDetail(MeetingDetail(
            meeting: fixture.meeting, speakers: draft.speakers, segments: draft.segments, summaries: []))
        var named = draft.speakers
        named[0].displayName = "Marta"
        let naming = RecordingSpeakerNaming { [named] in
            await dependencies.setPersistedDetail(MeetingDetail(
                meeting: fixture.meeting, speakers: named, segments: draft.segments, summaries: []))
        }

        let result = try await ApplyRefinedMeeting(
            store: dependencies, companion: dependencies, naming: naming, reader: dependencies
        )(fixture.applyRequest(draft, dependencies))

        let calls = await naming.calls
        let state = await dependencies.state()
        XCTAssertEqual(calls, [fixture.meetingID])
        XCTAssertEqual(state.applyProgress, [.applyingTranscript, .namingSpeakers])
        XCTAssertEqual(result.speakers.map(\.displayName), ["Marta"])
    }

    func testApplySettlesNamingQuietlyWhenEveryVoiceKeptAName() async throws {
        let fixture = RefineFixture()
        let dependencies = RefineDependencies(
            audio: fixture.audio,
            systemTranscription: fixture.systemTranscription,
            microphoneTranscription: fixture.microphoneTranscription,
            turns: [],
            companionAvailable: false)
        let base = fixture.draft()
        var speakers = base.speakers
        speakers[0].displayName = "Ana"
        let draft = RefineDraft(
            sourceTranscriptRevision: base.sourceTranscriptRevision, language: base.language,
            speakers: speakers, segments: base.segments,
            oldSegmentCount: base.oldSegmentCount, oldSpeakerCount: base.oldSpeakerCount,
            oldSpeechSeconds: base.oldSpeechSeconds, meetingSeconds: base.meetingSeconds,
            generationRun: base.generationRun, oldNamedSpeakerCount: 1)
        let naming = RecordingSpeakerNaming()

        let result = try await ApplyRefinedMeeting(
            store: dependencies, companion: dependencies, naming: naming, reader: dependencies
        )(fixture.applyRequest(draft, dependencies))

        let calls = await naming.calls
        let state = await dependencies.state()
        XCTAssertEqual(calls, [fixture.meetingID], "the pass settles the marker the install left")
        XCTAssertEqual(state.applyProgress, [.applyingTranscript])
        XCTAssertEqual(result.speakers.map(\.displayName), ["Ana"])
    }

    func testAutomaticMixedMeetingKeepsWhisperAutomaticAndAggregateLanguageUnknown() async throws {
        let fixture = RefineFixture()
        let mixedSystem = FileTranscription(
            text: "Hola. We agreed.",
            segments: [
                fixture.segment(
                    text: "Esta intervención permanece en español.",
                    language: "es",
                    channel: .system,
                    start: 0,
                    end: 4),
                fixture.segment(
                    text: "This contribution remains in English.",
                    language: "en",
                    channel: .system,
                    start: 4,
                    end: 8),
            ],
            audioDuration: 8,
            processingTime: 1)
        let dependencies = RefineDependencies(
            audio: RefineMeetingAudio(system: fixture.audio.system, microphone: nil),
            systemTranscription: mixedSystem,
            microphoneTranscription: fixture.microphoneTranscription,
            turns: [])

        let request = RefineMeetingRequest(
            detail: fixture.detail(segments: mixedSystem.segments)) { progress in
                await dependencies.record(progress)
            }
        let draft = try await fixture.useCase(dependencies)(request)

        let state = await dependencies.state()
        XCTAssertEqual(state.languageHints, [nil])
        XCTAssertNil(draft.language)
        XCTAssertEqual(draft.segments.map(\.language), ["es", "en"])
        XCTAssertNil(draft.generationRun?.outputLanguage)
        XCTAssertEqual(state.releaseCount, 1)
    }

    func testAutomaticEmptyTranscriptDoesNotForceStaleMeetingLanguage() async throws {
        let fixture = RefineFixture()
        let dependencies = RefineDependencies(
            audio: RefineMeetingAudio(system: fixture.audio.system, microphone: nil),
            systemTranscription: fixture.systemTranscription,
            microphoneTranscription: fixture.microphoneTranscription,
            turns: [])
        let request = RefineMeetingRequest(
            detail: fixture.detail(segments: [])) { progress in
                await dependencies.record(progress)
            }

        let draft = try await fixture.useCase(dependencies)(request)

        let state = await dependencies.state()
        XCTAssertEqual(state.languageHints, [nil])
        XCTAssertEqual(draft.language, "es")
        XCTAssertTrue(draft.segments.allSatisfy { $0.language == "es" })
    }

    func testExplicitRecoveryLanguageOverridesMixedEvidence() async throws {
        let fixture = RefineFixture()
        let mixedDetail = fixture.detail(
            segments: [
                fixture.segment(
                    text: "Esta parte está en español.", language: "es",
                    channel: .system, start: 0, end: 4),
                fixture.segment(
                    text: "This part stays in English.", language: "en",
                    channel: .system, start: 4, end: 8),
            ])
        let dependencies = RefineDependencies(
            audio: RefineMeetingAudio(system: fixture.audio.system, microphone: nil),
            systemTranscription: fixture.systemTranscription,
            microphoneTranscription: fixture.microphoneTranscription,
            turns: [])
        let request = RefineMeetingRequest(
            detail: mixedDetail,
            languagePolicy: .fixed(.english)) { progress in
                await dependencies.record(progress)
            }

        _ = try await fixture.useCase(dependencies)(request)

        let state = await dependencies.state()
        XCTAssertEqual(state.languageHints, ["en"])
    }

    func testSilentChannelsProduceAnEmptyReviewDraftWithoutHallucinations() async throws {
        let fixture = RefineFixture()
        let dependencies = RefineDependencies(
            audio: RefineMeetingAudio(
                system: RefineMeetingAudioChannel(
                    fileURL: fixture.systemURL,
                    isSilent: true,
                    contentFingerprint: "silent-system-sha"),
                microphone: RefineMeetingAudioChannel(
                    fileURL: fixture.microphoneURL,
                    isSilent: true,
                    contentFingerprint: "silent-microphone-sha")),
            systemTranscription: fixture.systemTranscription,
            microphoneTranscription: fixture.microphoneTranscription,
            turns: [])

        let draft = try await fixture.useCase(dependencies)(fixture.request(dependencies))

        let state = await dependencies.state()
        XCTAssertTrue(draft.segments.isEmpty)
        XCTAssertTrue(draft.speakers.isEmpty)
        XCTAssertNil(draft.language)
        XCTAssertNil(draft.generationRun)
        XCTAssertFalse(state.events.contains { $0.hasPrefix("transcribe-") })
        XCTAssertFalse(state.events.contains("diarize"))
        XCTAssertEqual(state.releaseCount, 1)
    }

    func testMissingAudioFailsBeforeModelsAndDoesNotScheduleRelease() async {
        let fixture = RefineFixture()
        let noDirectory = fixture.detail(meeting: Meeting(
            id: fixture.meetingID,
            title: "No retained audio",
            startedAt: fixture.startedAt,
            endedAt: fixture.startedAt.addingTimeInterval(12),
            language: "es",
            audioDirectory: nil,
            transcriptRevision: 4))
        let noFiles = RefineDependencies(
            audio: RefineMeetingAudio(system: nil, microphone: nil),
            systemTranscription: fixture.systemTranscription,
            microphoneTranscription: fixture.microphoneTranscription,
            turns: [])

        await assertThrows(RefineMeetingError.audioNotRetained) {
            _ = try await fixture.useCase(noFiles)(
                RefineMeetingRequest(detail: noDirectory))
        }
        await assertThrows(RefineMeetingError.audioUnavailable) {
            _ = try await fixture.useCase(noFiles)(fixture.request(noFiles))
        }

        let state = await noFiles.state()
        XCTAssertEqual(state.events, ["resolve-audio"])
        XCTAssertEqual(state.releaseCount, 0)
    }

    func testModelsLoadOutsideTheFolderLockAndStoredAudioWaitsForIt() async throws {
        let fixture = RefineFixture()
        let dependencies = RefineDependencies(
            audio: fixture.audio,
            systemTranscription: fixture.systemTranscription,
            microphoneTranscription: fixture.microphoneTranscription,
            turns: [SpeakerTurn(voiceLabel: "S1", startTime: 0, endTime: 5)])
        let lock = MeetingAudioDirectoryLock()
        let refine = fixture.useCase(dependencies, lock: lock)
        let request = fixture.request(dependencies)

        let refining: Task<RefineDraft, any Error> = try await lock.withLock("Audio/refine") {
            let task = Task { try await refine.execute(request) }
            try await Task.sleep(for: .milliseconds(200))
            let events = await dependencies.state().events
            XCTAssertEqual(events, ["resolve-audio", "prepare"])
            return task
        }
        _ = try await refining.value

        let events = await dependencies.state().events
        XCTAssertEqual(Array(events.prefix(4)), ["resolve-audio", "prepare", "resolve-audio", "preferences"])
    }

    func testCancellingAWaitForTheFolderLockThrows() async throws {
        let lock = MeetingAudioDirectoryLock()
        let waiterEnded = WaiterEnded()
        let waiter = try await lock.withLock("Audio/held") {
            let waiter = Task {
                defer { Task { await waiterEnded.mark() } }
                return try await lock.withLock("Audio/held") { "ran" }
            }
            try await Task.sleep(for: .milliseconds(100))
            waiter.cancel()
            try await Task.sleep(for: .milliseconds(200))
            let ended = await waiterEnded.value
            XCTAssertTrue(ended, "a cancelled wait must end while the lock is still held")
            return waiter
        }
        do {
            _ = try await waiter.value
            XCTFail("a cancelled wait must not run the operation")
        } catch is CancellationError {}
        let after = try await lock.withLock("Audio/held") { "free" }
        XCTAssertEqual(after, "free")
    }

    func testPersistedRunLoadsExternalAudioAndAppliesTheDraftAtomically() async throws {
        let fixture = RefineFixture()
        let dependencies = RefineDependencies(
            audio: RefineMeetingAudio(system: fixture.audio.system, microphone: nil),
            systemTranscription: fixture.systemTranscription,
            microphoneTranscription: fixture.microphoneTranscription,
            turns: [SpeakerTurn(voiceLabel: "S1", startTime: 0, endTime: 5)],
            persistedDetail: fixture.detail())
        let useCases = RefineMeetingUseCases(
            audioFiles: dependencies,
            preferences: dependencies,
            processor: dependencies,
            store: dependencies,
            reader: dependencies,
            companion: dependencies)

        let result = try await useCases.run.execute(.init(
            meetingID: fixture.meetingID,
            externalAudioURL: fixture.systemURL))

        XCTAssertEqual(result.segmentCount, 1)
        XCTAssertEqual(result.speakerCount, 1)
        XCTAssertEqual(result.transcriptRevision, fixture.meeting.transcriptRevision + 1)
        let state = await dependencies.state()
        XCTAssertEqual(state.events, [
            "load-meeting", "resolve-external-audio", "prepare", "preferences",
            "transcribe-system", "diarize", "release", "apply", "load-meeting",
        ])
    }

    func testPersistedRunUsesStoredAudioWhenNoOverrideIsRequested() async throws {
        let fixture = RefineFixture()
        let dependencies = RefineDependencies(
            audio: RefineMeetingAudio(system: fixture.audio.system, microphone: nil),
            systemTranscription: fixture.systemTranscription,
            microphoneTranscription: fixture.microphoneTranscription,
            turns: [],
            persistedDetail: fixture.detail())
        let useCases = RefineMeetingUseCases(
            audioFiles: dependencies,
            preferences: dependencies,
            processor: dependencies,
            store: dependencies,
            reader: dependencies,
            companion: dependencies)

        _ = try await useCases.run.execute(.init(meetingID: fixture.meetingID))

        let state = await dependencies.state()
        XCTAssertEqual(state.events, [
            "load-meeting", "resolve-audio", "prepare", "resolve-audio", "preferences",
            "transcribe-system", "diarize", "release", "apply", "load-meeting",
        ])
    }

    func testPersistedRunRejectsMissingMeetingBeforeAudioOrModels() async {
        let fixture = RefineFixture()
        let dependencies = RefineDependencies(
            audio: fixture.audio,
            systemTranscription: fixture.systemTranscription,
            microphoneTranscription: fixture.microphoneTranscription,
            turns: [])
        let useCases = RefineMeetingUseCases(
            audioFiles: dependencies,
            preferences: dependencies,
            processor: dependencies,
            store: dependencies,
            reader: dependencies,
            companion: dependencies)

        await assertThrows(RefinePersistedMeetingError.meetingNotFound) {
            _ = try await useCases.run.execute(.init(meetingID: fixture.meetingID))
        }

        let state = await dependencies.state()
        XCTAssertEqual(state.events, ["load-meeting"])
    }

    func testRequiredFailuresScheduleReleaseAndNeverProduceDraft() async {
        for failure in [RefineFailure.preparation, .transcription] {
            let fixture = RefineFixture()
            let dependencies = RefineDependencies(
                audio: fixture.audio,
                systemTranscription: fixture.systemTranscription,
                microphoneTranscription: fixture.microphoneTranscription,
                turns: [],
                failures: [failure])

            await assertThrowsDependencyError {
                _ = try await fixture.useCase(dependencies)(fixture.request(dependencies))
            }

            let state = await dependencies.state()
            XCTAssertEqual(state.releaseCount, 1, "failure: \(failure)")
            if failure == .preparation {
                XCTAssertTrue(state.standaloneRuns.isEmpty)
            } else {
                XCTAssertEqual(state.standaloneRuns.map(\.outcome), [.failed])
                XCTAssertTrue(state.standaloneRuns.allSatisfy { $0.metricsJSON == nil })
            }
        }
    }

    func testDiarizationFailureDegradesToHonestUnattributedSystemTranscript() async throws {
        let fixture = RefineFixture()
        let dependencies = RefineDependencies(
            audio: RefineMeetingAudio(system: fixture.audio.system, microphone: nil),
            systemTranscription: fixture.systemTranscription,
            microphoneTranscription: fixture.microphoneTranscription,
            turns: [],
            failures: [.diarization])

        let draft = try await fixture.useCase(dependencies)(fixture.request(dependencies))

        XCTAssertTrue(draft.speakers.isEmpty)
        XCTAssertTrue(draft.segments.allSatisfy { $0.speakerID == nil })
        let state = await dependencies.state()
        XCTAssertEqual(state.releaseCount, 1)
        XCTAssertEqual(draft.generationRun?.outcome, .succeeded)
        XCTAssertTrue(state.standaloneRuns.isEmpty)
    }

    func testCancellationPropagatesAndSchedulesRelease() async throws {
        let fixture = RefineFixture()
        let dependencies = RefineDependencies(
            audio: fixture.audio,
            systemTranscription: fixture.systemTranscription,
            microphoneTranscription: fixture.microphoneTranscription,
            turns: [],
            failures: [.suspendTranscription])
        let task = Task {
            try await fixture.useCase(dependencies)(fixture.request(dependencies))
        }
        await dependencies.waitForTranscriptionStart()

        task.cancel()

        do {
            _ = try await task.value
            XCTFail("a canceled refine must not publish a draft")
        } catch is CancellationError {
            // Expected.
        }
        let state = await dependencies.state()
        XCTAssertEqual(state.releaseCount, 1)
        XCTAssertEqual(state.standaloneRuns.map(\.outcome), [.cancelled])
        XCTAssertNil(state.standaloneRuns.first?.metricsJSON)
    }

    func testDiarizationErrorWhileCancelledPropagatesCancellationInsteadOfDegrading() async throws {
        let fixture = RefineFixture()
        let dependencies = RefineDependencies(
            audio: RefineMeetingAudio(system: fixture.audio.system, microphone: nil),
            systemTranscription: fixture.systemTranscription,
            microphoneTranscription: fixture.microphoneTranscription,
            turns: [],
            failures: [.cancelAndFailDiarization])
        let task = Task {
            try await fixture.useCase(dependencies)(fixture.request(dependencies))
        }
        await dependencies.waitForDiarizationStart()

        task.cancel()
        await dependencies.releaseDiarization()

        do {
            _ = try await task.value
            XCTFail("a diarization error after cancellation must propagate CancellationError")
        } catch is CancellationError {
            // Expected.
        }
        let state = await dependencies.state()
        XCTAssertEqual(state.standaloneRuns.map(\.outcome), [.cancelled])
    }

    func testApplyUsesRevisionFenceAndSkipsUnavailableCompanion() async throws {
        let fixture = RefineFixture()
        let dependencies = RefineDependencies(
            audio: fixture.audio,
            systemTranscription: fixture.systemTranscription,
            microphoneTranscription: fixture.microphoneTranscription,
            turns: [],
            companionAvailable: false)
        let draft = fixture.draft()
        let useCase = ApplyRefinedMeeting(store: dependencies, companion: dependencies)

        let result = try await useCase(fixture.applyRequest(draft, dependencies))

        let state = await dependencies.state()
        XCTAssertEqual(result.transcriptRevision, 5)
        XCTAssertEqual(result.companion, .skipped)
        XCTAssertEqual(state.applied?.expectedTranscriptRevision, 4)
        XCTAssertEqual(state.applied?.language, "es")
        XCTAssertEqual(state.applied?.segments.map(\.text), draft.segments.map(\.text))
        XCTAssertEqual(state.applied?.generationRun?.id, fixture.generationRunID)
        XCTAssertEqual(state.applyProgress, [.applyingTranscript])
        XCTAssertEqual(state.events, ["apply"])
    }

    func testCompletedCompanionRefreshReplacesSnapshotIncludingEmptyResult() async throws {
        let fixture = RefineFixture()
        for cards in [fixture.companionCards, []] {
            let artifacts = cards.map {
                CompanionGenerationArtifact(
                    card: $0,
                    generationRun: fixture.successfulCompanionRun(card: $0))
            }
            let dependencies = RefineDependencies(
                audio: fixture.audio,
                systemTranscription: fixture.systemTranscription,
                microphoneTranscription: fixture.microphoneTranscription,
                turns: [],
                companionAvailable: true,
                companionRefresh: RefineMeetingCompanionRefresh(
                    cards: [],
                    artifacts: artifacts,
                    completed: true))
            let useCase = ApplyRefinedMeeting(store: dependencies, companion: dependencies)

            let result = try await useCase(
                fixture.applyRequest(fixture.draft(), dependencies))

            let state = await dependencies.state()
            XCTAssertEqual(result.companion, .replaced(count: cards.count))
            XCTAssertEqual(state.savedCompanionCards, cards)
            XCTAssertEqual(state.applyProgress, [
                .applyingTranscript, .refreshingCompanion,
            ])
        }
    }

    func testIncompleteCompanionRefreshPreservesPreviousSnapshot() async throws {
        let fixture = RefineFixture()
        let failedRun = fixture.failedCompanionRun()
        let dependencies = RefineDependencies(
            audio: fixture.audio,
            systemTranscription: fixture.systemTranscription,
            microphoneTranscription: fixture.microphoneTranscription,
            turns: [],
            companionAvailable: true,
            companionRefresh: RefineMeetingCompanionRefresh(
                cards: fixture.companionCards,
                terminalRuns: [failedRun],
                completed: false))

        let result = try await ApplyRefinedMeeting(
            store: dependencies,
            companion: dependencies)(fixture.applyRequest(fixture.draft(), dependencies))

        let state = await dependencies.state()
        XCTAssertEqual(result.companion, .preserved)
        XCTAssertNil(state.savedCompanionCards)
        XCTAssertEqual(state.standaloneRuns.last, failedRun)
    }

    func testCompanionPersistenceFailureDoesNotTurnCommittedTranscriptIntoFailure() async throws {
        let fixture = RefineFixture()
        let dependencies = RefineDependencies(
            audio: fixture.audio,
            systemTranscription: fixture.systemTranscription,
            microphoneTranscription: fixture.microphoneTranscription,
            turns: [],
            companionAvailable: true,
            companionRefresh: RefineMeetingCompanionRefresh(
                cards: fixture.companionCards,
                completed: true),
            failures: [.companionPersistence])

        let result = try await ApplyRefinedMeeting(
            store: dependencies,
            companion: dependencies)(fixture.applyRequest(fixture.draft(), dependencies))

        let state = await dependencies.state()
        XCTAssertEqual(result.companion, .persistenceFailed)
        XCTAssertNotNil(state.applied)
    }

    func testEmptyDraftCannotReachStorage() async {
        let fixture = RefineFixture()
        let dependencies = RefineDependencies(
            audio: fixture.audio,
            systemTranscription: fixture.systemTranscription,
            microphoneTranscription: fixture.microphoneTranscription,
            turns: [])
        let empty = RefineDraft(
            sourceTranscriptRevision: 4,
            language: nil,
            speakers: [],
            segments: [],
            oldSegmentCount: 1,
            oldSpeakerCount: 1,
            oldSpeechSeconds: 8,
            meetingSeconds: 12)

        await assertThrows(ApplyRefinedMeetingError.emptyDraft) {
            _ = try await ApplyRefinedMeeting(
                store: dependencies,
                companion: dependencies)(fixture.applyRequest(empty, dependencies))
        }

        let state = await dependencies.state()
        XCTAssertNil(state.applied)
    }

    func testRealStoreApplyIsAtomicRevisionedAndPreservesImmutableSummary() async throws {
        let fixture = RefineFixture()
        let store = try MeetingStore.inMemory()
        try await fixture.seed(store)
        let companion = RefineDependencies(
            audio: fixture.audio,
            systemTranscription: fixture.systemTranscription,
            microphoneTranscription: fixture.microphoneTranscription,
            turns: [],
            companionAvailable: false)

        let result = try await ApplyRefinedMeeting(store: store, companion: companion)(
            ApplyRefinedMeetingRequest(meetingID: fixture.meetingID, draft: fixture.draft()))

        let storedDetail = try await store.detail(fixture.meetingID)
        let detail = try XCTUnwrap(storedDetail)
        XCTAssertEqual(result.transcriptRevision, 5)
        XCTAssertEqual(detail.meeting.transcriptRevision, 5)
        XCTAssertEqual(detail.meeting.language, "es")
        XCTAssertEqual(detail.segments.map(\.text), fixture.draft().segments.map(\.text))
        XCTAssertEqual(detail.speakers.map(\.label), ["S1"])
        let owedNaming = try await store.pendingSpeakerNamingRevision(for: fixture.meetingID)
        XCTAssertEqual(owedNaming, 5, "a refined cast owes a naming pass like any new diarization")
        XCTAssertEqual(detail.summaries.count, 1)
        let runs = try await store.generationRuns(for: fixture.meetingID)
        XCTAssertEqual(runs, [try XCTUnwrap(fixture.draft().generationRun)])
        let linkedRunIDs = try await store.database.read { db in
            try String.fetchAll(
                db,
                sql: "SELECT DISTINCT generationRunID FROM segment "
                    + "WHERE meetingID = ? AND deletedAt IS NULL",
                arguments: [fixture.meetingID.rawValue.uuidString])
        }
        XCTAssertEqual(linkedRunIDs, [fixture.generationRunID.rawValue.uuidString])
        var editedSegment = try XCTUnwrap(detail.segments.first)
        editedSegment.text = "Edited accepted transcript keeps its origin."
        try await store.save([editedSegment])
        let editedSegmentID = editedSegment.id.uuidString
        let retainedRunID = try await store.database.read { db in
            try String.fetchOne(
                db,
                sql: "SELECT generationRunID FROM segment WHERE id = ?",
                arguments: [editedSegmentID])
        }
        XCTAssertEqual(retainedRunID, fixture.generationRunID.rawValue.uuidString)
        let summary = try await store.summary(fixture.meetingID)
        XCTAssertEqual(summary?.draft.markdown, "# Existing")
    }

    func testRefinedCastKeepsTheNameButDropsALinkToAPersonForgottenDuringReview() async throws {
        let fixture = RefineFixture()
        let store = try MeetingStore.inMemory()
        try await fixture.seed(store)
        let base = fixture.draft()
        var speakers = base.speakers
        speakers[0].displayName = "Ana"
        speakers[0].personID = PersonID()
        let draft = RefineDraft(
            sourceTranscriptRevision: base.sourceTranscriptRevision, language: base.language,
            speakers: speakers, segments: base.segments,
            oldSegmentCount: base.oldSegmentCount, oldSpeakerCount: base.oldSpeakerCount,
            oldSpeechSeconds: base.oldSpeechSeconds, meetingSeconds: base.meetingSeconds,
            generationRun: base.generationRun)

        try await store.applyRefinedCast(
            for: fixture.meetingID, expectedTranscriptRevision: 4, language: "es",
            speakers: draft.speakers, segments: draft.segments, generationRun: draft.generationRun)

        let stored = try await store.detail(fixture.meetingID)
        let speaker = try XCTUnwrap(stored?.speakers.first)
        XCTAssertEqual(speaker.displayName, "Ana")
        XCTAssertNil(speaker.personID)
    }

    func testInvalidRefineProvenanceCannotMutateTheAcceptedAggregate() async throws {
        let fixture = RefineFixture()
        let store = try MeetingStore.inMemory()
        try await fixture.seed(store)
        let draft = fixture.draft()
        let timestamp = fixture.startedAt.addingTimeInterval(20)
        let invalidRuns = [
            GenerationRun(
                meetingID: fixture.meetingID,
                kind: .summary,
                providerID: "whisperkit/coreml",
                modelID: "whisper-large-v3-test",
                inputFingerprint: String(repeating: "a", count: 64),
                configJSON: fixture.successfulGenerationRun().configJSON,
                outputLanguage: "es",
                startedAt: timestamp,
                finishedAt: timestamp,
                outcome: .succeeded),
            GenerationRun(
                meetingID: fixture.meetingID,
                kind: .transcript,
                providerID: "whisperkit/coreml",
                modelID: "whisper-large-v3-test",
                inputFingerprint: String(repeating: "b", count: 64),
                configJSON: #"{"sourceTranscriptRevision":3,"workflow":"meeting-refine"}"#,
                outputLanguage: "es",
                startedAt: timestamp,
                finishedAt: timestamp,
                outcome: .succeeded),
            GenerationRun(
                meetingID: fixture.meetingID,
                kind: .transcript,
                providerID: "whisperkit/coreml",
                modelID: "whisper-large-v3-test",
                inputFingerprint: String(repeating: "c", count: 64),
                configJSON: fixture.successfulGenerationRun().configJSON,
                outputLanguage: "en",
                startedAt: timestamp,
                finishedAt: timestamp,
                outcome: .succeeded),
        ]

        for run in invalidRuns {
            do {
                try await store.applyRefinedCast(
                    for: fixture.meetingID,
                    expectedTranscriptRevision: 4,
                    language: "es",
                    speakers: draft.speakers,
                    segments: draft.segments,
                    generationRun: run)
                XCTFail("invalid transcript provenance must not be accepted")
            } catch let error as StorageError {
                guard case .invalidGenerationRun = error else {
                    return XCTFail("unexpected storage error: \(error)")
                }
            }
        }

        let storedDetail = try await store.detail(fixture.meetingID)
        let detail = try XCTUnwrap(storedDetail)
        XCTAssertEqual(detail.meeting.transcriptRevision, 4)
        XCTAssertEqual(detail.meeting.language, "en")
        XCTAssertEqual(detail.segments.map(\.text), ["Original transcript remains intact."])
        let runs = try await store.generationRuns(for: fixture.meetingID)
        XCTAssertTrue(runs.isEmpty)
    }

    func testRefinedCastRejectsRowsOwnedByAnotherMeeting() async throws {
        let fixture = RefineFixture()
        let store = try MeetingStore.inMemory()
        try await fixture.seed(store)
        let draft = fixture.draft()
        let other = Meeting(title: "Other", startedAt: fixture.startedAt)
        let foreignSpeaker = Speaker(meetingID: other.id, label: "S1")
        let foreignSegment = TranscriptSegment(
            meetingID: other.id, channel: .system, text: "Other meeting.", startTime: 0, endTime: 1)
        try await store.save(other)
        try await store.save([foreignSpeaker])
        try await store.save([foreignSegment])
        let stolenSpeaker = Speaker(id: foreignSpeaker.id, meetingID: fixture.meetingID, label: "S9")
        let stolenSegment = TranscriptSegment(
            id: foreignSegment.id, meetingID: fixture.meetingID, channel: .system,
            text: "Stolen row.", startTime: 9, endTime: 10)

        for (speakers, segments) in [
            (draft.speakers + [stolenSpeaker], draft.segments),
            (draft.speakers, draft.segments + [stolenSegment]),
        ] {
            do {
                try await store.applyRefinedCast(
                    for: fixture.meetingID,
                    expectedTranscriptRevision: 4,
                    language: "es",
                    speakers: speakers,
                    segments: segments,
                    generationRun: draft.generationRun)
                XCTFail("a row owned by another meeting must be rejected")
            } catch let error as StorageError {
                guard case .invalidRefinedMeeting = error else {
                    return XCTFail("unexpected storage error: \(error)")
                }
            }
        }

        let stored = try await store.detail(other.id)
        XCTAssertEqual(stored?.segments.map(\.text), ["Other meeting."])
    }

    func testRefinedCastRejectsPunctuationOnlyRowsBeforeMutation() async throws {
        let fixture = RefineFixture()
        let store = try MeetingStore.inMemory()
        try await fixture.seed(store)
        let draft = fixture.draft()
        let punctuation = fixture.segment(
            text: ".",
            language: "es",
            channel: .system,
            start: 9,
            end: 10)

        do {
            try await store.applyRefinedCast(
                for: fixture.meetingID,
                expectedTranscriptRevision: 4,
                language: "es",
                speakers: draft.speakers,
                segments: draft.segments + [punctuation],
                generationRun: draft.generationRun)
            XCTFail("punctuation-only transcript rows must fail closed")
        } catch let error as StorageError {
            guard case .invalidRefinedMeeting = error else {
                return XCTFail("unexpected storage error: \(error)")
            }
        }

        let storedDetail = try await store.detail(fixture.meetingID)
        let detail = try XCTUnwrap(storedDetail)
        XCTAssertEqual(detail.meeting.transcriptRevision, 4)
        XCTAssertEqual(detail.segments.map(\.text), ["Original transcript remains intact."])
    }

    func testStaleDraftRejectsWholeApplyAndPreservesCurrentAggregate() async throws {
        let fixture = RefineFixture()
        let store = try MeetingStore.inMemory()
        try await fixture.seed(store)
        var meeting = fixture.meeting
        meeting.transcriptRevision = 5
        try await store.save(meeting)
        let draft = fixture.draft()

        do {
            try await store.applyRefinedCast(
                for: fixture.meetingID,
                expectedTranscriptRevision: 4,
                language: "es",
                speakers: draft.speakers,
                segments: draft.segments,
                generationRun: draft.generationRun)
            XCTFail("a stale draft must not replace a newer transcript")
        } catch let error as StorageError {
            guard case .staleRefineDraft(_, 4, 5) = error else {
                return XCTFail("unexpected storage error: \(error)")
            }
        }

        let storedDetail = try await store.detail(fixture.meetingID)
        let detail = try XCTUnwrap(storedDetail)
        XCTAssertEqual(detail.meeting.transcriptRevision, 5)
        XCTAssertEqual(detail.meeting.language, "en")
        XCTAssertEqual(detail.segments.map(\.text), ["Original transcript remains intact."])
        XCTAssertEqual(detail.summaries.count, 1)
        let runs = try await store.generationRuns(for: fixture.meetingID)
        XCTAssertTrue(runs.isEmpty)
    }

    func testRefinedCastTransactionRollsBackMetadataAndChildrenOnInsertFailure() async throws {
        let fixture = RefineFixture()
        let store = try MeetingStore.inMemory()
        try await fixture.seed(store)
        let draft = fixture.draft()
        try await store.database.write { db in
            try db.execute(sql: """
                CREATE TRIGGER reject_refined_segment
                BEFORE INSERT ON segment
                WHEN NEW.text LIKE 'Refined%'
                BEGIN
                    SELECT RAISE(ABORT, 'injected refine child failure');
                END
                """)
        }

        do {
            try await store.applyRefinedCast(
                for: fixture.meetingID,
                expectedTranscriptRevision: 4,
                language: "es",
                speakers: draft.speakers,
                segments: draft.segments,
                generationRun: draft.generationRun)
            XCTFail("child failure must reject the entire refined aggregate")
        } catch {
            let storedDetail = try await store.detail(fixture.meetingID)
            let detail = try XCTUnwrap(storedDetail)
            XCTAssertEqual(detail.meeting.transcriptRevision, 4)
            XCTAssertEqual(detail.meeting.language, "en")
            XCTAssertEqual(detail.speakers.map(\.label), ["Original"])
            XCTAssertEqual(detail.segments.map(\.text), ["Original transcript remains intact."])
            XCTAssertEqual(detail.summaries.count, 1)
            let runs = try await store.generationRuns(for: fixture.meetingID)
            XCTAssertTrue(runs.isEmpty)
        }
    }
}

private struct RefineFixture: Sendable {
    let meetingID = MeetingID(
        rawValue: UUID(uuidString: "B2000000-0000-0000-0000-000000000001")!)
    let generationRunID = GenerationRunID(
        rawValue: UUID(uuidString: "B2000000-0000-0000-0000-000000000002")!)
    let startedAt = Date(timeIntervalSince1970: 1_750_100_000)
    let systemURL = URL(fileURLWithPath: "/scratch/Audio/refine/system.caf")
    let microphoneURL = URL(fileURLWithPath: "/scratch/Audio/refine/microphone.caf")

    var meeting: Meeting {
        Meeting(
            id: meetingID,
            title: "Refine fixture",
            startedAt: startedAt,
            endedAt: startedAt.addingTimeInterval(12),
            language: "en",
            audioDirectory: "Audio/refine",
            transcriptRevision: 4)
    }

    var originalSpeaker: Speaker {
        Speaker(meetingID: meetingID, label: "Original")
    }

    var originalSegment: TranscriptSegment {
        TranscriptSegment(
            meetingID: meetingID,
            speakerID: originalSpeaker.id,
            channel: .system,
            text: "Original transcript remains intact.",
            language: "en",
            startTime: 0,
            endTime: 8,
            isFinal: true)
    }

    var audio: RefineMeetingAudio {
        RefineMeetingAudio(
            system: RefineMeetingAudioChannel(
                fileURL: systemURL,
                isSilent: false,
                contentFingerprint: "system-audio-sha"),
            microphone: RefineMeetingAudioChannel(
                fileURL: microphoneURL,
                isSilent: false,
                contentFingerprint: "microphone-audio-sha"))
    }

    var systemTranscription: FileTranscription {
        FileTranscription(
            text: "Revisamos el presupuesto.",
            segments: [
                segment(
                    text: ".", language: "es", channel: .system,
                    start: 0, end: 0.4, confidence: 0.99),
                segment(
                    text: "Revisamos el presupuesto trimestral y aprobamos el lanzamiento.",
                    language: "es",
                    channel: .system,
                    start: 0,
                    end: 5),
            ],
            audioDuration: 12,
            processingTime: 1)
    }

    var microphoneTranscription: FileTranscription {
        FileTranscription(
            text: "Eco. Yo prepararé.",
            segments: [
                segment(
                    text: ".", language: "es", channel: .microphone,
                    start: 0, end: 0.5, confidence: 0.1),
                segment(
                    text: "Revisamos el presupuesto trimestral y aprobamos el lanzamiento.",
                    language: "es", channel: .microphone,
                    start: 0, end: 5),
                segment(
                    text: "Yo prepararé el despliegue mañana por la mañana.",
                    language: "es", channel: .microphone,
                    start: 6, end: 9),
            ],
            audioDuration: 12,
            processingTime: 1)
    }

    var companionCards: [CompanionCard] {
        [
            CompanionCard(
                question: "¿Cuándo sale?",
                answer: "Mañana.",
                kind: .context,
                source: "on-device",
                askedAt: 4),
        ]
    }

    func segment(
        text: String,
        language: String,
        channel: AudioChannel,
        start: TimeInterval,
        end: TimeInterval,
        confidence: Double? = 0.95
    ) -> TranscriptSegment {
        TranscriptSegment(
            meetingID: meetingID,
            channel: channel,
            text: text,
            language: language,
            startTime: start,
            endTime: end,
            confidence: confidence,
            isFinal: true)
    }

    func detail(
        meeting: Meeting? = nil,
        segments: [TranscriptSegment]? = nil
    ) -> MeetingDetail {
        MeetingDetail(
            meeting: meeting ?? self.meeting,
            speakers: [originalSpeaker],
            segments: segments ?? [originalSegment],
            summaries: [])
    }

    func request(_ dependencies: RefineDependencies) -> RefineMeetingRequest {
        RefineMeetingRequest(detail: detail()) { progress in
            await dependencies.record(progress)
        }
    }

    func useCase(
        _ dependencies: RefineDependencies,
        lock: MeetingAudioDirectoryLock = MeetingAudioDirectoryLock()
    ) -> RefineMeeting {
        RefineMeeting(
            audioFiles: dependencies,
            preferences: dependencies,
            processor: dependencies,
            store: dependencies,
            makeGenerationRunID: { generationRunID },
            now: { startedAt.addingTimeInterval(20) },
            lock: lock)
    }

    func draft() -> RefineDraft {
        let speaker = Speaker(meetingID: meetingID, label: "S1")
        return RefineDraft(
            sourceTranscriptRevision: 4,
            language: "es",
            speakers: [speaker],
            segments: [
                TranscriptSegment(
                    meetingID: meetingID,
                    speakerID: speaker.id,
                    channel: .system,
                    text: "Refined transcript is accepted atomically.",
                    language: "es",
                    startTime: 0,
                    endTime: 9,
                    isFinal: true),
            ],
            oldSegmentCount: 1,
            oldSpeakerCount: 1,
            oldSpeechSeconds: 8,
            meetingSeconds: 12,
            generationRun: successfulGenerationRun())
    }

    func successfulGenerationRun() -> GenerationRun {
        let timestamp = startedAt.addingTimeInterval(20)
        return GenerationRun(
            id: generationRunID,
            meetingID: meetingID,
            kind: .transcript,
            providerID: "whisperkit/coreml",
            modelID: "whisper-large-v3-test",
            modelRevision: "test-revision",
            inputFingerprint: String(repeating: "a", count: 64),
            configJSON: #"{"channels":["system"],"languageMode":"automatic","operation":"transcribe","sourceTranscriptRevision":4,"vocabularyCount":0,"workflow":"meeting-refine"}"#,
            outputLanguage: "es",
            startedAt: timestamp,
            finishedAt: timestamp,
            outcome: .succeeded,
            metricsJSON: #"{"outputUTF8Bytes":42,"segmentCount":1,"speechMilliseconds":9000}"#)
    }

    func successfulCompanionRun(card: CompanionCard) -> GenerationRun {
        let timestamp = startedAt.addingTimeInterval(card.askedAt)
        return GenerationRun(
            meetingID: meetingID,
            kind: .companion,
            providerID: "foundation-models",
            modelID: "system-language-model",
            inputFingerprint: String(repeating: "b", count: 64),
            configJSON: #"{"operation":"classify-and-answer","sourceTranscriptRevision":5,"workflow":"post-refine"}"#,
            outputLanguage: "es",
            startedAt: timestamp,
            finishedAt: timestamp.addingTimeInterval(1),
            outcome: .succeeded,
            metricsJSON: #"{"answerUTF8Bytes":8,"questionUTF8Bytes":16}"#)
    }

    func failedCompanionRun() -> GenerationRun {
        let timestamp = startedAt.addingTimeInterval(30)
        return GenerationRun(
            meetingID: meetingID,
            kind: .companion,
            providerID: "foundation-models",
            modelID: "system-language-model",
            inputFingerprint: String(repeating: "c", count: 64),
            configJSON: #"{"operation":"classify-and-answer","sourceTranscriptRevision":5,"workflow":"post-refine"}"#,
            outputLanguage: "es",
            startedAt: timestamp,
            finishedAt: timestamp.addingTimeInterval(1),
            outcome: .failed)
    }

    func applyRequest(
        _ draft: RefineDraft,
        _ dependencies: RefineDependencies
    ) -> ApplyRefinedMeetingRequest {
        ApplyRefinedMeetingRequest(meetingID: meetingID, draft: draft) { progress in
            await dependencies.record(progress)
        }
    }

    func seed(_ store: MeetingStore) async throws {
        try await store.save(meeting)
        try await store.save([originalSpeaker])
        try await store.save([originalSegment])
        _ = try await store.saveSummary(SummaryDraft(
            meetingID: meetingID,
            recipeID: Recipe.general.id,
            language: "en",
            markdown: "# Existing",
            actionItems: []))
    }
}

private actor RecordingSpeakerNaming: PostCaptureSpeakerNaming {
    private(set) var calls: [MeetingID] = []
    private let onName: @Sendable () async -> Void

    init(onName: @escaping @Sendable () async -> Void = {}) {
        self.onName = onName
    }

    func nameSpeakersBeforeSummary(_ meetingID: MeetingID) async -> SpeakerNamingDeferral? {
        calls.append(meetingID)
        await onName()
        return nil
    }

    func resumeSpeakerNamingIfPending(_ meetingID: MeetingID) async -> SpeakerNamingDeferral? { nil }
}

private enum RefineFailure: Hashable, Sendable {
    case preparation
    case transcription
    case suspendTranscription
    case diarization
    case cancelAndFailDiarization
    case apply
    case companionPersistence
}

private actor WaiterEnded {
    private(set) var value = false
    func mark() { value = true }
}

private struct RefineDependencyError: Error {}

private struct AppliedRefine: Sendable {
    let meetingID: MeetingID
    let expectedTranscriptRevision: Int
    let language: String?
    let speakers: [Speaker]
    let segments: [TranscriptSegment]
    let generationRun: GenerationRun?
}

private struct RefineDependencyState: Sendable {
    let events: [String]
    let progress: [RefineMeetingProgress]
    let applyProgress: [ApplyRefinedMeetingProgress]
    let languageHints: [String?]
    let vocabularies: [[String]]
    let releaseCount: Int
    let applied: AppliedRefine?
    let savedCompanionCards: [CompanionCard]?
    let standaloneRuns: [GenerationRun]
}

private actor RefineDependencies:
    RefineMeetingAudioFiles,
    RefineMeetingPreferences,
    RefineMeetingProcessor,
    RefineMeetingStore,
    RefineMeetingCompanion,
    PersistedMeetingRefineReading
{
    private let preferences: RefineMeetingPreferencesSnapshot
    private let audio: RefineMeetingAudio
    private let systemTranscription: FileTranscription
    private let microphoneTranscription: FileTranscription
    private let turns: [SpeakerTurn]
    private let echoProfile: MicrophoneEchoProfile?
    private let companionAvailable: Bool
    private let companionRefresh: RefineMeetingCompanionRefresh
    private let failures: Set<RefineFailure>
    private var persistedDetail: MeetingDetail?
    private var events: [String] = []
    private var progressEvents: [RefineMeetingProgress] = []
    private var applyProgressEvents: [ApplyRefinedMeetingProgress] = []
    private var languageHints: [String?] = []
    private var vocabularies: [[String]] = []
    private var releaseCount = 0
    private var applied: AppliedRefine?
    private var savedCompanionCards: [CompanionCard]?
    private var standaloneRuns: [GenerationRun] = []
    private var transcriptionStarted = false
    private var transcriptionWaiters: [CheckedContinuation<Void, Never>] = []
    private var diarizationStarted = false
    private var diarizationWaiters: [CheckedContinuation<Void, Never>] = []
    private var diarizationRelease: CheckedContinuation<Void, Never>?

    init(
        preferences: RefineMeetingPreferencesSnapshot = .init(
            transcriptLanguage: .automatic,
            vocabulary: []),
        audio: RefineMeetingAudio,
        systemTranscription: FileTranscription,
        microphoneTranscription: FileTranscription,
        turns: [SpeakerTurn],
        echoProfile: MicrophoneEchoProfile? = nil,
        companionAvailable: Bool = false,
        companionRefresh: RefineMeetingCompanionRefresh = .init(
            cards: [],
            completed: true),
        failures: Set<RefineFailure> = [],
        persistedDetail: MeetingDetail? = nil
    ) {
        self.preferences = preferences
        self.audio = audio
        self.systemTranscription = systemTranscription
        self.microphoneTranscription = microphoneTranscription
        self.turns = turns
        self.echoProfile = echoProfile
        self.companionAvailable = companionAvailable
        self.companionRefresh = companionRefresh
        self.failures = failures
        self.persistedDetail = persistedDetail
    }

    func record(_ progress: RefineMeetingProgress) {
        progressEvents.append(progress)
    }

    func record(_ progress: ApplyRefinedMeetingProgress) {
        applyProgressEvents.append(progress)
    }

    func resolveRefineAudio(
        _ relativeDirectory: String,
        meetingID: MeetingID
    ) -> RefineMeetingAudio {
        events.append("resolve-audio")
        return audio
    }

    func resolveExternalRefineAudio(
        _ fileURL: URL,
        meetingID: MeetingID
    ) -> RefineMeetingAudio {
        _ = fileURL
        _ = meetingID
        events.append("resolve-external-audio")
        return audio
    }

    func setPersistedDetail(_ detail: MeetingDetail) {
        persistedDetail = detail
    }

    func persistedMeetingDetail(_ meetingID: MeetingID) -> MeetingDetail? {
        _ = meetingID
        events.append("load-meeting")
        return persistedDetail
    }

    func refineMeetingPreferences() -> RefineMeetingPreferencesSnapshot {
        events.append("preferences")
        return preferences
    }

    func prepare(progress: @escaping RefineMeetingProgressHandler) async throws {
        events.append("prepare")
        if failures.contains(.preparation) { throw RefineDependencyError() }
        await progress(.preparingWhisper(size: "1.6 GB", percent: 42))
    }

    func transcriptionProvider() -> RefineMeetingTranscriptionProvider {
        RefineMeetingTranscriptionProvider(
            providerID: "whisperkit/coreml",
            modelID: "whisper-large-v3-test",
            modelRevision: "test-revision")
    }

    func transcribe(
        fileURL: URL,
        hints: TranscriptionHints,
        channel: AudioChannel
    ) async throws -> FileTranscription {
        events.append("transcribe-\(channel.rawValue)")
        languageHints.append(hints.language)
        vocabularies.append(hints.vocabulary)
        transcriptionStarted = true
        let waiters = transcriptionWaiters
        transcriptionWaiters.removeAll()
        waiters.forEach { $0.resume() }
        if failures.contains(.transcription) { throw RefineDependencyError() }
        if failures.contains(.suspendTranscription) {
            try await Task.sleep(for: .seconds(60))
        }
        return channel == .system ? systemTranscription : microphoneTranscription
    }

    func diarize(fileURL: URL) async throws -> [SpeakerTurn] {
        events.append("diarize")
        diarizationStarted = true
        let waiters = diarizationWaiters
        diarizationWaiters.removeAll()
        waiters.forEach { $0.resume() }
        if failures.contains(.cancelAndFailDiarization) {
            await withCheckedContinuation { continuation in
                diarizationRelease = continuation
            }
            throw RefineDependencyError()
        }
        if failures.contains(.diarization) { throw RefineDependencyError() }
        return turns
    }

    func waitForDiarizationStart() async {
        if diarizationStarted { return }
        await withCheckedContinuation { continuation in
            diarizationWaiters.append(continuation)
        }
    }

    func releaseDiarization() {
        let release = diarizationRelease
        diarizationRelease = nil
        release?.resume()
    }

    func microphoneEchoProfile(microphone: URL, system: URL) -> MicrophoneEchoProfile? {
        echoProfile
    }

    func scheduleIdleRelease() {
        events.append("release")
        releaseCount += 1
    }

    func installRefinedCast(
        meetingID: MeetingID,
        expectedTranscriptRevision: Int,
        language: String?,
        speakers: [Speaker],
        segments: [TranscriptSegment],
        generationRun: GenerationRun?
    ) throws {
        events.append("apply")
        if failures.contains(.apply) { throw RefineDependencyError() }
        applied = AppliedRefine(
            meetingID: meetingID,
            expectedTranscriptRevision: expectedTranscriptRevision,
            language: language,
            speakers: speakers,
            segments: segments,
            generationRun: generationRun)
    }

    func saveRefineGenerationRun(_ run: GenerationRun) throws {
        // Mirrors GRDB, which refuses a write under a cancelled caller task.
        try Task.checkCancellation()
        events.append("save-generation-run")
        standaloneRuns.append(run)
    }

    func saveRefinedCompanionGenerationRun(
        _ run: GenerationRun,
        sourceTranscriptRevision: Int
    ) {
        events.append("save-companion-generation-run")
        standaloneRuns.append(run)
    }

    func replaceRefinedCompanionCards(
        _ cards: [CompanionCard],
        generated artifacts: [CompanionGenerationArtifact],
        for meetingID: MeetingID
    ) throws {
        events.append("save-companion")
        if failures.contains(.companionPersistence) { throw RefineDependencyError() }
        savedCompanionCards = cards + artifacts.map(\.card)
    }

    func isRefreshAvailable() -> Bool { companionAvailable }

    func refresh(
        segments: [TranscriptSegment],
        meetingID: MeetingID,
        transcriptRevision: Int
    ) -> RefineMeetingCompanionRefresh {
        events.append("refresh-companion")
        return companionRefresh
    }

    func waitForTranscriptionStart() async {
        if transcriptionStarted { return }
        await withCheckedContinuation { transcriptionWaiters.append($0) }
    }

    func state() -> RefineDependencyState {
        RefineDependencyState(
            events: events,
            progress: progressEvents,
            applyProgress: applyProgressEvents,
            languageHints: languageHints,
            vocabularies: vocabularies,
            releaseCount: releaseCount,
            applied: applied,
            savedCompanionCards: savedCompanionCards,
            standaloneRuns: standaloneRuns)
    }
}

private func assertThrows<T: Error & Equatable>(
    _ expected: T,
    operation: () async throws -> Void,
    file: StaticString = #filePath,
    line: UInt = #line
) async {
    do {
        try await operation()
        XCTFail("expected \(expected)", file: file, line: line)
    } catch let error as T {
        XCTAssertEqual(error, expected, file: file, line: line)
    } catch {
        XCTFail("unexpected error: \(error)", file: file, line: line)
    }
}

private func assertThrowsDependencyError(
    operation: () async throws -> Void,
    file: StaticString = #filePath,
    line: UInt = #line
) async {
    do {
        try await operation()
        XCTFail("expected dependency error", file: file, line: line)
    } catch is RefineDependencyError {
        // Expected.
    } catch {
        XCTFail("unexpected error: \(error)", file: file, line: line)
    }
}
