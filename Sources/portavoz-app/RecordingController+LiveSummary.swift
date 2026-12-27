import Foundation
import IntelligenceKit
import PortavozCore
import TranscriptionKit

extension RecordingController {
    func resetLiveSummaryState(advanceRevision: Bool) {
        liveSummary = nil
        liveSummaryIsExtractive = false
        liveSummaryRefinedExtractCount = 0
        liveSummaryCheckpoint = nil
        if advanceRevision {
            liveSummarySourceRevision &+= 1
        } else {
            liveSummarySourceRevision = 0
        }
    }

    func startRollingSummaryIfAvailable() {
        // The deterministic checkpoint works on every supported macOS
        // version. Optional local models refine it but never gate capture.
        requestLiveSummaryRefresh()
    }

    /// Marks the displayed live summary dirty after a destructive edit (echo
    /// removal, summarized-row change, or deleted note) so the next cleaned
    /// checkpoint or refinement can replace stale content without freezing.
    func invalidateLiveSummarySource() {
        liveSummarySourceRevision &+= 1
        liveSummaryIsExtractive = true
        liveSummaryRefinedExtractCount = 0
        liveSummaryCheckpoint = nil
        summarizedCaptionIDs.removeAll()
        if phase == .recording {
            requestLiveSummaryRefresh()
        }
    }

    func requestLiveSummaryRefresh() {
        // Do not bump `liveSummarySourceRevision` on ordinary forward speech:
        // that revision fences destructive invalidations (echo removal, reset,
        // note deletion) so in-flight model refinements can still land while
        // the meeting continues speaking.
        liveSummaryCoordinator().request()
    }

    func cancelLiveSummaryWork() {
        liveSummaryWorkCoordinator?.cancel()
    }

    func publishLiveSummaryCheckpoint(
        _ checkpoint: DeterministicLiveSummaryCheckpoint,
        window: [TranscriptSegment]
    ) {
        // Publish the checkpoint and cursor atomically before optional model
        // suspension. Provider outages retain useful output without replay.
        liveSummaryCheckpoint = checkpoint
        summarizedCaptionIDs.formUnion(window.map(\.id))
        let refinementLagging = checkpoint.extracts.count >= liveSummaryRefinedExtractCount + 3
        let canPublishExtractive = liveSummary == nil || liveSummaryIsExtractive || refinementLagging
        let extractiveAllowed = !liveSummaryIsExtractive
            || LiveSummaryPolicy.shouldReplace(current: liveSummary, candidate: checkpoint.markdown)
        if canPublishExtractive, extractiveAllowed {
            liveSummary = checkpoint.markdown
            liveSummaryIsExtractive = true
        }
    }

    @discardableResult
    func applyLiveSummaryRefinement(
        _ candidate: String,
        extractCount: Int,
        sourceRevision: Int
    ) -> Bool {
        guard sourceRevision == liveSummarySourceRevision,
            LiveSummaryPolicy.shouldPublishRefinement(
                current: liveSummary,
                candidate: candidate,
                replacesExtractive: liveSummaryIsExtractive)
        else { return false }
        liveSummary = candidate
        liveSummaryIsExtractive = false
        liveSummaryRefinedExtractCount = extractCount
        return true
    }
}

private extension RecordingController {
    func liveSummaryCoordinator() -> LiveSummaryWorkCoordinator {
        if let liveSummaryWorkCoordinator {
            return liveSummaryWorkCoordinator
        }
        let interval = services?.liveAssistUITestFixture?.summaryInterval ?? .seconds(40)
        let coordinator = LiveSummaryWorkCoordinator(
            interval: interval,
            operation: { [weak self] in
                await self?.runLiveSummaryCycle() ?? false
            })
        liveSummaryWorkCoordinator = coordinator
        return coordinator
    }

    func runLiveSummaryCycle() async -> Bool {
        let hasBacklog = await refreshLiveSummary()
        guard !Task.isCancelled, phase == .recording else { return false }

        // Objective check-off shares the bounded cycle but stays
        // Apuntador-gated — it is a model judgment about the conversation,
        // exactly what the opt-in covers.
        if companionEnabled {
            let objectiveRevision = objectives.revision
            let changes = await objectives.automaticChanges(
                captions: captions,
                elapsed: Date().timeIntervalSince(startedAt))
            if !Task.isCancelled, phase == .recording {
                persistAutomaticObjectives(changes, expectedRevision: objectiveRevision)
            }
        }
        observeProactiveAssist()
        return !Task.isCancelled && phase == .recording && hasBacklog
    }

