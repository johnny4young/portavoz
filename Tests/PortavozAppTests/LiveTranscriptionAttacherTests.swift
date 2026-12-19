import ApplicationKit
import Foundation
import os
import PortavozCore
@testable import TranscriptionKit
import XCTest

@testable import portavoz_app
@testable import PortavozTestSupport

final class LiveTranscriptionAttacherTests: XCTestCase {
    func testColdModelHotAttachesToNewestContextAndKeepsRecoveryRequired() async throws {
        let probe = LiveTranscriptionProbe()
        let attacher = makeAttacher(probe: probe, initialAvailable: false, capacity: 2)
        for index in 0..<5 {
            attacher.feeds.yield(chunk(at: index))
        }

        await attacher.recordingDidStart(
            loader: {
                LiveTranscriptionRuntime(
                    engine: EchoLiveTranscriptionEngine(),
                    completion: { probe.recordRuntimeFinish() })
            })

        try await waitUntil {
            probe.events == [.preparing, .available] && probe.captionTimes.count == 2
        }
        let requiresRecovery = await attacher.finish()

        XCTAssertTrue(requiresRecovery, "audio before hot attachment still needs durable recovery")
        XCTAssertEqual(probe.events, [.preparing, .available])
        XCTAssertEqual(probe.captionTimes, [3, 4])
        XCTAssertEqual(probe.runtimeFinishCount, 1)
    }

    func testResidentModelStartsAvailableWithoutRecovery() async throws {
        let probe = LiveTranscriptionProbe()
        let recorder = ResourceWorkloadEventRecorder()
        let attacher = makeAttacher(
            probe: probe,
            initialAvailable: true,
            capacity: 2,
            telemetry: ResourceWorkloadTelemetry(receiver: recorder.receive))

        await attacher.recordingDidStart(
            loader: { throw LiveTranscriptionTestFailure.unexpectedLoad })
        attacher.feeds.yield(chunk(at: 1))

        try await waitUntil { probe.captionTimes == [1] }
        let requiresRecovery = await attacher.finish()

        XCTAssertFalse(requiresRecovery)
        XCTAssertEqual(probe.events, [.available])
        XCTAssertEqual(probe.runtimeFinishCount, 1)
        guard case .started(let started) = recorder.events.first,
              case .finished(let finished, let outcome) = recorder.events.last
        else {
            return XCTFail("Expected one matched live-transcription interval")
        }
        XCTAssertEqual(recorder.events.count, 2)
        XCTAssertEqual(started, finished)
        XCTAssertEqual(
            started.descriptor,
            ResourceWorkloadDescriptor(
                workloadClass: .liveInteractive,
                kind: .liveTranscription,
                operation: .execute))
        XCTAssertEqual(outcome, .completed)
    }

    /// The engine's final flush is the likeliest place for a live-lane failure,
    /// and it happens after `finish()` clears `active`. If that failure does
    /// not raise recovery, Stop sees partial captions with no flag, enqueues
    /// only diarization over them, and commits the meeting as complete with
    /// the tail of the conversation missing — while the audio still has it.
    func testFailureWhileDrainingAtStopStillRequiresRecovery() async throws {
        let probe = LiveTranscriptionProbe()
        let attacher = LiveTranscriptionAttacher(
            channels: [.microphone],
            hints: TranscriptionHints(meetingID: MeetingID()),
            callbacks: StartRecordingLiveCallbacks(
                caption: { probe.record(caption: $0) },
                liveTranscription: { probe.record(event: $0) }),
            initialRuntime: LiveTranscriptionRuntime(
                engine: FinalFlushFailingEngine(),
                completion: { probe.recordRuntimeFinish() }),
            capacityPerChannel: 2,
            telemetry: .disabled)

        await attacher.recordingDidStart(
            loader: { throw LiveTranscriptionTestFailure.unexpectedLoad })
        attacher.feeds.yield(chunk(at: 1))
        try await waitUntil { probe.captionTimes == [1] }

        // The failure surfaces only as the stream closes inside finish().
        let requiresRecovery = await attacher.finish()

        XCTAssertTrue(
            requiresRecovery,
            "a live-lane failure at Stop must force durable re-transcription")
        XCTAssertFalse(
            probe.events.contains(.failed),
            "the caption UI is already gone, so it must not be notified")
    }

    func testDeferredLoadFailureIsVisibleAndFallsBackToDurableTranscript() async throws {
        let probe = LiveTranscriptionProbe()
        let attacher = makeAttacher(probe: probe, initialAvailable: false, capacity: 2)

        await attacher.recordingDidStart(
            loader: { throw LiveTranscriptionTestFailure.loadFailed })

        try await waitUntil { probe.events == [.preparing, .failed] }
        let requiresRecovery = await attacher.finish()
        XCTAssertTrue(requiresRecovery)
        XCTAssertEqual(probe.runtimeFinishCount, 0)
    }

