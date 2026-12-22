import Foundation
import GRDB
import PortavozCore

extension MeetingStore {
    /// Atomically appends one immutable event and its ordered typed payload.
    /// Repeating the same event is idempotent; reusing its identity for other
    /// content fails closed.
    public func appendTranscriptCorrection(
        _ proposedEvent: TranscriptCorrectionEvent
    ) async throws -> TranscriptCorrectionEvent {
        guard let event = try await appendTranscriptCorrections([proposedEvent]).first else {
            throw StorageError.invalidTranscriptCorrection(
                "an appended event could not be reloaded")
        }
        return event
    }

    /// Atomically appends one user edit that may contain independent text and
    /// speaker correction events. The batch either publishes every event or
    /// leaves correction history untouched.
    public func appendTranscriptCorrections(
        _ proposedEvents: [TranscriptCorrectionEvent]
    ) async throws -> [TranscriptCorrectionEvent] {
        guard !proposedEvents.isEmpty else { return [] }
        let events = try Self.canonicalNewCorrections(proposedEvents)
        return try await database.write {
            try Self.appendCanonicalTranscriptCorrections(events, in: $0)
        }
    }

    /// Publishes an automatic fold of `voiceIDs` into `intoID` together with the
    /// device-local provenance its undo reads.
    public func appendAutomaticVoiceMerge(
        _ proposedEvents: [TranscriptCorrectionEvent],
        voiceIDs: [SpeakerID],
        into intoID: SpeakerID,
        at timestamp: Date
    ) async throws {
        let events = try Self.canonicalNewCorrections(proposedEvents)
        guard let meetingID = events.first?.meetingID else { return }
        try await database.write { database in
            _ = try Self.appendCanonicalTranscriptCorrections(events, in: database)
            for event in events {
                try database.execute(
                    sql: "INSERT INTO autoMergeCorrection (correctionID, meetingID) VALUES (?, ?)",
                    arguments: [event.id.uuidString, meetingID.rawValue.uuidString])
            }
            for voiceID in voiceIDs {
                try Self.recordAutoMergedVoice(
                    meetingID: meetingID, voiceID: voiceID, intoID: intoID, at: timestamp, in: database)
            }
        }
    }

    private static func canonicalNewCorrections(
        _ proposedEvents: [TranscriptCorrectionEvent]
    ) throws -> [TranscriptCorrectionEvent] {
        guard Set(proposedEvents.map(\.id)).count == proposedEvents.count else {
            throw StorageError.invalidTranscriptCorrection(
                "one correction event appeared more than once in the append batch")
        }
        return try proposedEvents.map { proposedEvent in
            do {
                try TranscriptCorrectionPolicy.validatePortable(proposedEvent)
            } catch {
                throw StorageError.invalidTranscriptCorrection(
                    "portable event is invalid: \(error)")
            }
            let event = canonicalCorrectionEvent(proposedEvent)
            guard TranscriptCorrectionPolicy.samePersistedInstant(
                event.createdAt,
                event.updatedAt),
                event.deletedAt == nil
            else {
                throw StorageError.invalidTranscriptCorrection(
                    "new events must begin as immutable live records")
            }
            return event
        }
    }

    /// Returns the complete immutable history, including tombstones. Readers
    /// must keep tombstones so a removed terminal event never reactivates its
    /// predecessor accidentally.
    public func transcriptCorrectionHistory(
        for meetingID: MeetingID
    ) async throws -> [TranscriptCorrectionEvent] {
        try await database.read { database in
            guard try MeetingRecord.exists(
                database,
                key: meetingID.rawValue.uuidString)
            else { throw StorageError.meetingNotFound(meetingID) }
            return try Self.fetchTranscriptCorrectionHistory(
                meetingID: meetingID,
                in: database)
        }
    }

    /// Transport-neutral portable history. CloudKit conflict selection remains
    /// outside this storage contract until its deterministic policy is adopted.
    public func transcriptCorrectionSyncEnvelope(
        for meetingID: MeetingID
    ) async throws -> TranscriptCorrectionSyncEnvelope {
        let events = try await transcriptCorrectionHistory(for: meetingID)
        return try TranscriptCorrectionSyncEnvelope(
            meetingID: meetingID,
            events: events)
    }

