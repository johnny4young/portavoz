import Foundation
import PortavozCore

/// Trusted source material independently derived by the application workflow.
/// Generator-authored prose never crosses this boundary as evidence.
public enum MeetingNameSuggestionEvidence: Equatable, Sendable {
    case transcript(String)
    case calendarCandidate(String)
}

/// A verified display-name suggestion for one currently unnamed meeting
/// speaker. Suggestions are inert until the user explicitly accepts one;
/// only deterministic evidence is ever applied automatically (see
/// `NameSpeakersBeforeSummary`), and that can be undone.
public struct MeetingNameSuggestion: Equatable, Sendable {
    public let label: String
    public let name: String
    public let evidence: MeetingNameSuggestionEvidence

    public init(
        label: String,
        name: String,
        evidence: MeetingNameSuggestionEvidence
    ) {
        self.label = label
        self.name = name
        self.evidence = evidence
    }
}

/// Untrusted output from a concrete name generator. Evidence is deliberately
/// absent: the application workflow derives it from admitted local inputs.
public struct MeetingNameProposal: Equatable, Sendable {
    public let label: String
    public let name: String

    public init(label: String, name: String) {
        self.label = label
        self.name = name
    }
}

/// Who the calendar events matched around a meeting invited. `guestCount` alone
/// says how many people that is; the names only say what to call them.
public struct MeetingNameCandidates: Equatable, Sendable {
    /// Attendee names, one list per event.
    public let events: [[String]]
    /// Distinct people other than the user invited across those events.
    public let guestCount: Int

    public init(events: [[String]], guestCount: Int) {
        self.events = events
        self.guestCount = guestCount
    }

    /// Every attendee once across all matched events, first occurrence first.
    public var names: [String] {
        var seen: Set<String> = []
        return events.joined().filter { seen.insert($0.lowercased()).inserted }
    }
}

/// Supplies possible participant names around a meeting without exposing the
/// concrete calendar framework or its authorization state.
public protocol MeetingNameCandidateProviding: Sendable {
    func candidates(around date: Date) async -> MeetingNameCandidates
}

/// Produces untrusted name proposals. The application workflow verifies every
/// result against the complete transcript and candidate set before returning it.
public protocol MeetingSpeakerNameProposing: Sendable {
    func proposeNames(
        segments: [TranscriptSegment],
        speakers: [Speaker],
        attendeeCandidates: [String]
    ) async throws -> [MeetingNameProposal]
}

public struct SuggestMeetingSpeakerNamesRequest: Sendable {
    public let meetingID: MeetingID
    /// The device owner's display name. Participants address the owner by
    /// name constantly, so an owner-name proposal for a remote speaker is
    /// almost always the model misreading who a mention belongs to.
    public let ownerName: String?
    /// False runs only the no-model calendar 1:1 rule.
    public let allowsModel: Bool
    /// Normalized names/aliases of `.organization` and `.product` glossary entries
    /// that must never be proposed as human speaker names.
    public let excludedEntityNames: Set<String>

    public init(
        meetingID: MeetingID,
        ownerName: String? = nil,
        allowsModel: Bool = true,
        excludedEntityNames: Set<String> = []
    ) {
        self.meetingID = meetingID
        self.ownerName = ownerName
        self.allowsModel = allowsModel
        self.excludedEntityNames = excludedEntityNames
    }
}

public enum SuggestMeetingSpeakerNamesError: Error, Equatable, LocalizedError, Sendable {
    case meetingNotFound

    public var errorDescription: String? {
        switch self {
        case .meetingNotFound:
            "The meeting no longer exists."
        }
    }
}

/// Coordinates coherent meeting reads, calendar-backed candidates, generation,
/// and never-trust verification. It only proposes: whatever applies a name
/// automatically does so from deterministic evidence alone, undoably.
public struct SuggestMeetingSpeakerNames: ApplicationUseCase {
    private let library: QueryMeetingLibrary
    private let candidates: any MeetingNameCandidateProviding
    private let proposer: any MeetingSpeakerNameProposing

    public init(
        library: QueryMeetingLibrary,
        candidates: any MeetingNameCandidateProviding,
        proposer: any MeetingSpeakerNameProposing
    ) {
        self.library = library
        self.candidates = candidates
        self.proposer = proposer
    }

