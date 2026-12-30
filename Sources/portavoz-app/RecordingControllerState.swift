import Foundation
import IntelligenceKit
import PortavozCore
import TranscriptionKit

enum RecordingFailureRecovery: Equatable {
    case retry
    case library
    case supportDiagnostics
}

struct RecordingFailureContext: Equatable {
    let code: String
    let category: FailureCategory
    let recovery: RecordingFailureRecovery
}

enum RecordingPhase: Equatable {
    case idle
    case preparing
    case recording
    case processing(String)
    case done(MeetingID)
    case failed(String)
}

/// The pull-based live-assist entry points, colocated with the extracted
/// state types to keep the controller file inside its size budget. Both
/// delegate to concern models that own their own lifecycle.
extension RecordingController {
    /// User-defined terms shared by live assistance and transcription hints.
    var vocabulary: [String] {
        LearnedVocabularyStore.mergedVocabulary()
    }

    /// Whether `start` would admit a new recording now.
    func canStart(services: AppServices) -> Bool {
        guard !services.audioImports.storageMoveActive else { return false }
        switch phase {
        case .idle, .done, .failed: break
        case .preparing, .recording, .processing: return false
        }
        return !inputPersistence.hasFailure && !inputPersistence.isSaving && !hasPendingInputStop
    }

    var canReturnToLiveSession: Bool {
        if hasPendingInputStop { return true }
        return switch phase {
        case .preparing, .recording, .processing:
            true
        case .idle, .done, .failed:
            false
        }
    }

    /// During a meeting a Pro feature spends that meeting's taste slot; outside one it only checks.
    func admitsPro(_ feature: ProFeature) -> Bool {
        guard let proAccess else { return true }
        return phase == .recording
            ? proAccess.checkAccess(to: feature, meetingID: meetingID)
            : proAccess.checkChoice(of: feature)
    }

    /// A preference saved earlier spends the new meeting's taste slot without a paywall
    /// over the starting capture, and is turned off if refused (D712).
    func enforceProFeaturesForNewMeeting() {
        proFeaturesTurnedOffAtStart = []
        guard let proAccess else { return }
        if companionEnabled, !proAccess.admitsFeatureLeftOn(.liveApuntador, meetingID: meetingID) {
            companionEnabled = false
            proFeaturesTurnedOffAtStart.append(.liveApuntador)
        }
        if translationTarget != nil, !proAccess.admitsFeatureLeftOn(.liveTranslation, meetingID: meetingID) {
            translationTarget = nil
            proFeaturesTurnedOffAtStart.append(.liveTranslation)
        }
    }

    func dismissProFeaturesTurnedOffNotice() {
        proFeaturesTurnedOffAtStart = []
    }

    func requestCatchUp() {
        guard phase == .recording else { return }
        catchUp.request(
            captions: captions,
            meetingID: meetingID,
            vocabulary: vocabulary,
            admit: { [weak self] in self?.admitsPro(.liveApuntador) ?? false },
            onWillPresent: { [weak self] in self?.nextQuestion.dismiss() },
            isRecording: { [weak self] in self?.phase == .recording })
    }

    func requestNextQuestion() {
        guard phase == .recording else { return }
        nextQuestion.request(
            captions: captions,
            meetingID: meetingID,
            pendingObjectives: objectives.pending.map(\.text),
            vocabulary: vocabulary,
            admit: { [weak self] in self?.admitsPro(.liveApuntador) ?? false },
            onWillPresent: { [weak self] in self?.catchUp.dismiss() },
            isRecording: { [weak self] in self?.phase == .recording })
    }

    func setInterviewAssistEnabled(_ enabled: Bool) {
        guard !enabled || admitsPro(.liveApuntador) else { return }
        interviewAssist.setEnabled(enabled, captions: captions)
    }

    func setProactiveAssistEnabled(_ enabled: Bool) {
        guard phase == .recording, !enabled || admitsPro(.liveApuntador) else { return }
        proactiveAssist.setEnabled(
            enabled,
            captions: captions,
            pendingObjectives: proactiveObjectives)
    }

    func setProactiveAssistPaused(_ paused: Bool) {
        guard phase == .recording else { return }
        proactiveAssist.setPaused(
            paused,
            captions: captions,
            pendingObjectives: proactiveObjectives)
    }

    func observeProactiveAssist() {
        guard phase == .recording else { return }
        proactiveAssist.observe(
            captions: captions,
            pendingObjectives: proactiveObjectives)
    }

    func dismissProactiveSuggestion(_ id: ProactiveAssistSuggestion.ID) {
        proactiveAssist.dismiss(id)
    }

    func observeLiveProactiveSignal(closedRow: TranscriptSegment?) {
        guard phase == .recording else { return }
        let isTyping = !drafts.note.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        let preferredLanguage = AppLanguage.current.locale.language.languageCode?.identifier ?? "en"
        let context = LiveProactiveSignalContext(
            closedRow: closedRow,
            captions: captions,
            preferredLanguage: preferredLanguage,
            translationTarget: translationTarget,
            pendingObjectiveCount: objectives.pending.count,
            elapsed: max(0, Date().timeIntervalSince(startedAt)),
            eventEndDate: liveSignals.eventEndDate)
        liveSignals.observe(
            apuntadorEnabled: companionEnabled,
            isTypingNote: isTyping,
            context: context)
    }

