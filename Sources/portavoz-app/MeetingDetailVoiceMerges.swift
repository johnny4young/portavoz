import ApplicationKit
import PortavozCore

/// "Same voice as …" chips for one open meeting: offered once per visit,
/// dismissed for the visit, and dropped once the voice is folded away.
struct MeetingDetailVoiceMerges {
    private(set) var offered: [MeetingVoiceMergeSuggestion] = []
    /// Mapping `voiceID -> intoID` for voices auto-merged on this device.
    private(set) var autoMergedTargets: [SpeakerID: SpeakerID] = [:]
    private var evaluated = false
    private var dismissed: Set<String> = []
    private var folded: Set<String> = []
    /// Voices separated or manually re-merged during this visit so an in-flight
    /// provenance load cannot resurrect a cleared auto-merge chip.
    private var clearedAutoMerged: Set<SpeakerID> = []
    /// One merge at a time: a second tap must not write overlapping corrections.
    var isMerging = false

    mutating func beginMerge() -> Bool {
        guard !isMerging else { return false }
        isMerging = true
        return true
    }

    /// True the first time the meeting has two remote voices to compare.
    mutating func begin(speakers: [Speaker]) -> Bool {
        guard !evaluated, speakers.filter({ !$0.isMe }).count >= 2 else { return false }
        evaluated = true
        return true
    }

    mutating func resetEvaluation() {
        evaluated = false
    }

    mutating func receive(_ suggestions: [MeetingVoiceMergeSuggestion]) {
        offered = suggestions.filter {
            !dismissed.contains($0.speakerLabel) && !folded.contains($0.intoLabel)
        }
    }

    mutating func dismiss(_ speakerLabel: String) {
        dismissed.insert(speakerLabel)
        offered.removeAll { $0.speakerLabel == speakerLabel }
    }

    mutating func receiveAutoMerged(_ targets: [SpeakerID: SpeakerID]) {
        autoMergedTargets = targets.filter { !clearedAutoMerged.contains($0.key) }
    }

    mutating func didSeparate(_ voiceID: SpeakerID) {
        clearedAutoMerged.insert(voiceID)
        autoMergedTargets.removeValue(forKey: voiceID)
    }

    mutating func didMerge(_ speakerLabel: String, voiceID: SpeakerID? = nil) {
        dismissed.insert(speakerLabel)
        folded.insert(speakerLabel)
        offered.removeAll { $0.speakerLabel == speakerLabel || $0.intoLabel == speakerLabel }
        if let voiceID {
            clearedAutoMerged.insert(voiceID)
            autoMergedTargets.removeValue(forKey: voiceID)
        }
    }
}

struct MeetingVoiceMergeValues {
    let suggestions: [MeetingVoiceMergeSuggestion]
    let merged: [MergedMeetingVoice]
    let autoMergedTargets: [SpeakerID: SpeakerID]

    init(
        suggestions: [MeetingVoiceMergeSuggestion],
        merged: [MergedMeetingVoice],
        autoMergedTargets: [SpeakerID: SpeakerID] = [:]
    ) {
        self.suggestions = suggestions
        self.merged = merged
        self.autoMergedTargets = autoMergedTargets
    }
}

struct MeetingVoiceMergeActions {
    let merge: @MainActor (MergeMeetingVoicesAction) -> Void
    let separateAutoMerged: @MainActor ([SpeakerID], SpeakerID) -> Void
    let dismiss: @MainActor (String) -> Void

    init(
        merge: @escaping @MainActor (MergeMeetingVoicesAction) -> Void,
        separateAutoMerged: (@MainActor ([SpeakerID], SpeakerID) -> Void)? = nil,
        dismiss: @escaping @MainActor (String) -> Void
    ) {
        self.merge = merge
        self.separateAutoMerged = separateAutoMerged ?? { voices, target in
            for voice in voices {
                merge(.separate(voice: voice, from: target))
            }
        }
        self.dismiss = dismiss
    }
}

extension MeetingDetailModel {
    func dismissVoiceMerge(speakerLabel: String) {
        mutateVoiceMerges { $0.dismiss(speakerLabel) }
    }

