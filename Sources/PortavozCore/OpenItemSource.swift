import Foundation

/// Where an open to-do came from: who said it, when, who owns it and when it is due.
public struct OpenItemSource: Sendable, Equatable {
    /// A meeting's speaker, or the person a confirmed commitment is assigned to.
    public struct Voice: Sendable, Equatable {
        /// Nil for a commitment's assignee, who is a person rather than a voice.
        public let speakerID: SpeakerID?
        public let isMe: Bool
        public let label: String
        public let displayName: String?
        public let personID: PersonID?

        public init(
            speakerID: SpeakerID?, isMe: Bool, label: String, displayName: String?, personID: PersonID? = nil
        ) {
            self.speakerID = speakerID
            self.isMe = isMe
            self.label = label
            self.displayName = displayName
            self.personID = personID
        }

        func isSamePerson(as other: Voice) -> Bool {
            if isMe || other.isMe { return isMe == other.isMe }
            if let personID, personID == other.personID { return true }
            return speakerID != nil && speakerID == other.speakerID
        }
    }

    /// Whoever spoke the item's first evidence line, after speaker corrections.
    public let saidBy: Voice?
    /// Start of that line in the meeting.
    public let time: TimeInterval?
    /// Confirmed assignee, or a proposed voice linked to a Person (D687).
    public let owner: Voice?
    /// Unconfirmed speaker proposed as owner (including `Me`, voiceprint-named
    /// speakers without a linked `Person`, and unnamed remote voices like `S1`).
    public let proposedOwner: Voice?
    /// Due date of the confirmed commitment the item became.
    public let dueAt: Date?
    /// Radar settled the assignee, even when that is nobody.
    public let isConfirmed: Bool

    public init(
        saidBy: Voice?,
        time: TimeInterval?,
        owner: Voice?,
        proposedOwner: Voice? = nil,
        dueAt: Date?,
        isConfirmed: Bool = false
    ) {
        self.saidBy = saidBy
        self.time = time
        self.owner = owner
        self.proposedOwner = proposedOwner
        self.dueAt = dueAt
        self.isConfirmed = isConfirmed
    }

    /// Who Mine/Team sorts the item under. Never shown: only `owner` may be named (D687).
    public var effectiveOwner: Voice? {
        owner ?? proposedOwner
    }

    /// The owner asked for it when someone else said it.
    public var ownerSaidIt: Bool {
        guard let saidBy, let owner else { return true }
        return saidBy.isSamePerson(as: owner)
    }

    /// Same check using the effective owner (`owner ?? proposedOwner`).
    public var effectiveOwnerSaidIt: Bool {
        guard let saidBy, let assignee = effectiveOwner else { return true }
        return saidBy.isSamePerson(as: assignee)
    }
}
