import ApplicationKit
import Foundation
import PortavozCore

/// One unnamed remote speaker surfaced on Today's to-do list.
public struct TodaySpeakerRenameTarget: Identifiable, Equatable, Sendable {
    public let meetingID: MeetingID
    public let meetingTitle: String
    public let speakerID: SpeakerID
    public let label: String

    public init(meetingID: MeetingID, meetingTitle: String, speakerID: SpeakerID, label: String) {
        self.meetingID = meetingID
        self.meetingTitle = meetingTitle
        self.speakerID = speakerID
        self.label = label
    }

    public var id: String {
        "\(meetingID.rawValue.uuidString)-\(speakerID.rawValue.uuidString)"
    }
}

/// Local quote and 1-tap candidate names loaded for Today's inline rename popover.
public struct TodaySpeakerRenameContext: Equatable, Sendable {
    public let quote: String?
    /// The verified suggestion stored after capture, offered first.
    public let suggestion: MeetingNameSuggestion?
    public let candidates: [String]

    public init(quote: String?, suggestion: MeetingNameSuggestion? = nil, candidates: [String]) {
        self.quote = quote
        self.suggestion = suggestion
        self.candidates = candidates
    }

    public static let empty = TodaySpeakerRenameContext(quote: nil, candidates: [])
}

/// A Today rename the model still owns after its popover closes.
public enum TodaySpeakerRenameStatus: Equatable, Sendable {
    case saving
    case failed(String)

    public var failureMessage: String? {
        if case .failed(let message) = self { return message }
        return nil
    }
}

public enum TodaySpeakerRenameOutcome: Equatable, Sendable {
    case saved
    case failed(String)
}

/// Localized copy for every way a Today rename can be refused.
public enum TodaySpeakerRenameMessages {
    public static func describe(_ error: any Error) -> String {
        switch error as? RenameMeetingSpeakerError {
        case .meetingNotFound:
            L10n.text("This meeting was deleted. Nothing was renamed.")
        case .speakerNotFound, .speakerChanged:
            L10n.text("This speaker changed since Today loaded. Open the meeting to rename it.")
        case .alreadyNamed(let name):
            L10n.format("This speaker is already named %@.", name)
        case .emptyName:
            L10n.text("Enter a name.")
        case .nameInUse(let name):
            L10n.format("Another speaker in this meeting is already named %@.", name)
        case .ownerName:
            L10n.text("That’s your name. Choose who this speaker is.")
        case nil:
            L10n.format("Could not save name: %@", error.localizedDescription)
        }
    }

    public static var busy: String {
        L10n.text("Still saving the previous name.")
    }

    public static var summaryNotUpdated: String {
        L10n.text("Name saved, but the summary still shows the old label.")
    }
}

/// Prioritizes local name candidates for an unnamed speaker: overlapping
/// calendar attendees first, then remembered voices, excluding the owner and
/// names already assigned in the same meeting. Names compare like the rename
/// validation does, so a candidate is never one the save would refuse.
public enum TodaySpeakerRenameCandidates {
    public static func prioritized(
        calendar: [String],
        remembered: [String],
        takenNames: [String],
        ownerName: String?,
        limit: Int = 6
    ) -> [String] {
        let takenKeys = Set(takenNames.compactMap(PersonAliasNormalizer.normalize))
        return SpeakerNameCandidates.merge([(.invitee, calendar), (.rememberedVoice, remembered)], ownerName: ownerName)
            .filter { !takenKeys.contains($0.key) }
            .prefix(limit)
            .map(\.name)
    }
}