    public func execute(
        _ request: SuggestMeetingSpeakerNamesRequest
    ) async throws -> [MeetingNameSuggestion] {
        guard let detail = try await library.detail(request.meetingID) else {
            throw SuggestMeetingSpeakerNamesError.meetingNotFound
        }
        let mergedIDs = Set(MeetingVoiceMerges.merged(
            segments: detail.segments,
            corrections: detail.corrections,
            meetingID: detail.meeting.id,
            revision: detail.meeting.transcriptRevision,
            speakers: detail.speakers).map(\.voiceID))
        let activeSpeakers = detail.speakers.filter { !mergedIDs.contains($0.id) }
        let unnamedLabels = Set(activeSpeakers.lazy.filter {
            !$0.isMe && $0.displayName == nil
        }.map(\.label))
        guard !unnamedLabels.isEmpty else { return [] }

        let matched = await candidates.candidates(around: detail.meeting.startedAt)
        let attendeeCandidates = matched.names
        let takenNames = activeSpeakers.compactMap(\.displayName)
        if let oneOnOne = Self.calendarSuggestion(
            matched,
            unnamedLabels: unnamedLabels,
            namedVoices: activeSpeakers.filter { !$0.isMe }.compactMap(\.displayName),
            ownerName: request.ownerName,
            takenNames: takenNames,
            excludedEntityNames: request.excludedEntityNames) {
            return [oneOnOne]
        }
        guard request.allowsModel else { return [] }
        let composedSegments = try TranscriptCorrectionPolicy.applyingSpeakerCorrections(
            to: detail.segments,
            corrections: detail.corrections,
            meetingID: detail.meeting.id,
            baseTranscriptRevision: detail.meeting.transcriptRevision)
        let proposals = try await proposer.proposeNames(
            segments: composedSegments,
            speakers: activeSpeakers,
            attendeeCandidates: attendeeCandidates)
        return Self.verified(
            proposals,
            transcriptLines: detail.segments.map(\.text),
            unnamedLabels: unnamedLabels,
            attendeeCandidates: attendeeCandidates,
            ownerName: request.ownerName,
            takenNames: takenNames,
            excludedEntityNames: request.excludedEntityNames)
    }

    /// The non-owner, non-taken invitees of one calendar event, each once.
    static func eligibleInvitees(
        attendeeCandidates: [String],
        ownerName: String? = nil,
        takenNames: [String] = [],
        excludedEntityNames: Set<String> = []
    ) -> [String] {
        let taken = Set(takenNames.compactMap {
            PersonAliasNormalizer.displayName($0).map(nameKey)
        })
        var seenKeys: Set<String> = []
        var eligible: [String] = []
        for raw in attendeeCandidates {
            guard let name = PersonAliasNormalizer.displayName(raw) else { continue }
            let key = nameKey(name)
            guard !taken.contains(key),
                  !isExcludedEntity(name, excluded: excludedEntityNames),
                  !isOwnerAddressed(name, owner: ownerName),
                  seenKeys.insert(key).inserted
            else { continue }
            eligible.append(name)
        }
        return eligible
    }

    /// Names the one unnamed voice after the one guest no voice is named after.
    /// Overlapping bookings can't say which invitee joined, and every guest
    /// counts, including those whose name can't be used or is the owner's.
    static func calendarSuggestion(
        _ matched: MeetingNameCandidates,
        unnamedLabels: Set<String>,
        namedVoices: [String],
        ownerName: String?,
        takenNames: [String],
        excludedEntityNames: Set<String>
    ) -> MeetingNameSuggestion? {
        guard matched.events.count == 1 else { return nil }
        let guestsWithAVoice = Set(namedVoices.compactMap(PersonAliasNormalizer.normalize))
            .intersection(matched.names.compactMap(PersonAliasNormalizer.normalize))
        guard matched.guestCount - guestsWithAVoice.count == 1 else { return nil }
        return deterministicOneOnOneSuggestion(
            unnamedLabels: unnamedLabels,
            attendeeCandidates: matched.names,
            ownerName: ownerName,
            takenNames: takenNames,
            excludedEntityNames: excludedEntityNames)
    }

    /// Deterministic 1:1 calendar shortcut: when exactly one remote speaker is
    /// unnamed and the one matched calendar event names exactly one eligible
    /// non-owner, non-taken attendee, return it as a reviewable suggestion
    /// without invoking any LLM.
    public static func deterministicOneOnOneSuggestion(
        unnamedLabels: Set<String>,
        attendeeCandidates: [String],
        ownerName: String? = nil,
        takenNames: [String] = [],
        excludedEntityNames: Set<String> = []
    ) -> MeetingNameSuggestion? {
        guard unnamedLabels.count == 1,
              let onlyLabel = unnamedLabels.first
        else { return nil }
        let eligible = eligibleInvitees(
            attendeeCandidates: attendeeCandidates,
            ownerName: ownerName,
            takenNames: takenNames,
            excludedEntityNames: excludedEntityNames)
        guard eligible.count == 1, let onlyAttendee = eligible.first else { return nil }
        return MeetingNameSuggestion(
            label: onlyLabel,
            name: onlyAttendee,
            evidence: .calendarCandidate(onlyAttendee))
    }

