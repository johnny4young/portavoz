import Foundation
import PortavozCore
import StorageKit

/// A name the user may pick when naming a voice, with where it came from.
public struct SpeakerNameCandidate: Equatable, Hashable, Sendable, Identifiable {
    /// Ordered by how likely the name belongs to this meeting.
    public enum Source: Int, Comparable, Sendable {
        case invitee
        case previousCast
        case rememberedVoice
        case person
        case recent

        public static func < (lhs: Self, rhs: Self) -> Bool { lhs.rawValue < rhs.rawValue }
    }

    public let name: String
    public let source: Source
    /// Folded case, diacritics and width: two spellings with one key are one name.
    public let key: String

    public var id: String { key }

    public init?(name: String, source: Source) {
        guard let display = PersonAliasNormalizer.displayName(name),
              let key = PersonAliasNormalizer.normalize(display)
        else { return nil }
        self.name = display
        self.source = source
        self.key = key
    }
}

/// Names Portavoz already knows, read in one pass for one meeting.
public struct KnownSpeakerNames: Equatable, Sendable {
    public let meetingStartedAt: Date
    /// Names this meeting's cast carried before a Refine replaced it, newest first.
    public let previousCast: [String]
    /// Preferred names of confirmed people, most recently touched first.
    public let people: [String]
    /// Names given to voices in other meetings, most recent meeting first.
    public let recent: [String]

    public init(meetingStartedAt: Date, previousCast: [String], people: [String], recent: [String]) {
        self.meetingStartedAt = meetingStartedAt
        self.previousCast = previousCast
        self.people = people
        self.recent = recent
    }
}

public protocol KnownSpeakerNameReading: Sendable {
    /// Nil when the meeting does not exist.
    func knownSpeakerNames(for meetingID: MeetingID, recentLimit: Int) async throws -> KnownSpeakerNames?
}

public enum SpeakerNameCandidates {
    /// One entry per name, from the most likely source; never the owner.
    public static func merge(
        invitees: [String],
        rememberedVoices: [String],
        known: KnownSpeakerNames,
        ownerName: String?
    ) -> [SpeakerNameCandidate] {
        merge([
            (.invitee, invitees), (.previousCast, known.previousCast), (.rememberedVoice, rememberedVoices),
            (.person, known.people), (.recent, known.recent)
        ], ownerName: ownerName)
    }

    /// Names in the order given, one entry per folded name; never the owner.
    public static func merge(
        _ sources: [(SpeakerNameCandidate.Source, [String])],
        ownerName: String?
    ) -> [SpeakerNameCandidate] {
        let owner = ownerName.flatMap(PersonAliasNormalizer.normalize)
        var seen = Set<String>()
        var merged: [SpeakerNameCandidate] = []
        for (source, names) in sources {
            for name in names {
                guard let candidate = SpeakerNameCandidate(name: name, source: source),
                      candidate.key != owner,
                      seen.insert(candidate.key).inserted
                else { continue }
                merged.append(candidate)
            }
        }
        return merged
    }

    /// Candidates for what the user typed: names that start with it, then
    /// names with a word that starts with it, then names that contain it.
    public static func matching(
        _ candidates: [SpeakerNameCandidate],
        query: String,
        limit: Int = 8
    ) -> [SpeakerNameCandidate] {
        guard let typed = PersonAliasNormalizer.normalize(query) else {
            return Array(candidates.prefix(limit))
        }
        func rank(_ candidate: SpeakerNameCandidate) -> Int? {
            if candidate.key.hasPrefix(typed) { return 0 }
            let words = candidate.key.split(separator: " ")
            if words.contains(where: { $0.hasPrefix(typed) }) { return 1 }
            return candidate.key.contains(typed) ? 2 : nil
        }
        return candidates.enumerated()
            .compactMap { offset, candidate in rank(candidate).map { (rank: $0, offset: offset, candidate) } }
            .sorted { ($0.rank, $0.offset) < ($1.rank, $1.offset) }
            .prefix(limit)
            .map(\.2)
    }

    /// A known name one or two typos away from what the user typed, so
    /// "Alejandro Gonzales" offers "Alejandro Gonzalez" instead of a second person.
    /// A name another voice already carries is never offered, but still counts as an exact match.
    public static func closeMatch(
        for typed: String,
        in candidates: [SpeakerNameCandidate],
        excluding takenKeys: Set<String> = []
    ) -> SpeakerNameCandidate? {
        guard let key = PersonAliasNormalizer.normalize(typed), key.count >= 4,
              !candidates.contains(where: { $0.key == key })
        else { return nil }
        let allowed = key.count >= 8 ? 2 : 1
        return candidates
            .filter { !takenKeys.contains($0.key) }
            .map { (candidate: $0, distance: editDistance(key, $0.key, limit: allowed)) }
            .filter { $0.distance <= allowed }
            .min { $0.distance < $1.distance }?
            .candidate
    }

    /// Levenshtein distance, stopping early once every path exceeds `limit`.
    static func editDistance(_ lhs: String, _ rhs: String, limit: Int) -> Int {
        let a = Array(lhs), b = Array(rhs)
        guard abs(a.count - b.count) <= limit else { return limit + 1 }
        guard !a.isEmpty, !b.isEmpty else { return max(a.count, b.count) }
        var previous = Array(0...b.count)
        for i in 1...a.count {
            var current = [i] + Array(repeating: 0, count: b.count)
            for j in 1...b.count {
                let substitution = previous[j - 1] + (a[i - 1] == b[j - 1] ? 0 : 1)
                current[j] = min(previous[j] + 1, current[j - 1] + 1, substitution)
            }
            if current.min() ?? 0 > limit { return limit + 1 }
            previous = current
        }
        return previous[b.count]
    }
}

/// Lists the names the rename sheet offers for one meeting: its calendar
/// invitees, names its cast had before a Refine, remembered voices, confirmed
/// people, and names used in recent meetings. Reading never prompts for
/// calendar access.
public struct ListSpeakerNameCandidates: ApplicationUseCase {
    public static let recentLimit = 200

    private let names: any KnownSpeakerNameReading
    private let calendar: any MeetingNameCandidateProviding
    private let rememberedVoices: @Sendable () async -> [String]
    private let ownerName: @Sendable () async -> String?

    public init(
        names: any KnownSpeakerNameReading,
        calendar: any MeetingNameCandidateProviding,
        rememberedVoices: @escaping @Sendable () async -> [String] = { [] },
        ownerName: @escaping @Sendable () async -> String?
    ) {
        self.names = names
        self.calendar = calendar
        self.rememberedVoices = rememberedVoices
        self.ownerName = ownerName
    }

    public func execute(_ meetingID: MeetingID) async throws -> [SpeakerNameCandidate] {
        guard let known = try await names.knownSpeakerNames(for: meetingID, recentLimit: Self.recentLimit)
        else { return [] }
        let invitees = await calendar.candidates(for: meetingID, around: known.meetingStartedAt).names
        return SpeakerNameCandidates.merge(
            invitees: invitees, rememberedVoices: await rememberedVoices(), known: known,
            ownerName: await ownerName())
    }
}

extension MeetingStore: KnownSpeakerNameReading {
    public func knownSpeakerNames(for meetingID: MeetingID, recentLimit: Int) async throws -> KnownSpeakerNames? {
        try await storedSpeakerNames(for: meetingID, recentLimit: recentLimit).map {
            KnownSpeakerNames(
                meetingStartedAt: $0.meetingStartedAt, previousCast: $0.previousCast,
                people: $0.people, recent: $0.recent)
        }
    }
}