    func testAppleRangeRevisionsCarryPreviewMarkerBeforeCorrectedFinal() async throws {
        guard #available(macOS 26.0, *) else {
            throw XCTSkip("SpeechAnalyzerLiveEngine requires macOS 26+")
        }
        for (localeID, volatile, corrected) in [
            ("en_US", "We have two items", "We had two items"),
            ("es_ES", "Tenemos dos puntos", "Teníamos dos puntos")
        ] {
            let probe = LiveTranscriptionProbe()
            let (segments, continuation) = AsyncThrowingStream.makeStream(
                of: TranscriptSegment.self)
            let engine = SpeechAnalyzerLiveEngine(locale: Locale(identifier: localeID)) { _, _ in
                segments
            }
            let meetingID = MeetingID()
            let attacher = LiveTranscriptionAttacher(
                channels: [.microphone],
                hints: TranscriptionHints(meetingID: meetingID),
                callbacks: StartRecordingLiveCallbacks(
                    caption: { probe.record(caption: $0) },
                    liveTranscription: { probe.record(event: $0) }),
                initialRuntime: LiveTranscriptionRuntime(
                    engine: engine,
                    completion: { probe.recordRuntimeFinish() }))
            await attacher.recordingDidStart(
                loader: { throw LiveTranscriptionTestFailure.unexpectedLoad })
            continuation.yield(TranscriptSegment(
                meetingID: meetingID, channel: .microphone, text: volatile,
                startTime: 0, endTime: 1, isFinal: false))
            continuation.yield(TranscriptSegment(
                meetingID: meetingID, channel: .microphone, text: corrected,
                startTime: 0, endTime: 1, isFinal: true))
            try await waitUntil { probe.captionTexts == [volatile, corrected] }
            XCTAssertEqual(probe.captionModes, [.rangeRevision, .rangeRevision])
            continuation.finish()
            let needsRecovery = await attacher.finish()
            XCTAssertFalse(needsRecovery)
            XCTAssertEqual(probe.runtimeFinishCount, 1)
        }
    }

    func testAppleSystemFeedCannotBeMisattributedToMicrophone() async throws {
        guard #available(macOS 26.0, *) else {
            throw XCTSkip("SpeechAnalyzerLiveEngine requires macOS 26+")
        }
        let probe = LiveTranscriptionProbe()
        let (segments, continuation) = AsyncThrowingStream.makeStream(
            of: TranscriptSegment.self)
        let engine = SpeechAnalyzerLiveEngine(locale: Locale(identifier: "es_ES")) { _, _ in
            segments
        }
        let meetingID = MeetingID()
        let attacher = LiveTranscriptionAttacher(
            channels: [.system], hints: TranscriptionHints(meetingID: meetingID),
            callbacks: StartRecordingLiveCallbacks(
                caption: { probe.record(caption: $0) },
                liveTranscription: { probe.record(event: $0) }),
            initialRuntime: LiveTranscriptionRuntime(engine: engine, completion: {}))
        await attacher.recordingDidStart(
            loader: { throw LiveTranscriptionTestFailure.unexpectedLoad })
        continuation.yield(TranscriptSegment(
            meetingID: meetingID, channel: .microphone,
            text: "La otra persona habló", startTime: 0, endTime: 1,
            isFinal: true))
        try await waitUntil { probe.captionTexts == ["La otra persona habló"] }
        continuation.finish()
        let needsRecovery = await attacher.finish()
        XCTAssertFalse(needsRecovery)
        XCTAssertEqual(probe.captionChannels, [.system])
        XCTAssertEqual(probe.captionModes, [.rangeRevision])
    }

    func testAppleOverlappingMeetingFinalsForceDurableRecovery() async throws {
        guard #available(macOS 26.0, *) else {
            throw XCTSkip("SpeechAnalyzerLiveEngine requires macOS 26+")
        }
        let probe = LiveTranscriptionProbe()
        let (segments, continuation) = AsyncThrowingStream.makeStream(
            of: TranscriptSegment.self)
        let engine = SpeechAnalyzerLiveEngine(locale: Locale(identifier: "en_US")) { _, _ in
            segments
        }
        let meetingID = MeetingID()
        let attacher = LiveTranscriptionAttacher(
            channels: [.microphone],
            hints: TranscriptionHints(meetingID: meetingID),
            callbacks: StartRecordingLiveCallbacks(
                caption: { probe.record(caption: $0) },
                liveTranscription: { probe.record(event: $0) }),
            initialRuntime: LiveTranscriptionRuntime(
                engine: engine,
                completion: { probe.recordRuntimeFinish() }))
        await attacher.recordingDidStart(
            loader: { throw LiveTranscriptionTestFailure.unexpectedLoad })
        continuation.yield(TranscriptSegment(
            meetingID: meetingID, channel: .microphone, text: "Do not send",
            startTime: 0, endTime: 1, isFinal: true))
        try await waitUntil { probe.captionTexts == ["Do not send"] }
        continuation.yield(TranscriptSegment(
            meetingID: meetingID, channel: .microphone, text: "Send",
            startTime: 0.5, endTime: 1.5, isFinal: true))
        try await waitUntil { probe.events.contains(.failed) }
        continuation.finish()
        let needsRecovery = await attacher.finish()
        XCTAssertTrue(needsRecovery)
        XCTAssertEqual(probe.captionTexts, ["Do not send"])
        XCTAssertEqual(probe.runtimeFinishCount, 1)
    }

    func testRuntimeCompletingAfterStopIsRelinquishedWithoutAttaching() async throws {
        let probe = LiveTranscriptionProbe()
        let loader = DeferredLiveTranscriptionLoader()
        let attacher = makeAttacher(
            probe: probe,
            initialAvailable: false,
            capacity: 2)

        await attacher.recordingDidStart(loader: {
            try await loader.runtime(probe: probe)
        })
        let requiresRecovery = await attacher.finish()
        loader.complete()

        try await waitUntil { probe.runtimeFinishCount == 1 }
        XCTAssertTrue(requiresRecovery)
        XCTAssertEqual(probe.events, [.preparing])
        XCTAssertTrue(probe.captionTimes.isEmpty)
    }

    func testPaddingBurstEvictionRemapsCaptionsWithoutForcingRecovery() async throws {
        let probe = LiveTranscriptionProbe()
        let attacher = makeAttacher(probe: probe, initialAvailable: true, capacity: 2)
        // Yield 5 padding chunks followed by 1 real chunk BEFORE recordingDidStart attaches,
        // so all 4 evicted chunks are pure padding (isPadding == true).
        for index in 0..<5 {
            attacher.feeds.yield(AudioChunk(
                channel: .microphone,
                samples: [0],
                sampleRate: 16_000,
                timestamp: TimeInterval(index),
                isPadding: true))
        }
        attacher.feeds.yield(AudioChunk(
            channel: .microphone,
            samples: [0.5],
            sampleRate: 16_000,
            timestamp: 20.0,
            isPadding: false))

        await attacher.recordingDidStart(
            loader: { throw LiveTranscriptionTestFailure.unexpectedLoad })
        try await waitUntil { probe.captionTimes.count == 2 }
        let requiresRecovery = await attacher.finish()

        XCTAssertFalse(requiresRecovery, "evicting pure padding chunks must not force durable recovery")
        XCTAssertEqual(probe.captionTimes, [4.0, 20.0])
    }

    func testRealAudioEvictionForcesRecoveryAndRemapsSurvivingCaptions() async throws {
        let probe = LiveTranscriptionProbe()
        let attacher = makeAttacher(probe: probe, initialAvailable: true, capacity: 2)
        // Yield 4 real chunks into a 2-slot buffer -> 2 real chunks evicted.
        for index in 0..<4 {
            attacher.feeds.yield(chunk(at: index))
        }

        await attacher.recordingDidStart(
            loader: { throw LiveTranscriptionTestFailure.unexpectedLoad })
        try await waitUntil { probe.captionTimes.count == 2 }
        let requiresRecovery = await attacher.finish()

        XCTAssertTrue(requiresRecovery, "evicting real audio must force durable recovery")
        XCTAssertEqual(probe.captionTimes, [2.0, 3.0])
    }

    func testSlowAttachedEngineLeavesBacklogInTheBoundedFeed() async throws {
        let probe = LiveTranscriptionProbe()
        let gate = OSAllocatedUnfairLock(initialState: false)
        let attacher = LiveTranscriptionAttacher(
            channels: [.microphone],
            hints: TranscriptionHints(meetingID: MeetingID()),
            callbacks: StartRecordingLiveCallbacks(
                caption: { probe.record(caption: $0) },
                liveTranscription: { probe.record(event: $0) }),
            initialRuntime: LiveTranscriptionRuntime(
                engine: GatedLiveTranscriptionEngine(gate: gate),
                completion: { probe.recordRuntimeFinish() }),
            capacityPerChannel: 2)
        await attacher.recordingDidStart(
            loader: { throw LiveTranscriptionTestFailure.unexpectedLoad })
        // Paced yields give any eager drain time to empty the feed between chunks.
        for index in 0..<8 {
            attacher.feeds.yield(chunk(at: index))
            try await Task.sleep(for: .milliseconds(10))
        }
        gate.withLock { $0 = true }
        let requiresRecovery = await attacher.finish()

        XCTAssertGreaterThan(attacher.feeds.dropCounts(for: .microphone).realAudio, 0)
        XCTAssertTrue(requiresRecovery, "audio the engine never saw must force durable recovery")
    }

    private func makeAttacher(
        probe: LiveTranscriptionProbe,
        initialAvailable: Bool,
        capacity: Int,
        telemetry: ResourceWorkloadTelemetry = .disabled
    ) -> LiveTranscriptionAttacher {
        LiveTranscriptionAttacher(
            channels: [.microphone],
            hints: TranscriptionHints(meetingID: MeetingID()),
            callbacks: StartRecordingLiveCallbacks(
                caption: { probe.record(caption: $0) },
                liveTranscription: { probe.record(event: $0) }),
            initialRuntime: initialAvailable
                ? LiveTranscriptionRuntime(
                    engine: EchoLiveTranscriptionEngine(),
                    completion: { probe.recordRuntimeFinish() })
                : nil,
            capacityPerChannel: capacity,
            telemetry: telemetry)
    }

    private func chunk(at index: Int) -> AudioChunk {
        AudioChunk(
            channel: .microphone,
            samples: [Float(index)],
            sampleRate: 16_000,
            timestamp: TimeInterval(index))
    }

    private func waitUntil(
        timeout: Duration = .seconds(2),
        condition: @escaping @Sendable () -> Bool
    ) async throws {
        let clock = ContinuousClock()
        let deadline = clock.now.advanced(by: timeout)
        while !condition() {
            guard clock.now < deadline else {
                return XCTFail("timed out waiting for live transcription state")
            }
            try await Task.sleep(for: .milliseconds(10))
        }
    }
}

