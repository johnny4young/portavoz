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

/// Attendee names of the calendar events matched around a meeting, one list
/// per event, so policy can tell a single 1:1 from overlapping bookings.
public struct MeetingNameCandidates: Equatable, Sendable {
    public let events: [[String]]
    /// False when `events` may not be exactly who joined: a single name is then
    /// only a suggestion, never a one-to-one to apply.
    public let guestsAreCertain: Bool

    public init(events: [[String]], guestsAreCertain: Bool = true) {
        self.events = events
        self.guestsAreCertain = guestsAreCertain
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
    func candidates(for meetingID: MeetingID, around date: Date) async -> MeetingNameCandidates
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
    /// Names already refused in this meeting; never suggested again.
    public let declinedNames: [String]

    public init(
        meetingID: MeetingID,
        ownerName: String? = nil,
        allowsModel: Bool = true,
        excludedEntityNames: Set<String> = [],
        declinedNames: [String] = []
    ) {
        self.meetingID = meetingID
        self.ownerName = ownerName
        self.allowsModel = allowsModel
        self.excludedEntityNames = excludedEntityNames
        self.declinedNames = declinedNames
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
        let unnamedLabels = Self.unnamedLabels(detail.speakers)
        guard !unnamedLabels.isEmpty else { return [] }

        let matched = await candidates.candidates(for: detail.meeting.id, around: detail.meeting.startedAt)
        let attendeeCandidates = matched.names
        let takenNames = detail.speakers.compactMap(\.displayName)
        func allowed(_ suggestions: [MeetingNameSuggestion]) -> [MeetingNameSuggestion] {
            suggestions.filter { !SpeakerNameProposalPolicy.isDeclined($0.name, in: request.declinedNames) }
        }
        // Overlapping bookings can't say which invitee joined, so only a
        // single matched event may skip the model.
        let oneOnOne = matched.events.count != 1 ? [] : allowed([Self.deterministicOneOnOneSuggestion(
            unnamedLabels: unnamedLabels,
            attendeeCandidates: matched.events[0],
            ownerName: request.ownerName,
            takenNames: takenNames,
            excludedEntityNames: request.excludedEntityNames)].compactMap(\.self))
        // With any doubt the transcript is asked first, and the invitee stands in when
        // it names nobody or cannot be read.
        if !oneOnOne.isEmpty, Self.namesOnlyWhoJoined(
            matched, ownerName: request.ownerName, excludedEntityNames: request.excludedEntityNames) {
            return oneOnOne
        }
        // Only the model's reading leaves out voices without a line.
        let activeSpeakers = detail.activeSpeakers
        let activeUnnamed = Self.unnamedLabels(activeSpeakers)
        guard request.allowsModel, !activeUnnamed.isEmpty else { return oneOnOne }
        let segments = try detail.transcriptGenerationMaterial().segments
        let proposals: [MeetingNameProposal]
        do {
            proposals = try await proposer.proposeNames(
                segments: segments,
                speakers: activeSpeakers,
                attendeeCandidates: attendeeCandidates)
        } catch {
            // Cancelled or deferred work must reach the caller, which asks again.
            if oneOnOne.isEmpty || Task.isCancelled || error is CancellationError
                || error is any PostCaptureDeferrableError { throw error }
            return oneOnOne
        }
        let verified = allowed(Self.verified(
            proposals,
            transcriptLines: segments.map(\.text),
            unnamedLabels: activeUnnamed,
            attendeeCandidates: attendeeCandidates,
            ownerName: request.ownerName,
            takenNames: takenNames,
            excludedEntityNames: request.excludedEntityNames))
        return verified.isEmpty ? oneOnOne : verified
    }

    /// The one test for applying a calendar name without a tap: the guest list is
    /// certain, and the one-to-one rule skips nobody in it on a guess. A guest who
    /// only resembles the owner, or matches a glossary term, may be another person.
    static func namesOnlyWhoJoined(
        _ matched: MeetingNameCandidates, ownerName: String?, excludedEntityNames: Set<String>
    ) -> Bool {
        let owner = ownerName.flatMap(PersonAliasNormalizer.displayName).map(nameKey)
        return matched.guestsAreCertain && matched.names.allSatisfy { raw in
            guard let name = PersonAliasNormalizer.displayName(raw) else { return false }
            return nameKey(name) == owner
                || !isOwnerAddressed(name, owner: ownerName) && !isExcludedEntity(name, excluded: excludedEntityNames)
        }
    }

    private static func unnamedLabels(_ speakers: [Speaker]) -> Set<String> {
        Set(speakers.lazy.filter { !$0.isMe && $0.displayName == nil }.map(\.label))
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
        guard unnamedLabels.count == 1, let onlyLabel = unnamedLabels.first else {
            return nil
        }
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
        guard eligible.count == 1 else { return nil }
        let onlyAttendee = eligible[0]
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