    func refreshLiveSummary() async -> Bool {
        // The newest row is still growing (coalescer); note only CLOSED rows,
        // and only a bounded oldest-first batch. Remaining IDs stay eligible.
        guard !Task.isCancelled, phase == .recording else { return false }
        let sourceMeetingID = meetingID
        let sourceRevision = liveSummarySourceRevision
        let closedCount = max(captions.count - 1, 0)
        let window = LiveSummaryWindowPolicy.unsummarizedClosedRows(
            captions,
            summarizedIDs: summarizedCaptionIDs)
        guard closedCount >= 3 else { return false }

        // Attribution runs at stop; live labels are structural: channel.
        let me = Speaker(meetingID: sourceMeetingID, label: "Me", isMe: true)
        let them = Speaker(meetingID: sourceMeetingID, label: "Them")
        let labeled = liveSummaryCandidateRows(
            window: window,
            microphoneSpeaker: me,
            systemSpeaker: them)
        let language = liveSummaryLanguage(for: labeled)
        guard let checkpoint = DeterministicLiveSummary.advance(
            checkpoint: liveSummaryCheckpoint,
            segments: labeled,
            speakers: [me, them],
            contextItems: contextItems,
            targetLanguage: language)
        else { return false }

        publishLiveSummaryCheckpoint(checkpoint, window: window)
        do {
            try await refineLiveSummaryCheckpoint(
                checkpoint: checkpoint,
                meetingID: sourceMeetingID,
                speakers: [me, them],
                targetLanguage: language,
                sourceRevision: sourceRevision)
        } catch {
            return false
        }
        return LiveSummaryWindowPolicy.hasUnsummarizedClosedRows(
            captions,
            summarizedIDs: summarizedCaptionIDs)
    }

    func liveSummaryCandidateRows(
        window: [TranscriptSegment],
        microphoneSpeaker: Speaker,
        systemSpeaker: Speaker
    ) -> [TranscriptSegment] {
        let retainedIDs = Set(liveSummaryCheckpoint?.extracts.map(\.id) ?? [])
        let retainedRows = captions.dropLast().suffix(120).filter {
            retainedIDs.contains($0.id)
        }
        var rowsByID: [UUID: TranscriptSegment] = [:]
        for row in Array(retainedRows) + window {
            rowsByID[row.id] = row
        }
        return rowsByID.values.sorted { lhs, rhs in
            if lhs.startTime != rhs.startTime { return lhs.startTime < rhs.startTime }
            return lhs.id.uuidString < rhs.id.uuidString
        }.map { segment in
            var copy = segment
            copy.speakerID = segment.channel == .microphone
                ? microphoneSpeaker.id
                : systemSpeaker.id
            return copy
        }
    }

    func liveSummaryLanguage(for rows: [TranscriptSegment]) -> String {
        let spokenLanguage = SpokenLanguageDetector.homogeneousLanguage(in: rows)
        return spokenLanguage.map {
            MeetingLanguagePreferences.resolvedSummaryLanguage(
                spokenLanguage: $0).identifier
        } ?? liveSummaryCheckpoint?.targetLanguage
            ?? MeetingLanguagePreferences.resolvedSummaryLanguage(
                spokenLanguage: nil).identifier
    }

    func refineLiveSummaryCheckpoint(
        checkpoint: DeterministicLiveSummaryCheckpoint,
        meetingID sourceMeetingID: MeetingID,
        speakers: [Speaker],
        targetLanguage: String,
        sourceRevision: Int
    ) async throws(CancellationError) {
        do {
            let refined = try await services?.refineLiveSummary(
                checkpoint: checkpoint,
                meetingID: sourceMeetingID,
                speakers: speakers,
                targetLanguage: targetLanguage,
                glossary: vocabulary,
                contextItems: contextItems)
            guard isCurrentLiveSummaryCycle(sourceMeetingID),
                sourceRevision == liveSummarySourceRevision,
                let refined
            else { return }
            _ = applyLiveSummaryRefinement(
                refined,
                extractCount: checkpoint.extracts.count,
                sourceRevision: sourceRevision)
        } catch is CancellationError {
            throw CancellationError()
        } catch {
            // The checkpoint already advanced. A local-provider outage never
            // recreates a timer or makes live summary unavailable.
        }
    }

    func isCurrentLiveSummaryCycle(_ sourceMeetingID: MeetingID) -> Bool {
        !Task.isCancelled
            && phase == .recording
            && meetingID == sourceMeetingID
    }
}