    func acceptLiveProactiveSignal(_ signal: LiveProactiveSignal) {
        switch signal.kind {
        case .commitment:
            guard !inputPersistence.isSaving, !inputPersistence.hasFailure,
                  recordingInputWriter != nil else { return }
            liveSignals.dismiss(signal.id)
            addContextNote("\(LiveNoteMarker.action.prefix) \(signal.fullText)", at: signal.timestamp)
        case .decision:
            guard !inputPersistence.isSaving, !inputPersistence.hasFailure,
                  recordingInputWriter != nil else { return }
            liveSignals.dismiss(signal.id)
            addContextNote("\(LiveNoteMarker.decision.prefix) \(signal.fullText)", at: signal.timestamp)
        case .languageSwitch:
            liveSignals.dismiss(signal.id)
            if let target = signal.suggestedTargetLanguage {
                translationTarget = target
            }
        case .talkBalanceLow, .meetingEndingSoon:
            liveSignals.dismiss(signal.id)
            selectedAssistTab = .objectives
        case .talkBalanceHigh:
            liveSignals.dismiss(signal.id)
        }
    }

    func applyNoteMarker(_ marker: LiveNoteMarker) {
        guard phase == .recording, !inputPersistence.isSaving, !inputPersistence.hasFailure else { return }
        let trimmed = drafts.note.trimmingCharacters(in: .whitespacesAndNewlines)
        if let parsed = LiveNoteMarker.parse(trimmed) {
            if parsed.body.isEmpty {
                drafts.note = "\(marker.prefix) "
            } else {
                addContextNote("\(marker.prefix) \(parsed.body)", expectedDraft: trimmed)
            }
            return
        }
        if trimmed.isEmpty {
            drafts.note = "\(marker.prefix) "
        } else {
            addContextNote("\(marker.prefix) \(trimmed)", expectedDraft: trimmed)
        }
    }

    func addObjective(_ text: String) {
        addObjectives([text])
    }

    func addObjectives(_ texts: [String]) {
        guard phase == .recording, let writer = recordingInputWriter else { return }
        let additions = objectives.proposedAdditions(texts)
        guard !additions.isEmpty else { return }
        let sourceMeetingID = meetingID
        inputPersistence.enqueue(text: additions.map(\.text).joined(separator: "\n")) { [weak self] in
            guard let self,
                  self.objectives.proposedAdditions(additions.map(\.text)).count == additions.count else { return }
            try await writer.execute(meetingID: sourceMeetingID,
                                     items: additions.map { $0.contextItem(meetingID: sourceMeetingID) })
            for objective in additions { self.objectives.accept(objective) }
            if additions.count == 1,
               self.drafts.objective.trimmingCharacters(in: .whitespacesAndNewlines) == additions[0].text {
                self.drafts.objective = ""
            }
            self.observeProactiveAssist()
        }
    }

    func toggleObjective(_ id: UUID) {
        guard phase == .recording, let writer = recordingInputWriter else { return }
        let sourceMeetingID = meetingID
        let elapsed = max(0, Date().timeIntervalSince(startedAt))
        inputPersistence.enqueue { [weak self] in
            guard let self, let objective = self.objectives.proposedToggle(id, elapsed: elapsed) else { return }
            try await writer.execute(meetingID: sourceMeetingID,
                                     items: [objective.contextItem(meetingID: sourceMeetingID)])
            self.objectives.accept(objective)
            self.observeProactiveAssist()
        }
    }

    func removeObjective(_ id: UUID) {
        guard phase == .recording, let writer = recordingInputWriter else { return }
        let sourceMeetingID = meetingID
        inputPersistence.enqueue { [weak self] in
            try await writer.execute(meetingID: sourceMeetingID, removing: [id])
            self?.objectives.remove(id)
            self?.observeProactiveAssist()
        }
    }

    func persistAutomaticObjectives(
        _ changes: [RecordingObjectivesModel.LiveObjective], expectedRevision: Int
    ) {
        guard !changes.isEmpty, !inputPersistence.hasFailure, !inputPersistence.isSaving,
              let writer = recordingInputWriter else { return }
        let sourceMeetingID = meetingID
        inputPersistence.enqueue { [weak self] in
            guard let self, self.objectives.revision == expectedRevision else { return }
            let accepted = changes.filter { candidate in
                self.objectives.objectives.contains {
                    $0.id == candidate.id && $0.text == candidate.text && $0.checkedAt == nil
                }
            }
            guard !accepted.isEmpty else { return }
            try await writer.execute(meetingID: sourceMeetingID,
                                     items: accepted.map { $0.contextItem(meetingID: sourceMeetingID) })
            for objective in accepted { self.objectives.accept(objective) }
            self.observeProactiveAssist()
        }
    }

    private var proactiveObjectives: [ProactiveAssistObjective] {
        objectives.pending.map {
            ProactiveAssistObjective(id: $0.id, text: $0.text)
        }
    }
}

/// Unsubmitted editor input shares the active recording's lifetime, not a tab's.
struct RecordingDrafts {
    var note = ""
    var objective = ""
}
