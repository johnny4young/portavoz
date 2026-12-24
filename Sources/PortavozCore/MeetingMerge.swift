import Foundation

/// Which meetings another Mac has or may get, as far as the sync transport knows.
/// The database keeps its own record of what was sent or received.
public enum MeetingSyncExposure: Equatable, Sendable {
    case everyMeeting
    case meetings(Set<MeetingID>)

    public func includes(_ id: MeetingID) -> Bool {
        switch self {
        case .everyMeeting: true
        case .meetings(let ids): ids.contains(id)
        }
    }
}

/// Pure timeline math shared by audio concatenation and transcript shifting
/// during a meeting merge.
public enum MeetingMergeTimeline {
    /// Computes the exact timeline offset (`delta`) added to the later
    /// meeting's audio and transcript timestamps. Prefers the maximum real
    /// audio channel duration of the earlier meeting, falls back to metadata
    /// duration when no audio files exist, and never starts the later meeting
    /// before the earlier transcript ends.
    public static func offsetSeconds(
        earlierAudioDuration: TimeInterval?,
        earlierMetadataDuration: TimeInterval?,
        earlierTranscriptEnd: TimeInterval?
    ) -> TimeInterval {
        func positive(_ value: TimeInterval?) -> TimeInterval? {
            value.flatMap { $0.isFinite && $0 > 0 ? $0 : nil }
        }
        let recorded = positive(earlierAudioDuration) ?? positive(earlierMetadataDuration) ?? 0
        return max(recorded, positive(earlierTranscriptEnd) ?? 0)
    }

    /// Orders two meetings chronologically (`earlier -> target`, `later -> source`),
    /// returning `nil` if they are identical or overlap in time.
    public static func canonicalPair(
        _ first: Meeting,
        _ second: Meeting
    ) -> (target: Meeting, source: Meeting)? {
        guard first.id != second.id else { return nil }
        let ordered: (Meeting, Meeting)
        if first.startedAt != second.startedAt {
            ordered = first.startedAt < second.startedAt ? (first, second) : (second, first)
        } else {
            ordered = first.id.rawValue.uuidString < second.id.rawValue.uuidString
                ? (first, second) : (second, first)
        }
        guard ordered.1.startedAt >= ordered.0.sessionEnd else { return nil }
        return (target: ordered.0, source: ordered.1)
    }

    /// Unit symbols read the same in English and Spanish.
    public static func gapDescription(_ seconds: TimeInterval) -> String {
        let clamped = max(0, Int(seconds.rounded()))
        let units = [
            (clamped / 86_400, "d"), (clamped % 86_400 / 3_600, "h"), (clamped % 3_600 / 60, "min"), (clamped % 60, "s")
        ]
        guard let first = units.firstIndex(where: { $0.0 > 0 }) else { return "0 s" }
        return units[first...].prefix(2).filter { $0.0 > 0 }.map { "\($0.0) \($0.1)" }.joined(separator: " ")
    }
}

extension Meeting {
    /// When recording really stopped, gaps included.
    public var sessionEnd: Date { lastSessionEndedAt ?? endedAt ?? startedAt }
}

/// What one part brings to the merged meeting.
public struct MeetingMergeContent: Equatable, Sendable {
    public let hasTranscript: Bool
    public let hasAudio: Bool

    public init(segmentCount: Int, audioDirectory: String?) {
        hasTranscript = segmentCount > 0
        hasAudio = audioDirectory?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty == false
    }

    /// Improving the merged meeting rewrites every line from its audio, so lines
    /// with none of their own would be erased.
    public func losesTranscript(mergedWith other: Self) -> Bool {
        (hasTranscript && !hasAudio && other.hasAudio) || (other.hasTranscript && !other.hasAudio && hasAudio)
    }
}

/// Snapshot of one meeting used by `MeetingMergeCandidatePolicy` to decide
/// whether two sessions belong to the same event.
public struct MeetingMergeCandidateInput: Equatable, Sendable {
    public let id: MeetingID
    public let title: String
    public let startedAt: Date
    public let endedAt: Date?
    public let lifecycleState: MeetingLifecycleState
    public let audioDirectory: String?
    public let segmentCount: Int
    public let calendarEventID: String?
    public let hadInterruptionOrCrash: Bool
    /// The merge would refuse this meeting's audio, so it is never suggested.
    public let refusesMerge: Bool

    public init(
        id: MeetingID,
        title: String,
        startedAt: Date,
        endedAt: Date?,
        lifecycleState: MeetingLifecycleState,
        audioDirectory: String?,
        segmentCount: Int,
        calendarEventID: String?,
        hadInterruptionOrCrash: Bool,
        refusesMerge: Bool = false
    ) {
        self.id = id
        self.title = title
        self.startedAt = startedAt
        self.endedAt = endedAt
        self.lifecycleState = lifecycleState
        self.audioDirectory = audioDirectory
        self.segmentCount = segmentCount
        self.calendarEventID = calendarEventID
        self.hadInterruptionOrCrash = hadInterruptionOrCrash
        self.refusesMerge = refusesMerge
    }

