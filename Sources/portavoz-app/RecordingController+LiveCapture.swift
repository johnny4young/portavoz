import ApplicationKit
import DiarizationKit
import Foundation
import PortavozCore
import TranscriptionKit

extension RecordingController {
    var translationNeedsDownload: Bool { translationState == .needsDownload }
    var liveTranscriptDeferred: Bool { liveTranscriptState == .preparing }

    func receiveLiveCaption(_ segment: TranscriptSegment) {
        meetingID = segment.meetingID
        // Digital silence on a system tap can make a model invent speech.
        if segment.channel == .system, systemAudioMissing {
            speechVolatileByChannel.removeValue(forKey: .system)
            return
        }
        if segment.liveUpdateMode == .tokenPreview, segment.text.isEmpty {
            speechVolatileByChannel.removeValue(forKey: segment.channel)
            return
        }
        if segment.liveUpdateMode == .tokenDelta || segment.liveUpdateMode == .tokenContinuation,
           speechVolatileByChannel[segment.channel]?.liveUpdateMode == .tokenPreview {
            speechVolatileByChannel.removeValue(forKey: segment.channel)
        }
        // Barely used/far-field mic channels produce stray low-confidence text.
        // Committed tokens that continue an open row are speech, not isolated junk.
        let continuesRow = segment.liveUpdateMode == .tokenContinuation
            || (segment.liveUpdateMode == .tokenDelta && coalescer.extendsOpenRow(segment, in: captions))
        if segment.channel == .microphone, !continuesRow,
            TranscriptNoiseFilter.isLikelyNoise(
                text: segment.text,
                confidence: segment.confidence,
                allowsTokenFragments: segment.liveUpdateMode == .tokenDelta
                    || segment.liveUpdateMode == .tokenContinuation
                    || segment.liveUpdateMode == .tokenPreview) {
            speechVolatileByChannel.removeValue(forKey: .microphone)
            return
        }
        if segment.liveUpdateMode == .tokenPreview {
            speechVolatileByChannel[segment.channel] = segment
            return
        }
        if segment.liveUpdateMode == .rangeRevision,
           !RecordingSpeechPreview.admit(segment, into: &speechVolatileByChannel) {
            return
        }
        let previousCount = captions.count
        let previousTailID = captions.last?.id
        let earliestInvalidated = coalescer.apply(segment, to: &captions)
        reconcileLiveConsumersAfterCaptionUpdate(
            earliestInvalidated: earliestInvalidated,
            previousCount: previousCount,
            previousTailID: previousTailID)
        interviewAssist.observe(captions: captions)
        services?.liveAssistUITestFixture?.receiveCaption(in: self)
        services?.liveAssistUITestFixture?.receiveLiveVoice(in: self)
        detectClosedRow()
        armTurnEndpointDeadline()
        liveTranslationWakeHub.signal()
        scheduleLiveWindowSyncIfNeeded()
    }

    /// Keeps live translation, rolling summary, and live speaker labels aligned
    /// when microphone-echo replacement removes the tail row or reopens and
    /// extends the preceding remote row (D545).
    private func reconcileLiveConsumersAfterCaptionUpdate(
        earliestInvalidated: Int?,
        previousCount: Int,
        previousTailID: UUID?
    ) {
        var removedEchoTail = false
        if let previousTailID, captions.last?.id != previousTailID,
           !captions.contains(where: { $0.id == previousTailID }) {
            removedEchoTail = true
            translations.removeValue(forKey: previousTailID)
            translatedSourceTexts.removeValue(forKey: previousTailID)
            unsupportedTranslationRowIDs.remove(previousTailID)
            summarizedCaptionIDs.remove(previousTailID)
            liveSpeakerLabels.removeValue(forKey: previousTailID)
        }
        guard let earliestInvalidated,
              earliestInvalidated < previousCount,
              captions.indices.contains(earliestInvalidated)
        else {
            if removedEchoTail {
                invalidateLiveSummarySource()
            }
            return
        }
        let mutatedID = captions[earliestInvalidated].id
        unsupportedTranslationRowIDs.remove(mutatedID)
        let wasSummarized = summarizedCaptionIDs.remove(mutatedID) != nil
        if removedEchoTail || wasSummarized {
            invalidateLiveSummarySource()
        }
    }

