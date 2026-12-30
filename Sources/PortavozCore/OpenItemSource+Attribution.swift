import Foundation

public extension OpenItemSource.Voice {
    init(_ speaker: Speaker) {
        self.init(
            speakerID: speaker.id, isMe: speaker.isMe, label: speaker.label,
            displayName: speaker.displayName, personID: speaker.personID)
    }
}

public extension OpenItemSource {
    /// The item's first evidence line still shown: its speaker as stored and
    /// after speaker corrections.
    struct EvidenceLine: Sendable, Equatable {
        public let storedSpeaker: SpeakerID?
        public let heardSpeaker: SpeakerID?
        public let start: TimeInterval

        public init(storedSpeaker: SpeakerID?, heardSpeaker: SpeakerID?, start: TimeInterval) {
            self.storedSpeaker = storedSpeaker
            self.heardSpeaker = heardSpeaker
            self.start = start
        }
    }

    /// The commitment an item became. `assigneeName` is the person's name,
    /// nil once that person is removed.
    struct Confirmation: Sendable, Equatable {
        public let assignee: CommitmentAssignee
        public let assigneeName: String?
        public let dueAt: Date?

        public init(assignee: CommitmentAssignee, assigneeName: String?, dueAt: Date?) {
            self.assignee = assignee
            self.assigneeName = assigneeName
            self.dueAt = dueAt
        }
    }

    /// Who said an item and who owns it, the same on every surface. A
    /// confirmed assignee wins, speaker or not; a proposal names its owner only
    /// when that voice is linked to a person, which is what confirming preloads.
    static func attributing(
        proposedOwner: SpeakerID?,
        line: EvidenceLine?,
        confirmation: Confirmation?,
        voices: [SpeakerID: Voice]
    ) -> OpenItemSource {
        let saidBy = line?.heardSpeaker.flatMap { voices[$0] }
        // The proposal's owner was read off the line's speaker before any speaker fix.
        let proposed = proposedOwner != nil && proposedOwner == line?.storedSpeaker
            ? line?.heardSpeaker : proposedOwner
        let proposedVoice = proposed.flatMap { voices[$0] }
        let owner: Voice?
        switch confirmation?.assignee {
        case .me:
            owner = Voice(speakerID: nil, isMe: true, label: "Me", displayName: nil)
        case .person(let personID):
            // A voice linked to the assignee lends its tint, the line's first; the name stays the person's.
            let linked = [saidBy, proposedVoice].lazy.compactMap(\.self).first { $0.personID == personID }
                ?? voices.values.filter { $0.personID == personID }.min { $0.label < $1.label }
            owner = confirmation?.assigneeName.map {
                Voice(speakerID: linked?.speakerID, isMe: false, label: $0, displayName: $0, personID: personID)
            }
        case .unassigned:
            owner = nil
        case nil:
            owner = proposedVoice?.personID == nil ? nil : proposedVoice
        }
        let proposedOwner: Voice? = confirmation == nil ? proposedVoice : nil
        return OpenItemSource(
            saidBy: saidBy,
            time: saidBy == nil ? nil : line.map { max(0, $0.start) },
            owner: owner,
            proposedOwner: proposedOwner,
            dueAt: confirmation?.dueAt,
            isConfirmed: confirmation != nil)
    }
}