@MainActor
final class LiveTranslationStateTests: XCTestCase {
    func testChangingTargetCannotReuseTranslationsFromThePreviousLanguage() async {
        let controller = RecordingController()
        let segmentID = UUID()
        let unsupportedID = UUID()
        controller.translationTarget = "es"
        let pair = LiveTranslationPair(source: "en", target: "es")
        controller.beginLiveTranslationPair(pair)
        controller.translationDownloadApproved = true
        controller.translations[segmentID] = "Presupuesto aprobado"
        controller.markUnsupportedLiveTranslationRows(Set([unsupportedID]), for: pair)

        controller.translationTarget = "en"

        XCTAssertTrue(controller.translations.isEmpty)
        XCTAssertTrue(controller.liveTranslationHandledIDs.isEmpty)
        XCTAssertNil(controller.translationSource)
        XCTAssertFalse(controller.translationDownloadApproved)
        XCTAssertEqual(controller.translationState, .waitingForTranscript)
    }

    func testChangingSourceLaneRequiresFreshDownloadConsent() async {
        let controller = RecordingController()
        controller.translationTarget = "en"
        controller.beginLiveTranslationPair(LiveTranslationPair(source: "es", target: "en"))
        controller.translationDownloadApproved = true

        controller.beginLiveTranslationPair(LiveTranslationPair(source: "fr", target: "en"))

        XCTAssertEqual(controller.translationSource, "fr")
        XCTAssertFalse(controller.translationDownloadApproved)
    }

    func testDisablingTranslationClearsStateAndRenderedRows() async {
        let controller = RecordingController()
        controller.translationTarget = "es"
        controller.translations[UUID()] = "Texto"
        controller.updateLiveTranslationState(.failed)

        controller.translationTarget = nil

        XCTAssertTrue(controller.translations.isEmpty)
        XCTAssertEqual(controller.translationState, .off)
    }

    func testCanceledPreviousTargetCannotPublishLateTranslationsOrState() async {
        let controller = RecordingController()
        let segmentID = UUID()
        controller.translationTarget = "es"
        let stalePair = LiveTranslationPair(source: "en", target: "es")
        controller.beginLiveTranslationPair(stalePair)
        controller.translationTarget = "en"

        XCTAssertFalse(controller.storeLiveTranslations(
            [segmentID: "Respuesta antigua"],
            sourceTexts: [segmentID: "Old source"],
            for: stalePair))
        controller.updateLiveTranslationState(.active, for: stalePair)

        XCTAssertTrue(controller.translations.isEmpty)
        XCTAssertEqual(controller.translationState, .waitingForTranscript)
    }