    func applyRecordingLevels(_ snapshot: RecordingLevelSnapshot) {
        if let level = snapshot.microphoneLevel {
            micLevel = level
        }
        let microphone = snapshot.microphonePresentation(muted: micMuted)
        liveVoices.setYouSpeaking(microphone.isSpeaking)
        if micLevelLow != microphone.isLow {
            micLevelLow = microphone.isLow
        }
        hasSystemLevelSamples = snapshot.hasSystemSamples
        if systemAudioMissing != snapshot.systemAudioIsMissing {
            systemAudioMissing = snapshot.systemAudioIsMissing
            if systemAudioMissing {
                speechVolatileByChannel.removeValue(forKey: .system)
            }
        }
        if suggestsGlobalCapture != snapshot.suggestsGlobalCapture {
            suggestsGlobalCapture = snapshot.suggestsGlobalCapture
        }
        if systemAudioClipping != snapshot.systemAudioIsClipping {
            systemAudioClipping = snapshot.systemAudioIsClipping
        }
        updateCallEnd(snapshot.callEnd)
        if liveTranscriptState == .available {
            startLiveDiarizationIfReady()
        }
    }

    func receiveLiveTranscription(_ event: StartRecordingLiveTranscriptionEvent) {
        switch event {
        case .preparing:
            liveTranscriptState = .preparing
            if translationTarget != nil { translationState = .waitingForTranscript }
        case .available:
            liveTranscriptState = .available
            if translationTarget != nil, translationState == .waitingForTranscript {
                translationState = .ready
            }
            startLiveDiarizationIfReady()
        case .failed:
            liveTranscriptState = .failed
            speechVolatileByChannel = [:]
            if translationTarget != nil { translationState = .waitingForTranscript }
            liveDiarizerFeed?.finish()
        }
    }

    func startLiveDiarizationIfReady() {
        guard phase == .recording,
              hasSystemLevelSamples,
              liveDiarizerTask == nil,
              let stream = liveDiarizerStream,
              let session
        else { return }
        liveDiarizerStream = nil
        startLiveDiarization(consuming: stream, session: session)
    }

    /// Loads a session-dedicated diarizer and consumes system-channel audio in
    /// 10 s windows. Inference runs on the diarizer's own actor (~14 MB models,
    /// milliseconds per window — never competes with Parakeet's live lane); the
    /// loop body only mutates state on the MainActor. On load failure the feed
    /// is finished so a meeting's worth of chunks never buffers for nothing.
    private func startLiveDiarization(
        consuming stream: AsyncStream<AudioChunk>,
        session: any StartRecordingSession
    ) {
        liveDiarizerTask = Task { [weak self] in
            guard let self else { return }
            let voiceprint = await session.voiceprint()
            guard
                let services = self.services,
                let runtime = try? await services.acquireDiarizationRuntime(
                    workloadClass: .liveInteractive)
            else {
                self.liveDiarizerFeed?.finish()
                return
            }
            defer {
                _ = services.finishDiarizationRuntime(runtime)
                services.scheduleRecordingEnginesRelease()
            }
            let diarizer = services.makeDiarizer(
                from: runtime,
                voiceprint: voiceprint)
            do {
                for try await turn in diarizer.diarize(stream) {
                    self.receiveLiveSpeakerTurn(turn)
                }
            } catch {
                // Live hints are best-effort; the batch pass at stop is the truth.
            }
        }
    }

    func captureHealthCallback() -> @Sendable (RecordingCaptureHealthEvent) -> Void {
        let generation = captureHealthGeneration
        return { [weak self] event in
            Task { @MainActor in
                guard self?.captureHealthGeneration == generation else { return }
                self?.receiveCaptureHealth(event)
            }
        }
    }

