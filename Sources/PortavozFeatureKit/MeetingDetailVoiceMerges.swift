import ApplicationKit
import PortavozCore

/// "Same voice as …" chips for one open meeting: offered once per visit,
/// dismissed for the visit, and dropped once the voice is folded away.
public struct MeetingDetailVoiceMerges {
    public private(set) var offered: [MeetingVoiceMergeSuggestion] = []
    private var evaluated = false
    private var dismissed: Set<String> = []
    private var folded: Set<String> = []
    /// One merge at a time: a second tap must not write overlapping corrections.
    public var isMerging = false

    public mutating func beginMerge() -> Bool {
        guard !isMerging else { return false }
        isMerging = true
        return true
    }

    /// True the first time the meeting has two remote voices to compare.
    public mutating func begin(speakers: [Speaker]) -> Bool {
        guard !evaluated, speakers.filter({ !$0.isMe }).count >= 2 else { return false }
        evaluated = true
        return true
    }

    public mutating func resetEvaluation() {
        evaluated = false
    }

    public mutating func receive(_ suggestions: [MeetingVoiceMergeSuggestion]) {
        offered = suggestions.filter {
            !dismissed.contains($0.speakerLabel) && !folded.contains($0.intoLabel)
        }
    }

    public mutating func dismiss(_ speakerLabel: String) {
        dismissed.insert(speakerLabel)
        offered.removeAll { $0.speakerLabel == speakerLabel }
    }

    public mutating func didMerge(_ speakerLabel: String) {
        dismissed.insert(speakerLabel)
        folded.insert(speakerLabel)
        offered.removeAll { $0.speakerLabel == speakerLabel || $0.intoLabel == speakerLabel }
    }
}

public struct MeetingVoiceMergeValues {
    public let suggestions: [MeetingVoiceMergeSuggestion]
    public let merged: [MergedMeetingVoice]

    public init(suggestions: [MeetingVoiceMergeSuggestion], merged: [MergedMeetingVoice]) {
        self.suggestions = suggestions
        self.merged = merged
    }
}

public struct MeetingVoiceMergeActions {
    public let merge: @MainActor (MergeMeetingVoicesAction) -> Void
    public let dismiss: @MainActor (String) -> Void

    public init(
        merge: @escaping @MainActor (MergeMeetingVoicesAction) -> Void,
        dismiss: @escaping @MainActor (String) -> Void
    ) {
        self.merge = merge
        self.dismiss = dismiss
    }
}

extension MeetingDetailModel {
    public func dismissVoiceMerge(speakerLabel: String) {
        mutateVoiceMerges { $0.dismiss(speakerLabel) }
    }

    /// Folds or separates voices through speaker corrections; the review stream redraws the cast.
    public func mergeVoices(_ action: MergeMeetingVoicesAction) async -> Effect? {
        guard mutateVoiceMerges({ $0.beginMerge() }) else { return nil }
        defer { mutateVoiceMerges { $0.isMerging = false } }
        do {
            let changed = try await client.mergeMeetingDetailVoices(.init(meetingID: meetingID, action: action))
            if case .merge(let voice, _) = action,
               let label = state.readModel?.speakers.first(where: { $0.id == voice })?.label {
                mutateVoiceMerges { $0.didMerge(label) }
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

    public func loadVoiceMergeSuggestions() async {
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

    public func voiceMergeValues(_ core: MeetingReviewCore) -> MeetingVoiceMergeValues {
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
        return MeetingVoiceMergeValues(suggestions: validSuggestions, merged: core.mergedVoices)
    }

    private static func normalizedVoiceName(_ raw: String?) -> String? {
        guard let trimmed = raw?.trimmingCharacters(in: .whitespacesAndNewlines),
              !trimmed.isEmpty
        else { return nil }
        return trimmed
    }
}