    /// Tombstones a malformed or privacy-removed event while preserving source
    /// and payload history. Product undo appends a restore event instead.
    public func tombstoneTranscriptCorrection(
        _ correctionID: UUID,
        meetingID: MeetingID,
        at proposedTimestamp: Date = Date()
    ) async throws -> TranscriptCorrectionEvent {
        guard proposedTimestamp.timeIntervalSinceReferenceDate.isFinite else {
            throw StorageError.invalidTranscriptCorrection(
                "tombstone timestamp is invalid")
        }
        let timestamp = Self.canonicalCorrectionDate(proposedTimestamp)
        return try await database.write { database in
            let previousProjection = try Self.correctionProjectionSnapshot(
                meetingID: meetingID,
                in: database)
            guard let existing = try Self.fetchTranscriptCorrection(
                id: correctionID,
                in: database),
                existing.meetingID == meetingID
            else {
                throw StorageError.invalidTranscriptCorrection(
                    "tombstone target does not belong to the meeting")
            }
            if existing.deletedAt != nil { return existing }
            guard timestamp >= existing.updatedAt else {
                throw StorageError.invalidTranscriptCorrection(
                    "tombstone predates the event")
            }
            try database.execute(
                sql: """
                    UPDATE transcriptCorrection
                    SET deletedAt = ?, updatedAt = ?
                    WHERE id = ? AND deletedAt IS NULL
                    """,
                arguments: [timestamp, timestamp, correctionID.uuidString])
            guard let tombstone = try Self.fetchTranscriptCorrection(
                id: correctionID,
                in: database) else {
                throw StorageError.invalidTranscriptCorrection(
                    "tombstoned event could not be reloaded")
            }
            let currentProjection = try Self.correctionProjectionSnapshot(
                meetingID: meetingID,
                in: database)
            try Self.invalidateAcceptedOnlyDerivedWork(
                meetingID: meetingID,
                previous: previousProjection,
                current: currentProjection,
                at: timestamp,
                in: database)
            try Self.refreshTranscriptCorrectionSearchProjection(
                meetingID: meetingID,
                in: database)
            return tombstone
        }
    }
}

private extension MeetingStore {
    static func appendCanonicalTranscriptCorrections(
        _ events: [TranscriptCorrectionEvent],
        in database: Database
    ) throws -> [TranscriptCorrectionEvent] {
        var histories: [MeetingID: [TranscriptCorrectionEvent]] = [:]
        var acceptedTranscripts: [MeetingID: [SegmentRecord]] = [:]
        var originalProjections: [MeetingID: CorrectionProjectionSnapshot] = [:]
        var persistedEvents: [TranscriptCorrectionEvent] = []
        for event in events {
            try requireLiveCorrectionMeeting(event, in: database)
            if originalProjections[event.meetingID] == nil {
                originalProjections[event.meetingID] = try correctionProjectionSnapshot(
                    meetingID: event.meetingID,
                    in: database)
            }
            if let existing = try fetchTranscriptCorrection(id: event.id, in: database) {
                guard sameCorrectionForRetry(existing, event) else {
                    throw StorageError.invalidTranscriptCorrection(
                        "event identity was reused with different content")
                }
                persistedEvents.append(existing)
                continue
            }

            let history = try histories[event.meetingID]
                ?? fetchTranscriptCorrectionHistory(
                    meetingID: event.meetingID,
                    in: database)
            try validateCorrectionAppendPredecessor(event, history: history)
            do {
                try TranscriptCorrectionPolicy.validateHistory(
                    history + [event],
                    meetingID: event.meetingID)
            } catch {
                throw StorageError.invalidTranscriptCorrection(
                    "event does not extend the correction history: \(error)")
            }
            // One accepted-transcript read per meeting, not per event: a
            // batch on a 20k-segment meeting loaded the whole transcript for
            // every event, and corrections never write to `segment`.
            let accepted = try acceptedTranscripts[event.meetingID]
                ?? acceptedTranscriptRecords(
                    meetingID: event.meetingID,
                    in: database)
            acceptedTranscripts[event.meetingID] = accepted
            try validateCorrectionAgainstAcceptedTranscript(
                event,
                accepted: accepted,
                in: database)
            try insertTranscriptCorrection(event, in: database)
            guard let persisted = try fetchTranscriptCorrection(
                id: event.id,
                in: database)
            else {
                throw StorageError.invalidTranscriptCorrection(
                    "inserted event could not be reloaded")
            }
            histories[event.meetingID] = history + [persisted]
            persistedEvents.append(persisted)
        }
        try finalizeTranscriptCorrectionProjections(
            originalProjections,
            persistedEvents: persistedEvents,
            in: database)
        return persistedEvents
    }