    func testCanceledPreviousSourceCannotPublishIntoNewPairWithSameTarget() async {
        let controller = RecordingController()
        let segmentID = UUID()
        controller.translationTarget = "en"
        let stalePair = LiveTranslationPair(source: "es", target: "en")
        controller.beginLiveTranslationPair(stalePair)
        controller.beginLiveTranslationPair(LiveTranslationPair(source: "fr", target: "en"))

        XCTAssertFalse(controller.storeLiveTranslations(
            [segmentID: "Stale Spanish result"],
            sourceTexts: [segmentID: "Fuente anterior"],
            for: stalePair))
        controller.updateLiveTranslationState(.active, for: stalePair)

        XCTAssertTrue(controller.translations.isEmpty)
        XCTAssertEqual(controller.translationSource, "fr")
        XCTAssertEqual(controller.translationState, .waitingForTranscript)
    }

    func testVisibleTranslationStatesDescribeAutomaticFailureRetry() async {
        XCTAssertEqual(
            LiveTranslationState.waitingForTranscript.statusMessageKey,
            "Live translation will start as soon as captions are available.")
        XCTAssertEqual(
            LiveTranslationState.unsupported.statusMessageKey,
            "Apple Translation does not support this language pair on this Mac.")
        XCTAssertEqual(
            LiveTranslationState.partiallyUnsupported.statusMessageKey,
            "Some captions stay in their original language because Apple Translation does not support their language pair on this Mac.")
        XCTAssertEqual(
            LiveTranslationState.failed.statusMessageKey,
            "Live translation paused after an error. Retrying automatically…")
        XCTAssertNil(LiveTranslationState.active.statusMessageKey)
    }

    func testWaitingTranslationStatusYieldsToTerminalCaptionFailure() async {
        XCTAssertTrue(LiveTranslationState.waitingForTranscript.shouldPresentStatus(
            liveTranscriptState: .preparing))
        XCTAssertFalse(LiveTranslationState.waitingForTranscript.shouldPresentStatus(
            liveTranscriptState: .failed))
        XCTAssertTrue(LiveTranslationState.unsupported.shouldPresentStatus(
            liveTranscriptState: .failed))
        XCTAssertTrue(LiveTranslationState.partiallyUnsupported.shouldPresentStatus(
            liveTranscriptState: .available))
        XCTAssertTrue(LiveTranslationState.failed.shouldPresentStatus(
            liveTranscriptState: .failed))
        XCTAssertFalse(LiveTranslationState.active.shouldPresentStatus(
            liveTranscriptState: .available))
    }

    func testUnsupportedLaneRemainsVisibleAfterAnotherLaneSucceeds() async {
        let controller = RecordingController()
        controller.translationTarget = "en"
        let unsupportedPair = LiveTranslationPair(source: "zu", target: "en")
        controller.beginLiveTranslationPair(unsupportedPair)
        let unsupportedID = UUID()

        controller.markUnsupportedLiveTranslationRows(
            Set([unsupportedID]),
            for: unsupportedPair)

        XCTAssertTrue(controller.liveTranslationHandledIDs.contains(unsupportedID))
        XCTAssertEqual(controller.translationState, .partiallyUnsupported)

        let supportedPair = LiveTranslationPair(source: "es", target: "en")
        controller.beginLiveTranslationPair(supportedPair)
        controller.updateLiveTranslationState(.active, for: supportedPair)

        XCTAssertEqual(controller.translationState, .partiallyUnsupported)
    }
}

final class LiveTranslationReliabilityPolicyTests: XCTestCase {
    func testAssetReadinessNeverReusesConsentAcrossStates() {
        XCTAssertEqual(
            LiveTranslationAssetPolicy.action(
                readiness: .installed,
                downloadApproved: false,
                preparedInThisLane: false),
            .translate)
        XCTAssertEqual(
            LiveTranslationAssetPolicy.action(
                readiness: .downloadable,
                downloadApproved: false,
                preparedInThisLane: false),
            .requestDownloadConsent)
        XCTAssertEqual(
            LiveTranslationAssetPolicy.action(
                readiness: .downloadable,
                downloadApproved: true,
                preparedInThisLane: false),
            .prepareAssets)
        XCTAssertEqual(
            LiveTranslationAssetPolicy.action(
                readiness: .downloadable,
                downloadApproved: false,
                preparedInThisLane: true),
            .translate)
        XCTAssertEqual(
            LiveTranslationAssetPolicy.action(
                readiness: .unsupported,
                downloadApproved: true,
                preparedInThisLane: true),
            .passthroughUnsupported)
    }

    func testOfflineRetryBackoffIsDeterministicAndBounded() {
        XCTAssertEqual(
            (1...7).map(LiveTranslationRetryPolicy.delayMilliseconds),
            [1_000, 2_000, 4_000, 8_000, 8_000, 8_000, 8_000])
        XCTAssertEqual(
            LiveTranslationRetryPolicy.delayMilliseconds(afterFailure: 100),
            LiveTranslationRetryPolicy.maximumDelayMilliseconds)
    }

    func testAnswerDroppedBecauseTheCaptionGrewIsNotABatchFailure() {
        let id = UUID()
        let meetingID = MeetingID()
        let requested = "Esta fila sigue creciendo"
        let grown = segment(
            id: id,
            meetingID: meetingID,
            text: requested + " y ahora tiene más contexto",
            language: "es")

        XCTAssertEqual(
            LiveTranslationBatchOutcome.finished(
                requestedSourceTexts: [id: requested],
                storedIDs: [],
                currentSegments: [grown]),
            .completed)
        XCTAssertEqual(
            LiveTranslationBatchOutcome.finished(
                requestedSourceTexts: [id: requested],
                storedIDs: [],
                currentSegments: [segment(id: id, meetingID: meetingID, text: requested, language: "es")]),
            .partial)
    }