    func receiveCaptureHealth(_ event: RecordingCaptureHealthEvent) {
        switch event.channel {
        case .microphone:
            if case .streamFailed = event { liveVoices.setYouSpeaking(false) }
            if case .diskFull = event { liveVoices.setYouSpeaking(false) }
            applyCaptureHealth(
                event,
                to: &microphoneCaptureHealth,
                clearTask: &microphoneRecoveryNoticeTask
            ) { [weak self] in
                guard self?.microphoneCaptureHealth == .recovered else { return }
                self?.microphoneCaptureHealth = .healthy
            }
        case .system:
            applyCaptureHealth(
                event,
                to: &systemCaptureHealth,
                clearTask: &systemRecoveryNoticeTask
            ) { [weak self] in
                guard self?.systemCaptureHealth == .recovered else { return }
                self?.systemCaptureHealth = .healthy
            }
        case .room:
            return
        }
    }

    private func applyCaptureHealth(
        _ event: RecordingCaptureHealthEvent,
        to health: inout RecordingSystemCaptureHealth,
        clearTask: inout Task<Void, Never>?,
        clearRecovered: @escaping @MainActor () -> Void
    ) {
        // A retired channel cannot revive; only a disk-full cause may refine a generic failure.
        if health == .diskFull { return }
        if health == .failed {
            if case .diskFull = event {
                health = .diskFull
                diskFullDetected = true
            }
            return
        }
        clearTask?.cancel()
        switch event {
        case .stalled(_, let secondsWithoutFrames):
            health = .stalled(secondsWithoutFrames: secondsWithoutFrames)
        case .neverStarted:
            // Observational diagnostic only: keep live HUD state unchanged.
            break
        case .recoveryRequested(_, let attempt, let secondsWithoutFrames):
            health = .recovering(
                attempt: attempt,
                secondsWithoutFrames: secondsWithoutFrames)
        case .recovered:
            health = .recovered
            clearTask = Task { @MainActor in
                try? await Task.sleep(for: .seconds(5))
                guard !Task.isCancelled else { return }
                clearRecovered()
            }
        case .streamFailed:
            health = .failed
        case .diskFull:
            health = .diskFull
            diskFullDetected = true
        }
    }

    /// The user says the call is still on; ask again only after the remote
    /// side is heard and then goes quiet again.
    func keepRecordingAfterCallEnded() {
        levelRelay?.keepRecording()
        updateCallEnd(.listening)
    }

    func updateCallEnd(_ next: CallEndDetector.State) {
        guard callEnd != next else { return }
        let wasAsking = if case .asking = callEnd { true } else { false }
        callEnd = next
        switch next {
        case .asking(let secondsUntilStop):
            if !wasAsking, phase == .recording {
                AppCallEndedNotification.post(
                    secondsUntilStop: secondsUntilStop, sessionID: meetingID.rawValue)
            }
        case .listening:
            if wasAsking { AppCallEndedNotification.withdraw() }
        case .stopping:
            AppCallEndedNotification.withdraw()
            guard phase == .recording, let services else { return }
            Task { await stop(services: services) }
        }
    }

    func resetCaptureHealthAndDiskSpace() {
        stopDiskSpaceMonitoring()
        micLevel = 0
        micLevelLow = false
        hasSystemLevelSamples = false
        systemAudioMissing = false
        suggestsGlobalCapture = false
        systemAudioClipping = false
        systemCaptureHealth = .healthy
        microphoneCaptureHealth = .healthy
        diskFullDetected = false
        lowDiskSpaceMinutes = nil
        captureHealthGeneration = UUID()
        systemRecoveryNoticeTask?.cancel()
        systemRecoveryNoticeTask = nil
        microphoneRecoveryNoticeTask?.cancel()
        microphoneRecoveryNoticeTask = nil
    }
}

// MARK: - Live user actions during a recording

extension RecordingController {
    /// Mute/unmute your mic for Portavoz only. Takes effect on the next buffer.
    func setMicMuted(_ value: Bool) {
        micMuted = value
        if value {
            // Silence is chosen now; don't wait for the next level snapshot.
            liveVoices.setYouSpeaking(false)
            micLevelLow = false
        }
        guard let session else { return }
        session.setMicrophoneMuted(value)
    }

    /// Switches an active per-app system tap to global capture, still without
    /// chat apps outside a call, and keeps recording.
    func switchSystemCaptureToGlobal() {
        guard let activeSession = session, !tappedMeetingApps.isEmpty else { return }
        tappedMeetingApps = []
        systemAudioMissing = false
        levelRelay?.resetSystemAudioMissing()
        Task {
            await activeSession.switchSystemCaptureToGlobal()
        }
    }