    static func finalizeTranscriptCorrectionProjections(
        _ originalProjections: [MeetingID: CorrectionProjectionSnapshot],
        persistedEvents: [TranscriptCorrectionEvent],
        in database: Database
    ) throws {
        for (meetingID, previousProjection) in originalProjections {
            let currentProjection = try correctionProjectionSnapshot(
                meetingID: meetingID,
                in: database)
            let timestamp = persistedEvents
                .filter { $0.meetingID == meetingID }
                .map(\.updatedAt)
                .max() ?? Date()
            try invalidateAcceptedOnlyDerivedWork(
                meetingID: meetingID,
                previous: previousProjection,
                current: currentProjection,
                at: timestamp,
                in: database)
            try refreshTranscriptCorrectionSearchProjection(
                meetingID: meetingID,
                in: database)
        }
    }
}

extension MeetingStore {
    static func insertTranscriptCorrection(
        _ event: TranscriptCorrectionEvent,
        in database: Database
    ) throws {
        try TranscriptCorrectionRecord(event).insert(database)
        for (ordinal, segmentID) in event.targetSegmentIDs.enumerated() {
            try TranscriptCorrectionTargetRecord(
                correctionID: event.id.uuidString,
                segmentID: segmentID.uuidString,
                ordinal: ordinal)
                .insert(database)
        }
        switch event.kind {
        case .replaceText(let text, let language):
            try correctionPayload(
                event.id,
                text: text,
                language: language,
                speakerID: nil)
                .insert(database)
        case .changeSpeaker(let speakerID):
            try correctionPayload(
                event.id,
                text: nil,
                language: nil,
                speakerID: speakerID)
                .insert(database)
        case .split(let parts):
            for (ordinal, part) in parts.enumerated() {
                try TranscriptCorrectionPartRecord(
                    id: part.id.uuidString,
                    correctionID: event.id.uuidString,
                    ordinal: ordinal,
                    text: part.text,
                    speakerID: part.speakerID?.rawValue.uuidString,
                    language: part.language,
                    startTime: part.startTime,
                    endTime: part.endTime)
                    .insert(database)
            }
        case .merge(let replacementText, let language):
            try correctionPayload(
                event.id,
                text: replacementText,
                language: language,
                speakerID: nil)
                .insert(database)
        case .suppress, .restore:
            break
        }
    }

    private static func correctionPayload(
        _ correctionID: UUID,
        text: String?,
        language: String?,
        speakerID: SpeakerID?
    ) -> TranscriptCorrectionPayloadRecord {
        TranscriptCorrectionPayloadRecord(
            correctionID: correctionID.uuidString,
            text: text,
            language: language,
            speakerID: speakerID?.rawValue.uuidString)
    }

    static func canonicalCorrectionForReplicaMerge(
        _ event: TranscriptCorrectionEvent
    ) -> TranscriptCorrectionEvent { canonicalCorrectionEvent(event) }

    static func sameCorrectionForReplicaMerge(
        _ lhs: TranscriptCorrectionEvent,
        _ rhs: TranscriptCorrectionEvent
    ) -> Bool { sameCorrectionForRetry(lhs, rhs) }

    static func validateReplicaCorrectionAgainstAcceptedTranscript(
        _ event: TranscriptCorrectionEvent,
        in database: Database
    ) throws { try validateCorrectionAgainstAcceptedTranscript(event, in: database) }
}