    func testExactSourceRevisionOwnsEachPublishedTranslation() {
        let id = UUID()
        let meetingID = MeetingID()
        let original = segment(
            id: id,
            meetingID: meetingID,
            text: "Esta fila sigue creciendo",
            language: "es")
        let pair = LiveTranslationPair(source: "es", target: "en")

        let exact = LiveTranslationResultAdmission.admit(
            values: [id: "This row is still growing"],
            sourceTexts: [id: original.text],
            currentSegments: [original],
            pair: pair)
        XCTAssertEqual(exact.values[id], "This row is still growing")

        let grown = segment(
            id: id,
            meetingID: meetingID,
            text: "Esta fila sigue creciendo y ahora tiene más contexto",
            language: "es")
        let stale = LiveTranslationResultAdmission.admit(
            values: [id: "This row is still growing"],
            sourceTexts: [id: original.text],
            currentSegments: [grown],
            pair: pair)
        XCTAssertTrue(stale.values.isEmpty)
        XCTAssertTrue(stale.sourceTexts.isEmpty)
    }

    func testRemovedWrongLanguageAndEmptyResponsesFailClosed() {
        let id = UUID()
        let meetingID = MeetingID()
        let english = segment(
            id: id,
            meetingID: meetingID,
            text: "This row was relabeled as English.",
            language: "en")
        let pair = LiveTranslationPair(source: "es", target: "en")

        for current in [[], [english]] {
            let result = LiveTranslationResultAdmission.admit(
                values: [id: "   "],
                sourceTexts: [id: english.text],
                currentSegments: current,
                pair: pair)
            XCTAssertTrue(result.values.isEmpty)
        }
    }

    func testDuplicateCurrentIdentityCannotPublishOrTrap() {
        let id = UUID()
        let meetingID = MeetingID()
        let original = segment(
            id: id,
            meetingID: meetingID,
            text: "Esta fila tiene una identidad duplicada.",
            language: "es")
        let duplicate = segment(
            id: id,
            meetingID: meetingID,
            text: "Esta revisión no debe ganar silenciosamente.",
            language: "es")

        let result = LiveTranslationResultAdmission.admit(
            values: [id: "This row has a duplicate identity."],
            sourceTexts: [id: original.text],
            currentSegments: [original, duplicate],
            pair: LiveTranslationPair(source: "es", target: "en"))

        XCTAssertTrue(result.values.isEmpty)
        XCTAssertTrue(result.sourceTexts.isEmpty)
    }

    private func segment(
        id: UUID,
        meetingID: MeetingID,
        text: String,
        language: String
    ) -> TranscriptSegment {
        TranscriptSegment(
            id: id,
            meetingID: meetingID,
            channel: .system,
            text: text,
            language: language,
            startTime: 0,
            endTime: 1,
            isFinal: true)
    }
}

final class LiveTranslationRoutingTests: XCTestCase {
    /// Why the translation loop must survive an idle lull: after everything
    /// in a lane is translated, the next caption in the SAME language
    /// reproduces the SAME pair — and an identical pair builds an identical
    /// `TranslationSession.Configuration`, which SwiftUI does not treat as a
    /// change. Nothing would restart a loop that returned when it went idle.
    func testCaptionAfterAnIdleLullReproducesTheSameLaneInsteadOfANewOne() throws {
        let first = segment(
            text: "La primera intervención ya fue traducida.",
            language: "es",
            start: 0)
        let open = segment(text: "Fila abierta.", language: "es", start: 2)

        let idlePair = LiveTranslationRouting.nextPair(
            segments: [first, open],
            translatedSourceTexts: [first.id: first.text],
            unsupportedIDs: [],
            target: "en")
        XCTAssertNil(idlePair, "a fully translated lane has nothing pending")

        let afterLull = segment(
            text: "Una intervención nueva llega después de la pausa.",
            language: "es",
            start: 4)
        let resumed = try XCTUnwrap(LiveTranslationRouting.nextPair(
            segments: [first, afterLull, open],
            translatedSourceTexts: [first.id: first.text],
            unsupportedIDs: [],
            target: "en"))

        XCTAssertEqual(resumed, LiveTranslationPair(source: "es", target: "en"))
        XCTAssertEqual(
            LiveTranslationRouting.pendingRows(
                segments: [first, afterLull, open],
                translatedSourceTexts: [first.id: first.text],
                unsupportedIDs: [],
                pair: resumed
            ).map(\.id),
            [afterLull.id],
            "the resumed lane must carry the post-lull row")
    }

    func testMixedMeetingRoutesOnlyClosedTurnsThatDifferFromTarget() throws {
        let spanish = segment(
            text: "Esta intervención permanece en español.",
            language: "es",
            start: 0)
        let english = segment(
            text: "This contribution remains in English.",
            language: "en",
            start: 2)
        let open = segment(
            text: "La fila más reciente todavía está creciendo.",
            language: "es",
            start: 4)
        let segments = [spanish, english, open]

        let pair = try XCTUnwrap(LiveTranslationRouting.nextPair(
            segments: segments,
            translatedSourceTexts: [:],
            unsupportedIDs: [],
            target: "en"))
        let pending = LiveTranslationRouting.pendingRows(
            segments: segments,
            translatedSourceTexts: [:],
            unsupportedIDs: [],
            pair: pair)

        XCTAssertEqual(pair, LiveTranslationPair(source: "es", target: "en"))
        XCTAssertEqual(pending.map(\.id), [spanish.id, open.id])
    }

    func testTargetLanguageRowsRemainOriginalWithoutBlockingTheNextSourceLane() throws {
        let english = segment(
            text: "This contribution remains in English.",
            language: "en-US",
            start: 0)
        let french = segment(
            text: "Cette intervention reste en français.",
            language: "fr",
            start: 2)
        let open = segment(
            text: "This newest row is still open.",
            language: "en",
            start: 4)

        let pair = try XCTUnwrap(LiveTranslationRouting.nextPair(
            segments: [english, french, open],
            translatedSourceTexts: [:],
            unsupportedIDs: [],
            target: "en"))

        XCTAssertEqual(pair, LiveTranslationPair(source: "fr", target: "en"))
    }

