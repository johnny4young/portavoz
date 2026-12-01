import ApplicationKit
import PortavozCore

/// "Same voice as …" chips for one open meeting: offered once per visit,
/// dismissed for the visit, and dropped once the voice is folded away.
struct MeetingDetailVoiceMerges {
    private(set) var offered: [MeetingVoiceMergeSuggestion] = []
    private var evaluated = false
    private var dismissed: Set<String> = []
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

    mutating func receive(_ suggestions: [MeetingVoiceMergeSuggestion]) {
        offered = suggestions.filter { !dismissed.contains($0.speakerLabel) }
    }

    mutating func dismiss(_ speakerLabel: String) {
        dismissed.insert(speakerLabel)
        offered.removeAll { $0.speakerLabel == speakerLabel }
    }
}

struct MeetingVoiceMergeValues {
    let suggestions: [MeetingVoiceMergeSuggestion]
    let merged: [MergedMeetingVoice]
}

struct MeetingVoiceMergeActions {
    let merge: @MainActor (MergeMeetingVoicesAction) -> Void
    let dismiss: @MainActor (String) -> Void
}

extension MeetingDetailModel {
    func voiceMergeValues(_ core: MeetingReviewCore) -> MeetingVoiceMergeValues {
        MeetingVoiceMergeValues(suggestions: state.voiceMerges.offered, merged: core.mergedVoices)
    }
}