private extension MeetingStore {
    static func validateCorrectionAppendPredecessor(
        _ event: TranscriptCorrectionEvent,
        history: [TranscriptCorrectionEvent]
    ) throws {
        guard let predecessorID = event.supersedesCorrectionID else { return }
        let supersededIDs = Set(history.compactMap(\.supersedesCorrectionID))
        guard let predecessor = history.first(where: { $0.id == predecessorID }),
              predecessor.deletedAt == nil,
              !supersededIDs.contains(predecessorID)
        else {
            throw StorageError.invalidTranscriptCorrection(
                "supersession must extend the current live terminal event")
        }
    }

    static func requireLiveCorrectionMeeting(
        _ event: TranscriptCorrectionEvent,
        in database: Database
    ) throws {
        guard let meeting = try MeetingRecord.fetchOne(
            database,
            key: event.meetingID.rawValue.uuidString),
            meeting.deletedAt == nil
        else { throw StorageError.meetingNotFound(event.meetingID) }
        guard meeting.transcriptRevision == event.baseTranscriptRevision else {
            throw StorageError.invalidTranscriptCorrection(
                "base transcript revision is stale")
        }
    }

    /// The accepted transcript a correction is validated against. Corrections
    /// never write to `segment`, so one read serves every event in a batch.
    static func acceptedTranscriptRecords(
        meetingID: MeetingID,
        in database: Database
    ) throws -> [SegmentRecord] {
        try SegmentRecord
            .filter(Column("meetingID") == meetingID.rawValue.uuidString)
            .filter(Column("deletedAt") == nil)
            .filter(Column("isFinal") == true)
            .order(Column("startTime"), Column("endTime"), Column("id"))
            .fetchAll(database)
    }

    static func validateCorrectionAgainstAcceptedTranscript(
        _ event: TranscriptCorrectionEvent,
        in database: Database
    ) throws {
        try validateCorrectionAgainstAcceptedTranscript(
            event,
            accepted: try acceptedTranscriptRecords(
                meetingID: event.meetingID,
                in: database),
            in: database)
    }

    static func validateCorrectionAgainstAcceptedTranscript(
        _ event: TranscriptCorrectionEvent,
        accepted acceptedRecords: [SegmentRecord],
        in database: Database
    ) throws {
        let acceptedByID = Dictionary(uniqueKeysWithValues:
            acceptedRecords.map { ($0.id, $0) })
        let targetKeys = event.targetSegmentIDs.map(\.uuidString)
        guard targetKeys.allSatisfy({ acceptedByID[$0] != nil }),
              acceptedByID[event.id.uuidString] == nil,
              try TranscriptCorrectionPartRecord.exists(
                  database,
                  key: event.id.uuidString) == false
        else {
            throw StorageError.invalidTranscriptCorrection(
                "targets or generated row identity are not current")
        }

        let targets = targetKeys.compactMap { acceptedByID[$0] }
        switch event.kind {
        case .replaceText:
            break
        case .changeSpeaker(let speakerID):
            try validateCorrectionSpeakers(
                speakerID.map { [$0] } ?? [],
                meetingID: event.meetingID,
                in: database)
        case .split(let parts):
            guard let source = targets.first,
                  splitParts(parts, partition: source),
                  !parts.contains(where: { acceptedByID[$0.id.uuidString] != nil })
            else { throw StorageError.invalidTranscriptCorrection("split is invalid") }
            let partKeys = parts.map { $0.id.uuidString }
            guard try TranscriptCorrectionRecord
                .filter(partKeys.contains(Column("id")))
                .fetchCount(database) == 0,
                try TranscriptCorrectionPartRecord
                    .filter(partKeys.contains(Column("id")))
                    .fetchCount(database) == 0
            else {
                throw StorageError.invalidTranscriptCorrection(
                    "split row identity already exists")
            }
            try validateCorrectionSpeakers(
                parts.compactMap(\.speakerID),
                meetingID: event.meetingID,
                in: database)
        case .merge:
            try validateCorrectionMerge(
                event,
                targets: targets,
                acceptedRecords: acceptedRecords)
        case .suppress, .restore:
            break
        }
    }

