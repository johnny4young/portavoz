import Foundation
import GRDB
import PortavozCore

/// The refined cast with the names it inherits from the live cast, and the
/// automatic names whose Undo moves with them to the new voice.
struct RefinedNameCarry {
    let speakers: [Speaker]
    let movedUndos: [(from: SpeakerID, to: SpeakerNameProposal)]
}

extension MeetingStore {
    /// Reads the cast as it stands inside the install transaction, so a rename,
    /// a moved line or a merged voice made while Refine ran is what carries.
    static func carryLiveNames(
        into install: RefinedCastInstall,
        in db: Database
    ) throws -> RefinedNameCarry {
        let key = install.meetingID.rawValue.uuidString
        let live = try SpeakerRecord
            .filter(Column("meetingID") == key)
            .filter(Column("deletedAt") == nil)
            .fetchAll(db)
            .map { try $0.speaker }
        let inherited = RefinedSpeakerNameCarryOver.inheritance(
            from: live,
            oldRows: try liveReadingRows(install.meetingID, in: db),
            to: install.speakers,
            newSegments: install.segments)
        guard !inherited.isEmpty else { return RefinedNameCarry(speakers: install.speakers, movedUndos: []) }

        let undoable = try Row.fetchAll(
            db,
            sql: "SELECT * FROM speakerNameProposal WHERE meetingID = ? AND state = ?",
            arguments: [key, SpeakerNameProposalState.applied.rawValue]
        ).map(speakerNameProposal)
        var moved: [(from: SpeakerID, to: SpeakerNameProposal)] = []
        let speakers = install.speakers.map { speaker in
            guard let old = inherited[speaker.id] else { return speaker }
            var copy = speaker
            copy.displayName = old.displayName
            copy.personID = old.personID
            if let applied = undoable.first(where: {
                $0.speakerID == old.id && $0.speakerLabel == old.label && $0.name == old.displayName
            }) {
                moved.append((old.id, SpeakerNameProposal(
                    meetingID: applied.meetingID, speakerID: speaker.id, speakerLabel: speaker.label,
                    name: applied.name, source: applied.source, evidence: applied.evidence,
                    state: applied.state, createdAt: applied.createdAt)))
            }
            return copy
        }
        return RefinedNameCarry(speakers: speakers, movedUndos: moved)
    }

    /// Re-keys each moved automatic name once its new voice row exists.
    static func moveUndos(_ carry: RefinedNameCarry, meetingID: MeetingID, in db: Database) throws {
        for move in carry.movedUndos {
            try deleteProposal(meetingID: meetingID, speakerID: move.from, db: db)
            try upsert(move.to, in: db)
        }
    }

    /// The corrected reading; the accepted segments when its history does not compose.
    private static func liveReadingRows(_ id: MeetingID, in db: Database) throws -> [TranscriptRow] {
        if let rows = try? readableRows(in: db, for: [id])[id] { return rows }
        return try SegmentRecord
            .filter(Column("meetingID") == id.rawValue.uuidString)
            .filter(Column("deletedAt") == nil)
            .fetchAll(db)
            .map { TranscriptRow(segment: try $0.segment) }
    }
}