    var content: MeetingMergeContent {
        MeetingMergeContent(segmentCount: segmentCount, audioDirectory: audioDirectory)
    }

    var effectiveEndDate: Date {
        endedAt ?? startedAt
    }

    var isEligibleForMerge: Bool {
        guard !refusesMerge,
              lifecycleState == .ready || lifecycleState == .needsAttention
        else { return false }
        return segmentCount > 0 || (audioDirectory?.isEmpty == false)
    }
}

/// A suggested merge pair surfaced as a banner in Meeting Detail.
public struct MeetingMergeCandidate: Equatable, Sendable {
    public enum Confidence: String, Equatable, Sendable {
        case high
        case medium
    }

    public enum MatchReason: String, Equatable, Sendable {
        case sameCalendarEvent
        case sameNormalizedTitle
    }

    public let targetID: MeetingID
    public let sourceID: MeetingID
    public let otherMeetingID: MeetingID
    public let otherTitle: String
    public let otherStartedAt: Date
    public let gapSeconds: TimeInterval
    public let confidence: Confidence
    public let matchReason: MatchReason

    public var pairKey: String {
        MeetingMergeCandidatePolicy.pairKey(targetID, sourceID)
    }

    public init(
        targetID: MeetingID,
        sourceID: MeetingID,
        otherMeetingID: MeetingID,
        otherTitle: String,
        otherStartedAt: Date,
        gapSeconds: TimeInterval,
        confidence: Confidence,
        matchReason: MatchReason
    ) {
        self.targetID = targetID
        self.sourceID = sourceID
        self.otherMeetingID = otherMeetingID
        self.otherTitle = otherTitle
        self.otherStartedAt = otherStartedAt
        self.gapSeconds = gapSeconds
        self.confidence = confidence
        self.matchReason = matchReason
    }
}

/// Pure policy deciding whether two nearby meetings should be offered as a
/// merge suggestion.
public enum MeetingMergeCandidatePolicy {
    /// Maximum gap between the earlier session's end and the later session's
    /// start (30 minutes). Prevents matching recurring meetings on different days.
    public static let maxGapSeconds: TimeInterval = 30 * 60

    public static func pairKey(_ first: MeetingID, _ second: MeetingID) -> String {
        let lhs = first.rawValue.uuidString
        let rhs = second.rawValue.uuidString
        return lhs < rhs ? "\(lhs):\(rhs)" : "\(rhs):\(lhs)"
    }

    public static func suggestedCandidate(
        for subject: MeetingMergeCandidateInput,
        from peers: [MeetingMergeCandidateInput],
        dismissedPairKeys: Set<String>
    ) -> MeetingMergeCandidate? {
        guard subject.isEligibleForMerge else { return nil }
        let candidates = peers.compactMap { peer in
            evaluate(subject: subject, peer: peer, dismissedPairKeys: dismissedPairKeys)
        }
        return candidates.min { lhs, rhs in
            if lhs.confidence != rhs.confidence {
                return lhs.confidence == .high
            }
            if lhs.gapSeconds != rhs.gapSeconds {
                return lhs.gapSeconds < rhs.gapSeconds
            }
            return lhs.otherMeetingID.rawValue.uuidString < rhs.otherMeetingID.rawValue.uuidString
        }
    }

    private static func evaluate(
        subject: MeetingMergeCandidateInput,
        peer: MeetingMergeCandidateInput,
        dismissedPairKeys: Set<String>
    ) -> MeetingMergeCandidate? {
        guard peer.id != subject.id, peer.isEligibleForMerge,
              !subject.content.losesTranscript(mergedWith: peer.content)
        else { return nil }
        let key = pairKey(subject.id, peer.id)
        guard !dismissedPairKeys.contains(key) else { return nil }

        let (earlier, later) = subject.startedAt <= peer.startedAt ? (subject, peer) : (peer, subject)
        let gap = later.startedAt.timeIntervalSince(earlier.effectiveEndDate)
        guard gap >= 0, gap <= maxGapSeconds else { return nil }

        let matchReason: MeetingMergeCandidate.MatchReason
        if let leftEvent = earlier.calendarEventID?.trimmingCharacters(in: .whitespacesAndNewlines),
           let rightEvent = later.calendarEventID?.trimmingCharacters(in: .whitespacesAndNewlines),
           !leftEvent.isEmpty, leftEvent == rightEvent {
            matchReason = .sameCalendarEvent
        } else {
            // The key keeps a default title's time, so two unrelated "Meeting"s never match.
            let leftTitle = MeetingBriefLines.titleKey(earlier.title)
            let rightTitle = MeetingBriefLines.titleKey(later.title)
            guard !leftTitle.isEmpty, leftTitle == rightTitle else { return nil }
            matchReason = .sameNormalizedTitle
        }

        let confidence: MeetingMergeCandidate.Confidence =
            (earlier.hadInterruptionOrCrash || matchReason == .sameCalendarEvent) ? .high : .medium
        return MeetingMergeCandidate(
            targetID: earlier.id,
            sourceID: later.id,
            otherMeetingID: peer.id,
            otherTitle: peer.title,
            otherStartedAt: peer.startedAt,
            gapSeconds: gap,
            confidence: confidence,
            matchReason: matchReason)
    }
}