    func dismissCompanionCard(_ id: UUID) {
        companionCards.removeAll { $0.id == id }
        companionArtifactsByCardID[id] = nil
    }

    /// Adds a typed note anchored to `timestamp` (or the current moment).
    func addContextNote(
        _ text: String,
        kind: ContextItem.Kind = .note,
        at timestamp: TimeInterval? = nil,
        expectedDraft: String? = nil
    ) {
        let content = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !content.isEmpty, phase == .recording, let writer = recordingInputWriter else { return }
        if let parsed = LiveNoteMarker.parse(content), parsed.body.isEmpty { return }
        let anchor = max(0, timestamp ?? Date().timeIntervalSince(startedAt))
        let item = ContextItem(meetingID: meetingID, kind: kind, content: content, timestamp: anchor)
        let matchDraft = expectedDraft ?? content
        inputPersistence.enqueue(text: content) { [weak self] in
            try await writer.execute(meetingID: item.meetingID, items: [item])
            guard let self else { return }
            self.contextItems.append(item)
            if self.drafts.note.trimmingCharacters(in: .whitespacesAndNewlines) == matchDraft {
                self.drafts.note = ""
            }
            self.requestLiveSummaryRefresh()
        }
    }

    func removeContextItem(_ id: UUID) {
        guard phase == .recording, let writer = recordingInputWriter else { return }
        let sourceMeetingID = meetingID
        // Fence before awaiting persistence so an in-flight refinement cannot
        // publish a summary containing the note being deleted.
        liveSummarySourceRevision &+= 1
        liveSummaryIsExtractive = true
        liveSummaryRefinedExtractCount = 0
        inputPersistence.enqueue { [weak self] in
            try await writer.execute(meetingID: sourceMeetingID, removing: [id])
            guard let self, self.meetingID == sourceMeetingID, self.phase == .recording else {
                return
            }
            self.contextItems.removeAll { $0.id == id }
            self.invalidateLiveSummarySource()
        }
    }

    func receiveLiveSpeakerTurn(_ turn: SpeakerTurn) {
        liveTurns.append(turn)
        applyLiveSpeakerHints()
    }

    /// Disposable-store fixtures only: a scripted call that is already minutes in.
    func backdateStartForUITestFixture(elapsed: TimeInterval) {
        startedAt = Date().addingTimeInterval(-elapsed)
    }

    /// Re-labels (and splits, when a closed row spans two voices) the closed
    /// caption rows against everything the live diarizer has seen so far.
    func applyLiveSpeakerHints() {
        guard phase == .recording, !liveTurns.isEmpty else { return }
        let result = LiveSpeakerLabeler.relabel(
            captions: captions, turns: liveTurns, meetingID: meetingID)
        // A turn that changes nothing must not republish the whole observable
        // caption array: that re-projects the transcript view and wakes the
        // summary and translation relays for a result identical to the one
        // already on screen.
        guard LiveSpeakerHints.changed(
            from: (captions, liveSpeakerLabels),
            to: (result.captions, result.labels))
        else { return }
        captions = result.captions
        liveSpeakerLabels = result.labels
        requestLiveSummaryRefresh()
        liveTranslationWakeHub.signal()
        scheduleLiveWindowSyncIfNeeded()
    }
}

/// Whether a live relabel pass actually changed what the reader sees.
enum LiveSpeakerHints {
    static func changed(
        from current: (captions: [TranscriptSegment], labels: [UUID: String]),
        to updated: (captions: [TranscriptSegment], labels: [UUID: String])
    ) -> Bool {
        if updated.labels != current.labels { return true }
        guard updated.captions.count == current.captions.count else { return true }
        // `speakerID` is deliberately absent. `SpeakerAttributor.attribute`
        // builds its speaker table per call and `Speaker.init` defaults its id
        // to a fresh UUID, so every pass returns the same rows carrying new
        // ids. Comparing them could only ever report a change that did not
        // happen, which made this guard suppress nothing. What the reader
        // actually sees is the label, and `labels` above carries that.
        return !zip(updated.captions, current.captions).allSatisfy { new, old in
            new.id == old.id
                && new.text == old.text
                && new.startTime == old.startTime
                && new.endTime == old.endTime
        }
    }
}
