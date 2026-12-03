import Foundation
import PortavozCore
import StorageKit

/// Durable per-meeting name proposals: names applied without a tap and the
/// verified suggestions still waiting for one.
public protocol SpeakerNameProposalStore: Sendable {
    func speakerNameProposals(for meetingID: MeetingID) async throws -> [SpeakerNameProposal]
    func declinedSpeakerNames(for meetingID: MeetingID) async throws -> [String]
    func applyAutomaticSpeakerName(_ proposal: SpeakerNameProposal) async throws -> AutomaticSpeakerNameWrite
    func undoAutomaticSpeakerName(
        meetingID: MeetingID,
        speakerID: SpeakerID,
        at timestamp: Date,
        summaryRewrite: (@Sendable (SummaryDraft, SpeakerNameProposal) -> SummaryDraft?)?
    ) async throws -> AutomaticSpeakerNameUndo
    func replaceSpeakerNameSuggestions(
        _ suggestions: [SpeakerNameProposal],
        for meetingID: MeetingID
    ) async throws
    func declineSpeakerNameProposal(meetingID: MeetingID, speakerID: SpeakerID, at timestamp: Date) async throws
    func removeSpeakerNameProposal(meetingID: MeetingID, speakerID: SpeakerID) async throws
    func pendingSpeakerNamingRevision(for meetingID: MeetingID) async throws -> Int?
    func completeSpeakerNaming(meetingID: MeetingID, transcriptRevision: Int) async throws
    func deferSpeakerNaming(meetingID: MeetingID, transcriptRevision: Int) async throws -> Int?
}

extension MeetingStore: SpeakerNameProposalStore {}

extension ProcessPostCaptureJobs: SummaryRegenerationQueueing {}

/// Which stored proposals still describe the current cast. A relabeled,
/// removed or renamed speaker invalidates its proposal without a write.
public enum SpeakerNameProposalPolicy {
    /// Applied names the speaker still carries: these show an Undo.
    public static func applied(
        _ proposals: [SpeakerNameProposal],
        speakers: [Speaker]
    ) -> [SpeakerNameProposal] {
        proposals.filter { proposal in
            guard proposal.state == .applied,
                  let speaker = speaker(for: proposal, in: speakers),
                  let shown = speaker.displayName.flatMap(PersonAliasNormalizer.normalize)
            else { return false }
            return shown == PersonAliasNormalizer.normalize(proposal.name)
        }
    }

    /// Suggestions for speakers that are still unnamed, whose name nobody else
    /// in the meeting carries yet.
    public static func suggested(
        _ proposals: [SpeakerNameProposal],
        speakers: [Speaker],
        ownerName: String? = nil
    ) -> [SpeakerNameProposal] {
        var taken = Set(speakers.compactMap { $0.displayName.flatMap(PersonAliasNormalizer.normalize) })
        if let ownerKey = ownerName.flatMap(PersonAliasNormalizer.normalize) {
            taken.insert(ownerKey)
        }
        return proposals.filter { proposal in
            guard proposal.state == .suggested,
                  let speaker = speaker(for: proposal, in: speakers),
                  speaker.displayName.flatMap(PersonAliasNormalizer.displayName) == nil,
                  let key = PersonAliasNormalizer.normalize(proposal.name)
            else { return false }
            return !taken.contains(key)
        }
    }

    /// True when the user already undid or dismissed this name in the meeting,
    /// whichever speaker identity carried it: re-diarization mints new IDs.
    public static func isDeclined(_ name: String, in declinedNames: [String]) -> Bool {
        guard let key = PersonAliasNormalizer.normalize(name) else { return false }
        return declinedNames.contains { PersonAliasNormalizer.normalize($0) == key }
    }

    private static func speaker(for proposal: SpeakerNameProposal, in speakers: [Speaker]) -> Speaker? {
        speakers.first { $0.id == proposal.speakerID && $0.label == proposal.speakerLabel && !$0.isMe }
    }
}

extension SpeakerNameProposal {
    /// The one-tap chip a stored suggestion becomes, with the evidence it was verified against.
    public var nameSuggestion: MeetingNameSuggestion {
        MeetingNameSuggestion(
            label: speakerLabel,
            name: name,
            evidence: source == .transcript
                ? .transcript(evidence ?? name)
                : .calendarCandidate(evidence ?? name))
    }
}

/// Writes a meeting's summary again from its current cast, in the background.
public protocol SummaryRegenerationQueueing: Sendable {
    /// False when no summary can be written now (no transcript or engine).
    func requeueSummary(for meetingID: MeetingID) async throws -> Bool
}

public enum ResolveAutomaticSpeakerNameAction: Equatable, Sendable {
    /// The name stays; the Undo goes away.
    case keep
    /// The label comes back, in the transcript and in the summary.
    case undo
}

public struct ResolveAutomaticSpeakerNameRequest: Sendable {
    public let meetingID: MeetingID
    public let speakerID: SpeakerID
    public let action: ResolveAutomaticSpeakerNameAction

    public init(meetingID: MeetingID, speakerID: SpeakerID, action: ResolveAutomaticSpeakerNameAction) {
        self.meetingID = meetingID
        self.speakerID = speakerID
        self.action = action
    }
}

public enum ResolveAutomaticSpeakerNameError: Error, Equatable, LocalizedError, Sendable {
    case meetingNotFound
    /// Nothing named this speaker automatically, or it was already resolved.
    case nothingToUndo
    /// The speaker was renamed or relabeled since the name was applied.
    case speakerChanged