/// Pre-merge warning summary shown in the confirmation sheet before mutating.
public struct MeetingMergePreflightSummary: Equatable, Sendable {
    public let targetID: MeetingID
    public let sourceID: MeetingID
    public let targetTitle: String
    public let sourceTitle: String
    public let gapSeconds: TimeInterval
    public let sourceHasEnhancedNotes: Bool
    public let sourceHasCaptureReport: Bool
    public let sourceOpenActionItemCount: Int
    public let sourceCompletedActionItemCount: Int
    public let targetCorrectionCount: Int
    public let sourceCorrectionCount: Int
    public let sourceExportedIssueLinkCount: Int
    public let sourceConfirmedCommitmentCount: Int
    public let sourceConfirmedDecisionCount: Int
    public let sourceConfirmedQuestionCount: Int

    public var hasWarnings: Bool {
        sourceHasEnhancedNotes
            || sourceHasCaptureReport
            || sourceOpenActionItemCount > 0
            || sourceCompletedActionItemCount > 0
            || targetCorrectionCount > 0
            || sourceCorrectionCount > 0
            || sourceExportedIssueLinkCount > 0
            || sourceConfirmedCommitmentCount > 0
            || sourceConfirmedDecisionCount > 0
            || sourceConfirmedQuestionCount > 0
    }

    public init(
        targetID: MeetingID,
        sourceID: MeetingID,
        targetTitle: String,
        sourceTitle: String,
        gapSeconds: TimeInterval,
        sourceHasEnhancedNotes: Bool = false,
        sourceHasCaptureReport: Bool = false,
        sourceOpenActionItemCount: Int = 0,
        sourceCompletedActionItemCount: Int = 0,
        targetCorrectionCount: Int = 0,
        sourceCorrectionCount: Int = 0,
        sourceExportedIssueLinkCount: Int = 0,
        sourceConfirmedCommitmentCount: Int = 0,
        sourceConfirmedDecisionCount: Int = 0,
        sourceConfirmedQuestionCount: Int = 0
    ) {
        self.targetID = targetID
        self.sourceID = sourceID
        self.targetTitle = targetTitle
        self.sourceTitle = sourceTitle
        self.gapSeconds = gapSeconds
        self.sourceHasEnhancedNotes = sourceHasEnhancedNotes
        self.sourceHasCaptureReport = sourceHasCaptureReport
        self.sourceOpenActionItemCount = sourceOpenActionItemCount
        self.sourceCompletedActionItemCount = sourceCompletedActionItemCount
        self.targetCorrectionCount = targetCorrectionCount
        self.sourceCorrectionCount = sourceCorrectionCount
        self.sourceExportedIssueLinkCount = sourceExportedIssueLinkCount
        self.sourceConfirmedCommitmentCount = sourceConfirmedCommitmentCount
        self.sourceConfirmedDecisionCount = sourceConfirmedDecisionCount
        self.sourceConfirmedQuestionCount = sourceConfirmedQuestionCount
    }
}

/// Outcome returned after a durable meeting merge commits.
public struct MeetingMergeResult: Equatable, Sendable {
    public let targetMeetingID: MeetingID
    public let sourceMeetingID: MeetingID
    public let offsetSeconds: TimeInterval
    public let mergedAudioDuration: TimeInterval?
    public let newAudioDirectory: String?
    public let copiedSegmentCount: Int
    public let copiedContextItemCount: Int
    public let copiedCompanionCardCount: Int
    public let newTranscriptRevision: Int

    public init(
        targetMeetingID: MeetingID,
        sourceMeetingID: MeetingID,
        offsetSeconds: TimeInterval,
        mergedAudioDuration: TimeInterval?,
        newAudioDirectory: String?,
        copiedSegmentCount: Int,
        copiedContextItemCount: Int,
        copiedCompanionCardCount: Int,
        newTranscriptRevision: Int
    ) {
        self.targetMeetingID = targetMeetingID
        self.sourceMeetingID = sourceMeetingID
        self.offsetSeconds = offsetSeconds
        self.mergedAudioDuration = mergedAudioDuration
        self.newAudioDirectory = newAudioDirectory
        self.copiedSegmentCount = copiedSegmentCount
        self.copiedContextItemCount = copiedContextItemCount
        self.copiedCompanionCardCount = copiedCompanionCardCount
        self.newTranscriptRevision = newTranscriptRevision
    }
}