    func testUnknownLongRowUsesDeterministicLocalDetection() {
        let unknown = segment(
            text: "This row has enough evidence for local language detection.",
            language: nil,
            start: 0)
        let open = segment(text: "Newest open row.", language: nil, start: 2)

        let pair = LiveTranslationRouting.nextPair(
            segments: [unknown, open],
            translatedSourceTexts: [:],
            unsupportedIDs: [],
            target: "es",
            detector: { _ in "en" })

        XCTAssertEqual(pair, LiveTranslationPair(source: "en", target: "es"))
    }

    func testShortUnknownRowNeverGuessesOrRequestsFrameworkAutoDetection() {
        let short = segment(text: "Thanks.", language: nil, start: 0)
        let open = segment(text: "Open.", language: nil, start: 2)
        var detectorCalls = 0

        let pair = LiveTranslationRouting.nextPair(
            segments: [short, open],
            translatedSourceTexts: [:],
            unsupportedIDs: [],
            target: "en",
            detector: { _ in
                detectorCalls += 1
                return "es"
            })

        XCTAssertNil(pair)
        XCTAssertEqual(detectorCalls, 0)
    }

    func testHandledUnsupportedLaneDoesNotBlockLaterSupportedLanguage() throws {
        let unsupported = segment(
            text: "Lokhu kungumbhalo ongasekelwa ukuhumusha.",
            language: "zu",
            start: 0)
        let spanish = segment(
            text: "Esta intervención posterior sí puede traducirse.",
            language: "es",
            start: 2)
        let open = segment(
            text: "This newest row is still open.",
            language: "en",
            start: 4)
        let segments = [unsupported, spanish, open]

        let first = try XCTUnwrap(LiveTranslationRouting.nextPair(
            segments: segments,
            translatedSourceTexts: [:],
            unsupportedIDs: [],
            target: "en"))
        let next = try XCTUnwrap(LiveTranslationRouting.nextPair(
            segments: segments,
            translatedSourceTexts: [:],
            unsupportedIDs: [unsupported.id],
            target: "en"))

        XCTAssertEqual(first, LiveTranslationPair(source: "zu", target: "en"))
        XCTAssertEqual(next, LiveTranslationPair(source: "es", target: "en"))
    }

    func testLateUnsupportedRowPinsRoutingUntilMarked() throws {
        // Chronological routing pins nextPair to the oldest unmarked row.
        // A same-language row that closes after the lane's one-shot marking
        // would therefore starve every later supported lane — which is why
        // the unsupported lane stays resident and keeps marking arrivals
        // until routing moves on (D128).
        let first = segment(
            text: "Lokhu kungumbhalo ongasekelwa ukuhumusha.",
            language: "zu",
            start: 0)
        let late = segment(
            text: "Lo mugqa ulandela owokuqala ngolimi olufanayo.",
            language: "zu",
            start: 2)
        let spanish = segment(
            text: "Esta intervención posterior sí puede traducirse.",
            language: "es",
            start: 4)
        let segments = [first, late, spanish]

        let pinned = try XCTUnwrap(LiveTranslationRouting.nextPair(
            segments: segments,
            translatedSourceTexts: [:],
            unsupportedIDs: [first.id],
            target: "en"))
        let advanced = try XCTUnwrap(LiveTranslationRouting.nextPair(
            segments: segments,
            translatedSourceTexts: [:],
            unsupportedIDs: [first.id, late.id],
            target: "en"))

        XCTAssertEqual(pinned, LiveTranslationPair(source: "zu", target: "en"))
        XCTAssertEqual(advanced, LiveTranslationPair(source: "es", target: "en"))
    }

    func testGrowingOpenTurnTranslatesBeforeAnotherSpeakerClosesIt() throws {
        let open = segment(
            text: "Esta intervención larga debe traducirse mientras sigo hablando.",
            language: "es",
            start: 0)

        let pair = try XCTUnwrap(LiveTranslationRouting.nextPair(
            segments: [open],
            translatedSourceTexts: [:],
            unsupportedIDs: [],
            target: "en"))
        let pending = LiveTranslationRouting.pendingRows(
            segments: [open],
            translatedSourceTexts: [:],
            unsupportedIDs: [],
            pair: pair)

        XCTAssertEqual(pair, LiveTranslationPair(source: "es", target: "en"))
        XCTAssertEqual(pending.map(\.id), [open.id])
    }

    func testGrowingOpenTurnRefreshesOnlyAfterMeaningfulGrowth() throws {
        let open = segment(
            text: "Esta intervención larga ya tiene una traducción parcial",
            language: "es",
            start: 0)
        let pair = LiveTranslationPair(source: "es", target: "en")

        XCTAssertTrue(LiveTranslationRouting.pendingRows(
            segments: [open],
            translatedSourceTexts: [open.id: "Esta intervención larga"],
            unsupportedIDs: [],
            pair: pair).count == 1)
        XCTAssertTrue(LiveTranslationRouting.pendingRows(
            segments: [open],
            translatedSourceTexts: [
                open.id: "Esta intervención larga ya tiene una traducción"
            ],
            unsupportedIDs: [],
            pair: pair).isEmpty)
    }

    func testTranslationWorkIsDrainedInSmallChronologicalBatches() throws {
        let spanish = (0..<12).map { index in
            segment(
                text: "Intervención española número \(index) con evidencia suficiente.",
                language: "es",
                start: TimeInterval(index))
        }
        let open = segment(
            text: "This target-language row stays open.",
            language: "en",
            start: 20)
        let segments = spanish + [open]
        let pair = LiveTranslationPair(source: "es", target: "en")

        let first = LiveTranslationRouting.pendingRows(
            segments: segments,
            translatedSourceTexts: [:],
            unsupportedIDs: [],
            pair: pair)
        let completed = Dictionary(uniqueKeysWithValues: first.map {
            ($0.id, $0.text)
        })
        let second = LiveTranslationRouting.pendingRows(
            segments: segments,
            translatedSourceTexts: completed,
            unsupportedIDs: [],
            pair: pair)

        XCTAssertEqual(first.count, LiveTranslationWorkPolicy.maximumBatchSize)
        XCTAssertEqual(first.map(\.id), Array(spanish.prefix(8)).map(\.id))
        XCTAssertEqual(second.map(\.id), Array(spanish.dropFirst(8)).map(\.id))
    }