    public var errorDescription: String? {
        switch self {
        case .meetingNotFound: "The meeting no longer exists."
        case .nothingToUndo: "This name was already kept or undone."
        case .speakerChanged: "This speaker was renamed since. Rename it again to change it."
        }
    }
}

/// Keeps or undoes one name applied without a tap. Undo clears the name only
/// while the speaker still carries it, declines it for the meeting and carries
/// the label back into the summary text in one transaction. A name that is
/// part of a longer name in the meeting cannot be told apart in the text, so
/// the summary is written again instead.
public struct ResolveAutomaticSpeakerName: ApplicationUseCase {
    private let library: QueryMeetingLibrary
    private let summaries: any SummaryRewriteStore
    private let proposals: any SpeakerNameProposalStore
    private let candidates: (any MeetingNameCandidateProviding)?
    private let regeneration: (any SummaryRegenerationQueueing)?
    private let ownerName: @Sendable () async -> String?
    private let now: @Sendable () -> Date

    public init(
        library: QueryMeetingLibrary,
        summaries: any SummaryRewriteStore,
        proposals: any SpeakerNameProposalStore,
        candidates: (any MeetingNameCandidateProviding)? = nil,
        regeneration: (any SummaryRegenerationQueueing)? = nil,
        ownerName: @escaping @Sendable () async -> String? = { nil },
        now: @escaping @Sendable () -> Date = { Date() }
    ) {
        self.library = library
        self.summaries = summaries
        self.proposals = proposals
        self.candidates = candidates
        self.regeneration = regeneration
        self.ownerName = ownerName
        self.now = now
    }

    public static func local(
        store: MeetingStore,
        candidates: (any MeetingNameCandidateProviding)? = nil,
        regeneration: (any SummaryRegenerationQueueing)? = nil,
        ownerName: @escaping @Sendable () async -> String? = { nil }
    ) -> Self {
        Self(
            library: .local(store: store), summaries: store, proposals: store,
            candidates: candidates, regeneration: regeneration, ownerName: ownerName)
    }

    public func execute(
        _ request: ResolveAutomaticSpeakerNameRequest
    ) async throws -> SpeakerRenameSummaryOutcome {
        switch request.action {
        case .keep:
            guard try await proposals.speakerNameProposals(for: request.meetingID).contains(where: {
                $0.speakerID == request.speakerID && $0.state == .applied
            }) else { throw ResolveAutomaticSpeakerNameError.nothingToUndo }
            try await proposals.removeSpeakerNameProposal(
                meetingID: request.meetingID, speakerID: request.speakerID)
            return .unchanged
        case .undo:
            return try await undo(request)
        }
    }

    private func undo(_ request: ResolveAutomaticSpeakerNameRequest) async throws -> SpeakerRenameSummaryOutcome {
        guard let detail = try await library.detail(request.meetingID) else {
            throw ResolveAutomaticSpeakerNameError.meetingNotFound
        }
        guard let pending = try await proposals.speakerNameProposals(for: request.meetingID).first(where: {
            $0.speakerID == request.speakerID && $0.state == .applied
        }) else { throw ResolveAutomaticSpeakerNameError.nothingToUndo }
        let longerNames = await longerNames(containing: pending, in: detail)
        if detail.summary != nil, !longerNames.isEmpty, let regeneration {
            _ = try await clear(request, summaryRewrite: nil)
            do {
                if try await regeneration.requeueSummary(for: request.meetingID) { return .regenerating }
                // Nothing can write it again: carry the label into the text instead.
                let version = try await ApplySpeakerRenameToSummary(store: summaries).execute(
                    meetingID: request.meetingID, from: pending.name, to: pending.speakerLabel,
                    sparing: longerNames)
                return version.map { .updated(version: $0) } ?? .unchanged
            } catch {
                return .failed
            }
        }
        let version = try await clear(request) { draft, applied in
            SummarySpeakerRename.renamed(draft, from: applied.name, to: applied.speakerLabel, sparing: longerNames)
        }
        return version.map { .updated(version: $0) } ?? .unchanged
    }

    /// The name, its decline and the summary text change in one transaction.
    private func clear(
        _ request: ResolveAutomaticSpeakerNameRequest,
        summaryRewrite: (@Sendable (SummaryDraft, SpeakerNameProposal) -> SummaryDraft?)?
    ) async throws -> Int? {
        switch try await proposals.undoAutomaticSpeakerName(
            meetingID: request.meetingID, speakerID: request.speakerID, at: now(),
            summaryRewrite: summaryRewrite) {
        case .undone(_, let version): version
        case .nothingToUndo: throw ResolveAutomaticSpeakerNameError.nothingToUndo
        case .changed: throw ResolveAutomaticSpeakerNameError.speakerChanged
        }
    }

    /// Other speakers' names and calendar invitees' full names that contain this one.
    private func longerNames(
        containing applied: SpeakerNameProposal,
        in detail: MeetingLibraryDetail
    ) async -> [String] {
        var names = detail.speakers.filter { $0.id != applied.speakerID }.compactMap(\.displayName)
        if let candidates {
            names += await candidates.candidates(around: detail.meeting.startedAt).names
        }
        if let owner = await ownerName() {
            names.append(owner)
        }
        return names.filter { SummarySpeakerRename.isPartOfAnotherName(applied.name, among: [$0]) }
    }
}