    static func verified(
        _ proposals: [MeetingNameProposal],
        transcriptLines: [String],
        unnamedLabels: Set<String>,
        attendeeCandidates: [String],
        ownerName: String? = nil,
        takenNames: [String] = [],
        excludedEntityNames: Set<String> = []
    ) -> [MeetingNameSuggestion] {
        let transcriptLines = transcriptLines.compactMap(PersonAliasNormalizer.displayName)
        let candidates = attendeeCandidates.compactMap(PersonAliasNormalizer.displayName)
        // The same proposed name on two DISTINCT eligible speakers is
        // evidence for neither: "the name appears in the transcript" cannot
        // pick between them, and the field failure mode is the owner's name
        // spreading over the cast. A repeat of one (label, name) pair, or a
        // proposal on an ineligible label ("Me", already named), does not
        // poison a valid one.
        var labelsByName: [String: Set<String>] = [:]
        for proposal in proposals {
            let label = proposal.label.trimmingCharacters(in: .whitespacesAndNewlines)
            guard unnamedLabels.contains(label),
                let name = PersonAliasNormalizer.displayName(proposal.name)
            else { continue }
            labelsByName[nameKey(name), default: []].insert(label)
        }
        let ambiguous = Set(labelsByName.filter { $0.value.count > 1 }.keys)
        let taken = Set(takenNames.compactMap {
            PersonAliasNormalizer.displayName($0).map(nameKey)
        })
        var admittedLabels: Set<String> = []
        var suggestions: [MeetingNameSuggestion] = []

        for proposal in proposals {
            let label = proposal.label.trimmingCharacters(in: .whitespacesAndNewlines)
            guard let name = PersonAliasNormalizer.displayName(proposal.name),
                  unnamedLabels.contains(label),
                  !admittedLabels.contains(label),
                  !ambiguous.contains(nameKey(name)),
                  !taken.contains(nameKey(name)),
                  !isExcludedEntity(name, excluded: excludedEntityNames),
                  !isOwnerAddressed(name, owner: ownerName)
            else {
                continue
            }

            let evidence: MeetingNameSuggestionEvidence?
            if let line = transcriptLines.first(where: {
                PersonNameEvidenceMatcher.contains(name, in: $0)
            }) {
                evidence = .transcript(line)
            } else if let candidate = candidates.first(where: {
                PersonNameEvidenceMatcher.contains(name, in: $0)
            }) {
                evidence = .calendarCandidate(candidate)
            } else {
                evidence = nil
            }

            guard let evidence else { continue }
            admittedLabels.insert(label)
            suggestions.append(MeetingNameSuggestion(
                label: label,
                name: name,
                evidence: evidence))
        }
        return suggestions
    }

    private static func isExcludedEntity(_ name: String, excluded: Set<String>) -> Bool {
        guard !excluded.isEmpty, let normalized = PersonAliasNormalizer.normalize(name) else {
            return false
        }
        return excluded.contains(normalized)
    }

    /// Case- and diacritic-folded identity for a display name.
    private static func nameKey(_ name: String) -> String {
        name.folding(options: [.caseInsensitive, .diacriticInsensitive], locale: nil)
            .lowercased()
    }

    /// A proposal that matches the owner's name — or is a 4+ character short
    /// form of its first token ("John" for "Johnny") — reads as participants
    /// addressing the owner, not as another person's identity. A genuine
    /// distinct participant sharing that prefix loses only the automatic
    /// suggestion, never the manual rename.
    static func isOwnerAddressed(_ name: String, owner: String?) -> Bool {
        guard let owner,
            let ownerNormalized = PersonAliasNormalizer.displayName(owner)
        else { return false }
        let proposalKey = nameKey(name)
        let ownerKey = nameKey(ownerNormalized)
        if proposalKey == ownerKey { return true }
        guard
            let proposalFirst = proposalKey
                .split(whereSeparator: { !$0.isLetter && !$0.isNumber }).first,
            let ownerFirst = ownerKey
                .split(whereSeparator: { !$0.isLetter && !$0.isNumber }).first
        else { return false }
        if proposalFirst == ownerFirst { return true }
        return proposalFirst.count >= 4 && ownerFirst.hasPrefix(proposalFirst)
    }
}