    func testLiveLookbackHasAnExplicitRecentRowLimit() throws {
        let spanish = (0..<70).map { index in
            segment(
                text: "Intervención reciente número \(index) en español.",
                language: "es",
                start: TimeInterval(index))
        }
        let open = segment(
            text: "This target-language row stays open.",
            language: "en",
            start: 80)
        let segments = spanish + [open]
        let pair = try XCTUnwrap(LiveTranslationRouting.nextPair(
            segments: segments,
            translatedSourceTexts: [:],
            unsupportedIDs: [],
            target: "en"))
        let pending = LiveTranslationRouting.pendingRows(
            segments: segments,
            translatedSourceTexts: [:],
            unsupportedIDs: [],
            pair: pair)

        let firstEligibleIndex =
            segments.count - LiveTranslationWorkPolicy.recentRowLimit
        XCTAssertEqual(pair, LiveTranslationPair(source: "es", target: "en"))
        XCTAssertEqual(pending.first?.id, segments[firstEligibleIndex].id)
    }

    private func segment(
        text: String,
        language: String?,
        start: TimeInterval
    ) -> TranscriptSegment {
        TranscriptSegment(
            meetingID: MeetingID(),
            channel: .system,
            text: text,
            language: language,
            startTime: start,
            endTime: start + 1,
            isFinal: true)
    }
}

final class TranscriptFocusVisualPolicyTests: XCTestCase {
    func testLiveScrollYieldsForEveryUserOwnedPhaseButNotRecentering() {

        XCTAssertTrue(
            TranscriptFollowOwnershipPolicy.shouldYieldFollow(
                mode: .live,
                for: .tracking))
        XCTAssertTrue(
            TranscriptFollowOwnershipPolicy.shouldYieldFollow(
                mode: .live,
                for: .interacting))
        XCTAssertTrue(
            TranscriptFollowOwnershipPolicy.shouldYieldFollow(
                mode: .live,
                for: .decelerating))
        XCTAssertFalse(
            TranscriptFollowOwnershipPolicy.shouldYieldFollow(
                mode: .live,
                for: .idle))
        XCTAssertFalse(
            TranscriptFollowOwnershipPolicy.shouldYieldFollow(
                mode: .live,
                for: .animating))
        XCTAssertFalse(
            TranscriptFollowOwnershipPolicy.shouldYieldFollow(
                mode: .playback,
                for: .tracking))
    }

    func testPlaybackAlwaysFollowsWhileLiveHonorsReaderOwnership() {
        XCTAssertTrue(
            TranscriptFollowOwnershipPolicy.followsActiveLine(
                mode: .playback,
                isFollowingLive: false))
        XCTAssertTrue(
            TranscriptFollowOwnershipPolicy.followsActiveLine(
                mode: .live,
                isFollowingLive: true))
        XCTAssertFalse(
            TranscriptFollowOwnershipPolicy.followsActiveLine(
                mode: .live,
                isFollowingLive: false))
    }

    func testTheNewestLiveLineStaysAtFullInk() {
        XCTAssertEqual(TranscriptFocusVisualPolicy.opacity(distance: 10), 1, accuracy: 0.001)
    }

    func testOlderLiveLinesDimStepByStepDownToTheReadableFloor() {
        let lines = [52, 104, 156, 400].map { TranscriptFocusVisualPolicy.opacity(distance: CGFloat($0)) }
        XCTAssertEqual(lines, lines.sorted(by: >), "each line further up is dimmer")
        XCTAssertLessThan(lines[0], 1)
        XCTAssertEqual(lines[3], TranscriptFocusVisualPolicy.liveFloor, accuracy: 0.001)
        XCTAssertGreaterThanOrEqual(lines.min() ?? 0, 0.6, "ink at the floor keeps 4.5:1 on paper")
    }

    func testNothingFadesWithoutALiveFocusLine() {
        XCTAssertEqual(TranscriptFocusVisualPolicy.opacity(distance: nil), 1)
    }

    func testRollingSummaryIdentityCursorAdmitsNewDiarizationSplitPiece() {
        let meetingID = MeetingID()
        let originalID = UUID()
        let retainedPiece = TranscriptSegment(
            id: originalID,
            meetingID: meetingID,
            channel: .system,
            text: "first voice",
            startTime: 0,
            endTime: 1,
            isFinal: true)
        let newPiece = TranscriptSegment(
            meetingID: meetingID,
            channel: .system,
            text: "second voice",
            startTime: 1,
            endTime: 2,
            isFinal: true)
        let open = TranscriptSegment(
            meetingID: meetingID,
            channel: .system,
            text: "still growing",
            startTime: 2,
            endTime: 3)

        let window = LiveSummaryWindowPolicy.unsummarizedClosedRows(
            [retainedPiece, newPiece, open],
            summarizedIDs: [originalID])

        XCTAssertEqual(window.map(\.id), [newPiece.id])
    }
}

@MainActor
final class RecordingSystemCaptureHealthPresentationTests: XCTestCase {
    func testOnlyProlongedRecoverableOutageSuggestsCallMayHaveEnded() async {
        XCTAssertTrue(
            RecordingSystemCaptureHealth.stalled(secondsWithoutFrames: 120)
                .shouldSuggestStop)
        XCTAssertFalse(RecordingSystemCaptureHealth.failed.shouldSuggestStop)
    }