    /// Folds or separates voices through speaker corrections; the review stream redraws the cast.
    func mergeVoices(_ action: MergeMeetingVoicesAction) async -> Effect? {
        guard mutateVoiceMerges({ $0.beginMerge() }) else { return nil }
        defer { mutateVoiceMerges { $0.isMerging = false } }
        do {
            let changed = try await client.mergeMeetingDetailVoices(.init(meetingID: meetingID, action: action))
            if case .merge(let voice, _) = action,
               let label = state.readModel?.speakers.first(where: { $0.id == voice })?.label {
                mutateVoiceMerges { $0.didMerge(label, voiceID: changed > 0 ? voice : nil) }
            } else if case .separate(let voice, _) = action, changed > 0 {
                mutateVoiceMerges { $0.didSeparate(voice) }
            }
            if changed > 0 {
                client.requestMeetingDetailSearchReindex()
            }
            return nil
        } catch {
            let detail = UseCaseErrorMessages.describe(error)
            let message = switch action {
            case .merge:
                L10n.format("Could not merge these voices: %@", detail)
            case .separate:
                L10n.format("Could not separate these voices: %@", detail)
            }
            return .operationFailed(message)
        }
    }

    /// Restores every auto-merged fragment folded into `target` in one user tap.
    func separateAutoMergedVoices(_ voices: [SpeakerID], from target: SpeakerID) async -> Effect? {
        guard !voices.isEmpty, mutateVoiceMerges({ $0.beginMerge() }) else { return nil }
        defer { mutateVoiceMerges { $0.isMerging = false } }
        var totalChanged = 0
        do {
            for voice in voices {
                let changed = try await client.mergeMeetingDetailVoices(
                    .init(meetingID: meetingID, action: .separate(voice: voice, from: target)))
                if changed > 0 {
                    totalChanged += changed
                    mutateVoiceMerges { $0.didSeparate(voice) }
                }
            }
            if totalChanged > 0 {
                client.requestMeetingDetailSearchReindex()
            }
            return nil
        } catch {
            if totalChanged > 0 {
                client.requestMeetingDetailSearchReindex()
            }
            let detail = UseCaseErrorMessages.describe(error)
            return .operationFailed(L10n.format("Could not separate these voices: %@", detail))
        }
    }

    func loadVoiceMergeSuggestions() async {
        guard !Task.isCancelled else { return }
        if let autoMerged = try? await client.meetingDetailAutoMergedVoiceTargets(meetingID),
           !Task.isCancelled {
            mutateVoiceMerges { $0.receiveAutoMerged(autoMerged) }
        }
        guard !Task.isCancelled,
              let speakers = state.readModel?.speakers,
              mutateVoiceMerges({ $0.begin(speakers: speakers) })
        else { return }
        do {
            let merges = try await client.meetingDetailVoiceMergeSuggestions(meetingID)
            guard !Task.isCancelled else {
                mutateVoiceMerges { $0.resetEvaluation() }
                return
            }
            mutateVoiceMerges { $0.receive(merges) }
        } catch is CancellationError {
            mutateVoiceMerges { $0.resetEvaluation() }
        } catch {
            mutateVoiceMerges { $0.receive([]) }
        }
    }

    func voiceMergeValues(_ core: MeetingReviewCore) -> MeetingVoiceMergeValues {
        let activeIDs = Set((core.voiceTable.rows + core.voiceTable.others).map(\.speakerID))
        let activeByLabel = Dictionary(
            core.speakers
                .filter { !$0.isMe && activeIDs.contains($0.id) }
                .map { ($0.label, $0) },
            uniquingKeysWith: { first, _ in first })
        let validSuggestions = state.voiceMerges.offered.filter { suggestion in
            guard let voice = activeByLabel[suggestion.speakerLabel],
                  let into = activeByLabel[suggestion.intoLabel]
            else { return false }
            let voiceName = Self.normalizedVoiceName(voice.displayName)
            let intoName = Self.normalizedVoiceName(into.displayName)
            if voiceName != nil && intoName == nil { return false }
            if let voiceName, let intoName {
                return voiceName.caseInsensitiveCompare(intoName) == .orderedSame
            }
            return true
        }
        return MeetingVoiceMergeValues(
            suggestions: validSuggestions,
            merged: core.mergedVoices,
            autoMergedTargets: state.voiceMerges.autoMergedTargets)
    }

    private static func normalizedVoiceName(_ raw: String?) -> String? {
        guard let trimmed = raw?.trimmingCharacters(in: .whitespacesAndNewlines),
              !trimmed.isEmpty
        else { return nil }
        return trimmed
    }
}