    static func validateCorrectionMerge(
        _ event: TranscriptCorrectionEvent,
        targets: [SegmentRecord],
        acceptedRecords: [SegmentRecord]
    ) throws {
        let indexByID = Dictionary(uniqueKeysWithValues:
            acceptedRecords.enumerated().map { ($0.element.id, $0.offset) })
        let indexes = event.targetSegmentIDs.compactMap {
            indexByID[$0.uuidString]
        }
        guard targets.count >= 2,
              indexes == indexes.sorted(),
              indexes == Array(indexes[0]...indexes[indexes.count - 1]),
              Set(targets.map(\.speakerID)).count == 1,
              Set(targets.map(\.channel)).count == 1,
              zip(targets, targets.dropFirst()).allSatisfy({ pair in
                  pair.0.endTime <= pair.1.startTime
              })
        else { throw StorageError.invalidTranscriptCorrection("merge is invalid") }
    }

    static func splitParts(
        _ parts: [TranscriptCorrectionPart],
        partition source: SegmentRecord
    ) -> Bool {
        guard parts.first?.startTime == source.startTime,
              parts.last?.endTime == source.endTime
        else { return false }
        return zip(parts, parts.dropFirst()).allSatisfy { pair in
            pair.0.endTime == pair.1.startTime
        }
    }

    static func validateCorrectionSpeakers(
        _ speakerIDs: [SpeakerID],
        meetingID: MeetingID,
        in database: Database
    ) throws {
        let uniqueIDs = Set(speakerIDs)
        guard !uniqueIDs.isEmpty else { return }
        let keys = uniqueIDs.map { $0.rawValue.uuidString }
        let records = try SpeakerRecord
            .filter(keys.contains(Column("id")))
            .filter(Column("meetingID") == meetingID.rawValue.uuidString)
            .filter(Column("deletedAt") == nil)
            .fetchAll(database)
        guard records.count == uniqueIDs.count else {
            throw StorageError.invalidTranscriptCorrection(
                "speaker attribution is not meeting-local")
        }
    }

    static func canonicalCorrectionEvent(
        _ event: TranscriptCorrectionEvent
    ) -> TranscriptCorrectionEvent {
        TranscriptCorrectionEvent(
            id: event.id,
            meetingID: event.meetingID,
            baseTranscriptRevision: event.baseTranscriptRevision,
            targetSegmentIDs: event.targetSegmentIDs,
            kind: event.kind,
            author: event.author,
            sourceDeviceID: event.sourceDeviceID,
            createdAt: canonicalCorrectionDate(event.createdAt),
            updatedAt: canonicalCorrectionDate(event.updatedAt),
            deletedAt: event.deletedAt.map(canonicalCorrectionDate),
            supersedesCorrectionID: event.supersedesCorrectionID)
    }

    static func canonicalCorrectionDate(_ date: Date) -> Date {
        let milliseconds = (date.timeIntervalSince1970 * 1_000).rounded()
        return Date(timeIntervalSince1970: milliseconds / 1_000)
    }

    static func sameCorrectionForRetry(
        _ lhs: TranscriptCorrectionEvent,
        _ rhs: TranscriptCorrectionEvent
    ) -> Bool {
        lhs.id == rhs.id
            && lhs.meetingID == rhs.meetingID
            && lhs.baseTranscriptRevision == rhs.baseTranscriptRevision
            && lhs.targetSegmentIDs == rhs.targetSegmentIDs
            && lhs.kind == rhs.kind
            && lhs.author == rhs.author
            && lhs.sourceDeviceID == rhs.sourceDeviceID
            && TranscriptCorrectionPolicy.samePersistedInstant(lhs.createdAt, rhs.createdAt)
            && TranscriptCorrectionPolicy.samePersistedInstant(lhs.updatedAt, rhs.updatedAt)
            && sameOptionalCorrectionInstant(lhs.deletedAt, rhs.deletedAt)
            && lhs.supersedesCorrectionID == rhs.supersedesCorrectionID
    }

    static func sameOptionalCorrectionInstant(
        _ lhs: Date?,
        _ rhs: Date?
    ) -> Bool {
        switch (lhs, rhs) {
        case (.none, .none): true
        case (.some(let left), .some(let right)):
            TranscriptCorrectionPolicy.samePersistedInstant(left, right)
        default: false
        }
    }
}
