import Foundation
import PortavozCore
import StorageKit

/// Conditional speaker rename: applies only while the stored speaker still
/// matches what the caller showed.
public protocol MeetingSpeakerRenaming: Sendable {
    func renameSpeaker(
        _ speakerID: SpeakerID,
        in meetingID: MeetingID,
        expectedLabel: String,
        expectedDisplayName: String?,
        to newName: String?
    ) async throws -> SpeakerRenameWrite
}

extension MeetingStore: MeetingSpeakerRenaming {}

public struct RenameMeetingSpeakerRequest: Sendable {
    public let meetingID: MeetingID
    public let speakerID: SpeakerID
    /// The label and name the caller displayed; the rename is refused when
    /// the stored speaker no longer matches them.
    public let expectedLabel: String
    public let expectedDisplayName: String?
    public let newName: String
    /// The device owner's name, never a valid name for another speaker.
    public let ownerName: String?

    public init(
        meetingID: MeetingID,
        speakerID: SpeakerID,
        expectedLabel: String,
        expectedDisplayName: String?,
        newName: String,
        ownerName: String?
    ) {
        self.meetingID = meetingID
        self.speakerID = speakerID
        self.expectedLabel = expectedLabel
        self.expectedDisplayName = expectedDisplayName
        self.newName = newName
        self.ownerName = ownerName
    }
}

public enum RenameMeetingSpeakerError: Error, Equatable, LocalizedError, Sendable {
    case meetingNotFound
    case speakerNotFound
    /// Someone named this speaker after the caller read it.
    case alreadyNamed(String)
    /// The speaker was relabeled (re-diarized) after the caller read it.
    case speakerChanged
    case emptyName
    /// Another speaker in the same meeting already carries this name.
    case nameInUse(String)
    case ownerName

    public var errorDescription: String? {
        switch self {
        case .meetingNotFound: "The meeting no longer exists."
        case .speakerNotFound: "This speaker is no longer in the meeting."
        case .alreadyNamed(let name): "This speaker was already named \(name)."
        case .speakerChanged: "This meeting's speakers changed."
        case .emptyName: "Enter a name."
        case .nameInUse(let name): "Another speaker in this meeting is already named \(name)."
        case .ownerName: "That is your own name."
        }
    }
}

/// Whether the stored summary now carries the new name.
public enum SpeakerRenameSummaryOutcome: Equatable, Sendable {
    case updated(version: Int)
    /// The summary never mentioned the old name, or there is no summary.
    case unchanged
    /// The name was saved but the summary still shows the old one.
    case failed
    /// The summary is being written again from the current cast.
    case regenerating
}

public struct RenameMeetingSpeakerResult: Sendable {
    public let speaker: Speaker
    public let summary: SpeakerRenameSummaryOutcome

    public init(speaker: Speaker, summary: SpeakerRenameSummaryOutcome) {
        self.speaker = speaker
        self.summary = summary
    }
}

/// Names one meeting speaker from a surface that showed a possibly stale
/// snapshot: validates the name like suggestions are, writes it with
/// compare-and-swap (naming a speaker what it is already called succeeds),
/// then carries it into the current summary.
public struct RenameMeetingSpeaker: ApplicationUseCase {
    private let library: QueryMeetingLibrary
    private let speakers: any MeetingSpeakerRenaming
    private let summaries: any SummaryRewriteStore
    /// The people invited around the meeting, whose full names the summary
    /// may carry next to the renamed speaker's.
    private let candidates: (any MeetingNameCandidateProviding)?

    public init(
        library: QueryMeetingLibrary,
        speakers: any MeetingSpeakerRenaming,
        summaries: any SummaryRewriteStore,
        candidates: (any MeetingNameCandidateProviding)? = nil
    ) {
        self.library = library
        self.speakers = speakers
        self.summaries = summaries
        self.candidates = candidates
    }

    public static func local(
        store: MeetingStore,
        candidates: (any MeetingNameCandidateProviding)? = nil
    ) -> Self {
        Self(library: .local(store: store), speakers: store, summaries: store, candidates: candidates)
    }

    public func execute(
        _ request: RenameMeetingSpeakerRequest
    ) async throws -> RenameMeetingSpeakerResult {
        guard let name = PersonAliasNormalizer.displayName(request.newName) else {
            throw RenameMeetingSpeakerError.emptyName
        }
        guard let detail = try await library.detail(request.meetingID) else {
            throw RenameMeetingSpeakerError.meetingNotFound
        }
        guard detail.speakers.contains(where: { $0.id == request.speakerID }) else {
            throw RenameMeetingSpeakerError.speakerNotFound
        }
        // The owner's name is caller input; the name-in-use check runs in the write.
        if request.ownerName.flatMap(PersonAliasNormalizer.normalize) == PersonAliasNormalizer.normalize(name) {
            throw RenameMeetingSpeakerError.ownerName
        }

        let renamed: Speaker
        switch try await speakers.renameSpeaker(
            request.speakerID,
            in: request.meetingID,
            expectedLabel: request.expectedLabel,
            expectedDisplayName: request.expectedDisplayName,
            to: name) {
        case .renamed(let speaker):
            renamed = speaker
        case .notFound:
            throw RenameMeetingSpeakerError.speakerNotFound
        case .nameInUse(let clashName):
            throw RenameMeetingSpeakerError.nameInUse(clashName)
        case .changed(let current):
            if let currentName = current.displayName.flatMap(PersonAliasNormalizer.displayName) {
                throw RenameMeetingSpeakerError.alreadyNamed(currentName)
            }
            throw RenameMeetingSpeakerError.speakerChanged
        }

        let oldName = request.expectedDisplayName.flatMap(PersonAliasNormalizer.displayName)
            ?? request.expectedLabel
        let targetName = renamed.displayName.flatMap(PersonAliasNormalizer.displayName) ?? name
        return RenameMeetingSpeakerResult(
            speaker: renamed,
            summary: await carryIntoSummary(
                meetingID: request.meetingID, detail: detail,
                from: oldName, to: targetName, ownerName: request.ownerName))
    }

    private func carryIntoSummary(
        meetingID: MeetingID,
        detail: MeetingLibraryDetail,
        from oldName: String,
        to newName: String,
        ownerName: String?
    ) async -> SpeakerRenameSummaryOutcome {
        guard oldName != newName else { return .unchanged }
        // "Ana" inside "Ana Lucia" belongs to someone else, so it stays.
        let longerNames = await SummarySpeakerRename.knownNames(
            in: detail, candidates: candidates, ownerName: ownerName)
        do {
            let version = try await ApplySpeakerRenameToSummary(store: summaries).execute(
                meetingID: meetingID, from: oldName, to: newName, sparing: longerNames)
            return version.map { .updated(version: $0) } ?? .unchanged
        } catch {
            return .failed
        }
    }
}