    func testCompactHUDDistinguishesTerminalFailureFromRecoverableInterruption() async {
        XCTAssertEqual(
            RecordingSystemCaptureHealth.stalled(secondsWithoutFrames: 8)
                .compactStatusMessageKey,
            "Remote audio interrupted")
        XCTAssertEqual(
            RecordingSystemCaptureHealth.failed.compactStatusMessageKey,
            "Remote audio capture failed. Stop and start a new recording to avoid losing the call.")
    }
}

private enum LiveTranscriptionTestFailure: Error {
    case loadFailed
    case unexpectedLoad
}

private final class LiveTranscriptionProbe: @unchecked Sendable {
    private let lock = NSLock()
    private var storedEvents: [StartRecordingLiveTranscriptionEvent] = []
    private var storedCaptionTimes: [TimeInterval] = []
    private var storedCaptionTexts: [String] = []
    private var storedCaptionModes: [LiveTranscriptUpdateMode?] = []
    private var storedCaptionChannels: [AudioChannel] = []
    private var storedRuntimeFinishCount = 0

    var events: [StartRecordingLiveTranscriptionEvent] {
        lock.withLock { storedEvents }
    }

    var captionTimes: [TimeInterval] {
        lock.withLock { storedCaptionTimes.sorted() }
    }

    var captionTexts: [String] {
        lock.withLock { storedCaptionTexts }
    }

    var captionModes: [LiveTranscriptUpdateMode?] {
        lock.withLock { storedCaptionModes }
    }

    var captionChannels: [AudioChannel] {
        lock.withLock { storedCaptionChannels }
    }

    var runtimeFinishCount: Int {
        lock.withLock { storedRuntimeFinishCount }
    }

    func record(event: StartRecordingLiveTranscriptionEvent) {
        lock.withLock { storedEvents.append(event) }
    }

    func record(caption: TranscriptSegment) {
        lock.withLock {
            storedCaptionTimes.append(caption.startTime)
            storedCaptionTexts.append(caption.text)
            storedCaptionModes.append(caption.liveUpdateMode)
            storedCaptionChannels.append(caption.channel)
        }
    }

    func recordRuntimeFinish() {
        lock.withLock { storedRuntimeFinishCount += 1 }
    }
}

private final class DeferredLiveTranscriptionLoader: @unchecked Sendable {
    private let lock = NSLock()
    private var continuation: CheckedContinuation<Void, Never>?
    private var completed = false

    func runtime(
        probe: LiveTranscriptionProbe
    ) async throws -> LiveTranscriptionRuntime {
        await withCheckedContinuation { continuation in
            lock.withLock {
                if completed {
                    continuation.resume()
                } else {
                    self.continuation = continuation
                }
            }
        }
        return LiveTranscriptionRuntime(
            engine: EchoLiveTranscriptionEngine(),
            completion: { probe.recordRuntimeFinish() })
    }

    func complete() {
        let continuation = lock.withLock {
            completed = true
            defer { self.continuation = nil }
            return self.continuation
        }
        continuation?.resume()
    }
}

/// Emits captions and then fails when the audio stream closes — the engine's
/// final flush, which is exactly when `finish()` has already cleared `active`.
private struct FinalFlushFailingEngine: TranscriptionEngine {
    let descriptor = EngineDescriptor(
        id: "test-final-flush-failure",
        displayName: "Test final-flush failure",
        realTimeFactor: 0,
        runsOnDevice: true,
        approximateMemoryMB: 0)

    func transcribe(
        _ audio: AsyncStream<AudioChunk>,
        hints: TranscriptionHints
    ) -> AsyncThrowingStream<TranscriptSegment, Error> {
        AsyncThrowingStream { continuation in
            let task = Task {
                var fedSeconds: TimeInterval = 0
                for await chunk in audio {
                    let start = fedSeconds
                    fedSeconds += chunk.duration
                    continuation.yield(TranscriptSegment(
                        meetingID: hints.meetingID ?? MeetingID(),
                        channel: chunk.channel,
                        text: "chunk \(Int(chunk.timestamp))",
                        startTime: start,
                        endTime: start + 0.1,
                        isFinal: true))
                }
                continuation.finish(throwing: LiveTranscriptionTestFailure.loadFailed)
            }
            continuation.onTermination = { _ in task.cancel() }
        }
    }
}

/// Reads nothing until the gate opens, like an engine busy decoding.
private struct GatedLiveTranscriptionEngine: TranscriptionEngine {
    let gate: OSAllocatedUnfairLock<Bool>
    let descriptor = EngineDescriptor(
        id: "test-gated-live",
        displayName: "Test gated live",
        realTimeFactor: 0,
        runsOnDevice: true,
        approximateMemoryMB: 0)

    func transcribe(
        _ audio: AsyncStream<AudioChunk>,
        hints: TranscriptionHints
    ) -> AsyncThrowingStream<TranscriptSegment, Error> {
        AsyncThrowingStream { continuation in
            let task = Task {
                while !gate.withLock({ $0 }) {
                    try? await Task.sleep(for: .milliseconds(5))
                }
                for await _ in audio {}
                continuation.finish()
            }
            continuation.onTermination = { _ in task.cancel() }
        }
    }
}

private struct EchoLiveTranscriptionEngine: TranscriptionEngine {
    let descriptor = EngineDescriptor(
        id: "test-live",
        displayName: "Test live",
        realTimeFactor: 0,
        runsOnDevice: true,
        approximateMemoryMB: 0)

    func transcribe(
        _ audio: AsyncStream<AudioChunk>,
        hints: TranscriptionHints
    ) -> AsyncThrowingStream<TranscriptSegment, Error> {
        AsyncThrowingStream { continuation in
            let task = Task {
                var fedSeconds: TimeInterval = 0
                for await chunk in audio {
                    let start = fedSeconds
                    fedSeconds += chunk.duration
                    continuation.yield(TranscriptSegment(
                        meetingID: hints.meetingID ?? MeetingID(),
                        channel: chunk.channel,
                        text: "chunk \(Int(chunk.timestamp))",
                        startTime: start,
                        endTime: start + 0.1,
                        isFinal: true))
                }
                continuation.finish()
            }
            continuation.onTermination = { _ in task.cancel() }
        }
    }
}
