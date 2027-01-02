import Foundation
import GRDB
import PortavozCore

/// One portable row plus its durable ordering metadata. Device-local columns
/// stay in StorageKit and never enter this value.
public struct MeetingSyncTimed<Value: Codable & Sendable>: Codable, Sendable {
    public let value: Value
    public let createdAt: Date
    public let updatedAt: Date

    public init(value: Value, createdAt: Date, updatedAt: Date) {
        self.value = value
        self.createdAt = createdAt
        self.updatedAt = updatedAt
    }
}

/// One immutable summary identity and every portable child that belongs to it.
/// Generation provenance remains device-local and is deliberately absent.
public struct MeetingSyncSummary: Codable, Sendable {
    public let id: UUID
    public let meetingID: MeetingID
    public let recipeID: String
    public let language: String
    public let markdown: String
    public let version: Int
    public let fingerprint: String?
    public let createdAt: Date
    public let actionItems: [MeetingSyncTimed<ActionItem>]
    public let claims: [SummaryClaim]
    public let decisionEvidence: [SummaryDecisionEvidence]
    public let sectionEvidence: [SummarySectionEvidence]
    public let actionItemEvidence: [SummaryActionItemEvidence]

    public init(
        id: UUID,
        meetingID: MeetingID,
        recipeID: String,
        language: String,
        markdown: String,
        version: Int,
        fingerprint: String?,
        createdAt: Date,
        actionItems: [MeetingSyncTimed<ActionItem>],
        claims: [SummaryClaim],
        decisionEvidence: [SummaryDecisionEvidence],
        sectionEvidence: [SummarySectionEvidence] = [],
        actionItemEvidence: [SummaryActionItemEvidence]
    ) {
        self.id = id
        self.meetingID = meetingID
        self.recipeID = recipeID
        self.language = language
        self.markdown = markdown
        self.version = version
        self.fingerprint = fingerprint
        self.createdAt = createdAt
        self.actionItems = actionItems
        self.claims = claims
        self.decisionEvidence = decisionEvidence
        self.sectionEvidence = sectionEvidence
        self.actionItemEvidence = actionItemEvidence
    }

    private enum CodingKeys: String, CodingKey {
        case id, meetingID, recipeID, language, markdown, version, fingerprint, createdAt
        case actionItems, claims, decisionEvidence, sectionEvidence, actionItemEvidence
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        id = try container.decode(UUID.self, forKey: .id)
        meetingID = try container.decode(MeetingID.self, forKey: .meetingID)
        recipeID = try container.decode(String.self, forKey: .recipeID)
        language = try container.decode(String.self, forKey: .language)
        markdown = try container.decode(String.self, forKey: .markdown)
        version = try container.decode(Int.self, forKey: .version)
        fingerprint = try container.decodeIfPresent(String.self, forKey: .fingerprint)
        createdAt = try container.decode(Date.self, forKey: .createdAt)
        actionItems = try container.decode([MeetingSyncTimed<ActionItem>].self, forKey: .actionItems)
        claims = try container.decode([SummaryClaim].self, forKey: .claims)
        decisionEvidence = try container.decode([SummaryDecisionEvidence].self, forKey: .decisionEvidence)
        sectionEvidence = try container.decodeIfPresent(
            [SummarySectionEvidence].self,
            forKey: .sectionEvidence) ?? []
        actionItemEvidence = try container.decode([SummaryActionItemEvidence].self, forKey: .actionItemEvidence)
    }

    var draft: SummaryDraft {
        SummaryDraft(
            meetingID: meetingID,
            recipeID: recipeID,
            language: language,
            markdown: markdown,
            actionItems: actionItems.map(\.value),
            fingerprint: fingerprint,
            claims: claims,
            decisionEvidence: decisionEvidence,
            sectionEvidence: sectionEvidence,
            actionItemEvidence: actionItemEvidence)
    }
}

extension MeetingSyncSummary {
    /// Generated summary content is immutable after its identity is published.
    /// Only task completion metadata and current claim feedback may converge.
    func immutableDifference(from other: MeetingSyncSummary) -> String? {
        if let headerDifference = immutableHeaderDifference(from: other) {
            return headerDifference
        }
        guard sameMeetingSyncElements(actionItems, other.actionItems, compare: { left, right in
            left.value.id == right.value.id
                && left.value.text == right.value.text
                && left.value.ownerSpeakerID == right.value.ownerSpeakerID
                && left.value.ownerHint == right.value.ownerHint
                && left.value.deadlineText == right.value.deadlineText
                && sameOptionalMeetingSyncInstant(left.value.suggestedDueDate, right.value.suggestedDueDate)
                && sameMeetingSyncInstant(left.createdAt, right.createdAt)
        }) else { return "action item" }
        guard sameMeetingSyncElements(claims, other.claims, compare: { left, right in
            left.id == right.id
                && left.kind == right.kind
                && left.sourceTranscriptRevision == right.sourceTranscriptRevision
                && left.evidenceSegmentIDs == right.evidenceSegmentIDs
                && left.unavailableEvidenceCount == right.unavailableEvidenceCount
        }) else { return "claim" }
        guard sameMeetingSyncElements(
            decisionEvidence,
            other.decisionEvidence,
            compare: { left, right in
                left.id == right.id
                    && left.sectionOrdinal == right.sectionOrdinal
                    && left.bulletOrdinal == right.bulletOrdinal
                    && left.sourceTranscriptRevision == right.sourceTranscriptRevision
                    && left.evidenceSegmentIDs == right.evidenceSegmentIDs
                    && left.unavailableEvidenceCount == right.unavailableEvidenceCount
            }
        ) else { return "decision evidence" }
        guard sameMeetingSyncElements(
            sectionEvidence,
            other.sectionEvidence,
            compare: { left, right in
                left.id == right.id
                    && left.sectionOrdinal == right.sectionOrdinal
                    && left.bulletOrdinal == right.bulletOrdinal
                    && left.sourceTranscriptRevision == right.sourceTranscriptRevision
                    && left.evidenceSegmentIDs == right.evidenceSegmentIDs
                    && left.unavailableEvidenceCount == right.unavailableEvidenceCount
            }
        ) else { return "section evidence" }
        guard sameMeetingSyncElements(
            actionItemEvidence,
            other.actionItemEvidence,
            compare: { left, right in
                left.id == right.id
                    && left.actionItemID == right.actionItemID
                    && left.sourceTranscriptRevision == right.sourceTranscriptRevision
                    && left.evidenceSegmentIDs == right.evidenceSegmentIDs
                    && left.unavailableEvidenceCount == right.unavailableEvidenceCount
            }
        ) else { return "action-item evidence" }
        return nil
    }

    private func immutableHeaderDifference(from other: MeetingSyncSummary) -> String? {
        guard id == other.id else { return "identity" }
        guard meetingID == other.meetingID else { return "meeting relation" }
        guard recipeID == other.recipeID else { return "recipe" }
        guard language == other.language else { return "language" }
        guard markdown == other.markdown else { return "markdown" }
        guard version == other.version else { return "version" }
        guard fingerprint == other.fingerprint else { return "fingerprint" }
        guard sameMeetingSyncInstant(createdAt, other.createdAt) else { return "creation time" }
        return nil
    }
}

private func sameOptionalMeetingSyncInstant(_ left: Date?, _ right: Date?) -> Bool {
    switch (left, right) {
    case (.none, .none): true
    case let (.some(lhs), .some(rhs)): sameMeetingSyncInstant(lhs, rhs)
    default: false
    }
}

private func sameMeetingSyncElements<Left, Right>(
    _ left: [Left],
    _ right: [Right],
    compare: (Left, Right) -> Bool
) -> Bool {
    left.count == right.count && zip(left, right).allSatisfy(compare)
}

private func sameMeetingSyncInstant(_ left: Date, _ right: Date) -> Bool {
    Int64((left.timeIntervalSince1970 * 1_000).rounded())
        == Int64((right.timeIntervalSince1970 * 1_000).rounded())
}

/// Complete text-first meeting state sent through a sync adapter. It includes
/// every live portable artifact, but never audio, local paths, embeddings,
/// canonical people, model runs, jobs, receipts, secrets, or voiceprints.
public struct MeetingSyncAggregate: Codable, Sendable {
    public static let currentFormatVersion = 2
    public static let supportedFormatVersions = 1...currentFormatVersion

    public let formatVersion: Int
    public let meeting: MeetingSyncTimed<Meeting>
    public let speakers: [MeetingSyncTimed<Speaker>]
    public let segments: [MeetingSyncTimed<TranscriptSegment>]
    public let summaries: [MeetingSyncSummary]
    public let contextItems: [MeetingSyncTimed<ContextItem>]
    public let companionCards: [MeetingSyncTimed<CompanionCard>]
    public let transcriptCorrections: [TranscriptCorrectionEvent]

    public init(
        meeting: MeetingSyncTimed<Meeting>,
        speakers: [MeetingSyncTimed<Speaker>],
        segments: [MeetingSyncTimed<TranscriptSegment>],
        summaries: [MeetingSyncSummary],
        contextItems: [MeetingSyncTimed<ContextItem>],
        companionCards: [MeetingSyncTimed<CompanionCard>],
        transcriptCorrections: [TranscriptCorrectionEvent] = []
    ) {
        formatVersion = Self.currentFormatVersion
        self.meeting = meeting
        self.speakers = speakers
        self.segments = segments
        self.summaries = summaries
        self.contextItems = contextItems
        self.companionCards = companionCards
        self.transcriptCorrections = transcriptCorrections.sorted(
            by: TranscriptCorrectionPolicy.precedes)
    }

    private enum CodingKeys: String, CodingKey {
        case formatVersion
        case meeting
        case speakers
        case segments
        case summaries
        case contextItems
        case companionCards
        case transcriptCorrections
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        formatVersion = try container.decode(Int.self, forKey: .formatVersion)
        guard Self.supportedFormatVersions.contains(formatVersion) else {
            throw MeetingSyncUnsupportedVersionError(formatVersion: formatVersion)
        }
        meeting = try container.decode(
            MeetingSyncTimed<Meeting>.self,
            forKey: .meeting)
        speakers = try container.decode(
            [MeetingSyncTimed<Speaker>].self,
            forKey: .speakers)
        segments = try container.decode(
            [MeetingSyncTimed<TranscriptSegment>].self,
            forKey: .segments)
        summaries = try container.decode(
            [MeetingSyncSummary].self,
            forKey: .summaries)
        contextItems = try container.decode(
            [MeetingSyncTimed<ContextItem>].self,
            forKey: .contextItems)
        companionCards = try container.decode(
            [MeetingSyncTimed<CompanionCard>].self,
            forKey: .companionCards)
        if formatVersion == 1 {
            let legacyCorrections = try container.decodeIfPresent(
                [TranscriptCorrectionEvent].self,
                forKey: .transcriptCorrections) ?? []
            guard legacyCorrections.isEmpty else {
                throw DecodingError.dataCorruptedError(
                    forKey: .transcriptCorrections,
                    in: container,
                    debugDescription: "Legacy meeting aggregates cannot contain corrections.")
            }
            transcriptCorrections = []
        } else {
            transcriptCorrections = try container.decode(
                [TranscriptCorrectionEvent].self,
                forKey: .transcriptCorrections)
            guard transcriptCorrections == transcriptCorrections.sorted(
                by: TranscriptCorrectionPolicy.precedes)
            else {
                throw DecodingError.dataCorruptedError(
                    forKey: .transcriptCorrections,
                    in: container,
                    debugDescription: "Transcript corrections are not canonically ordered.")
            }
        }
    }
}

public enum MeetingSyncMutation: Codable, Sendable {
    case upsert(MeetingSyncAggregate)
    case delete
}

/// Exact portable state joined to one local journal generation. The pair of
/// source device and generation is stable across retries and unique across
/// devices without placing transport identity in the meeting database rows.
public struct MeetingSyncEnvelope: Codable, Sendable {
    public static let currentFormatVersion = 1

    public let formatVersion: Int
    public let meetingID: MeetingID
    public let sourceDeviceID: UUID
    public let generation: Int
    public let changedAt: Date
    public let mutation: MeetingSyncMutation

    public init(
        meetingID: MeetingID,
        sourceDeviceID: UUID,
        generation: Int,
        changedAt: Date,
        mutation: MeetingSyncMutation
    ) {
        formatVersion = Self.currentFormatVersion
        self.meetingID = meetingID
        self.sourceDeviceID = sourceDeviceID
        self.generation = generation
        self.changedAt = changedAt
        self.mutation = mutation
    }
}

public struct MeetingSyncUnsupportedVersionError: Error, Equatable, Sendable {
    public let formatVersion: Int?

    public init(formatVersion: Int? = nil) {
        self.formatVersion = formatVersion
    }
}

public enum MeetingSyncRemoteApplyResult: Equatable, Sendable {
    case applied
    case localChangePending(generation: Int)
    case correctionConflict(localGeneration: Int)
    case deletionWon(discardedLocalGeneration: Int?)
    case rewriteSuperseded
}

private struct PendingTranscriptCorrectionConflict: Error {
    let localGeneration: Int
}

extension MeetingStore {
    /// Reads the aggregate and its generation from one database snapshot.
    /// A stale caller must fetch the newest journal item instead of silently
    /// labeling current content with an older generation.
    public func meetingSyncEnvelope(
        for change: MeetingSyncChange,
        sourceDeviceID: UUID
    ) async throws -> MeetingSyncEnvelope {
        try await database.read { db in
            let key = change.meetingID.rawValue.uuidString
            guard let state = try MeetingSyncStateRecord.fetchOne(db, key: key),
                  state.localGeneration == change.generation,
                  state.localGeneration > state.acknowledgedGeneration,
                  state.isDeleted == change.isDeleted
            else {
                throw StorageError.invalidSyncState(
                    "sync envelope must match the newest pending generation")
            }
            let mutation: MeetingSyncMutation
            if state.isDeleted {
                mutation = .delete
            } else {
                guard let aggregate = try Self.meetingSyncAggregate(
                    meetingID: change.meetingID,
                    in: db)
                else {
                    throw StorageError.invalidSyncState(
                        "live journal state has no live meeting aggregate")
                }
                mutation = .upsert(aggregate)
            }
            return MeetingSyncEnvelope(
                meetingID: change.meetingID,
                sourceDeviceID: sourceDeviceID,
                generation: state.localGeneration,
                changedAt: state.changedAt,
                mutation: mutation)
        }
    }

    /// Applies an already authenticated/decoded remote envelope atomically.
    /// Live-on-live concurrency fails closed and leaves local work untouched;
    /// a remote deletion wins but remains recoverable in Recently Deleted.
    public func applyRemoteMeetingSyncEnvelope(
        _ envelope: MeetingSyncEnvelope,
        encryption: MeetingSyncRecordEncryption = .unknown
    ) async throws -> MeetingSyncRemoteApplyResult {
        guard envelope.formatVersion == MeetingSyncEnvelope.currentFormatVersion else {
            throw MeetingSyncUnsupportedVersionError(formatVersion: envelope.formatVersion)
        }
        guard envelope.generation > 0 else {
            throw StorageError.invalidSyncState("unsupported remote sync envelope")
        }
        do {
            return try await database.write { db in
                try Self.applyRemoteMeetingSyncEnvelope(
                    envelope,
                    encryption: encryption,
                    in: db)
            }
        } catch let conflict as PendingTranscriptCorrectionConflict {
            return .correctionConflict(
                localGeneration: conflict.localGeneration)
        }
    }

    private static func applyRemoteMeetingSyncEnvelope(
        _ envelope: MeetingSyncEnvelope,
        encryption: MeetingSyncRecordEncryption,
        in db: Database
    ) throws -> MeetingSyncRemoteApplyResult {
        let key = envelope.meetingID.rawValue.uuidString
        let state = try MeetingSyncStateRecord.fetchOne(db, key: key)
        let pendingGeneration = state.flatMap {
            $0.localGeneration > $0.acknowledgedGeneration
                ? $0.localGeneration
                : nil
        }
        switch envelope.mutation {
        case .delete:
            try applyRemoteMeetingDeletion(
                meetingID: envelope.meetingID,
                changedAt: envelope.changedAt,
                in: db)
            try settleRemoteMeetingMutation(
                meetingID: envelope.meetingID,
                changedAt: envelope.changedAt,
                isDeleted: true,
                encryption: encryption,
                in: db)
            return pendingGeneration.map {
                .deletionWon(discardedLocalGeneration: $0)
            } ?? .applied
        case .upsert(let aggregate):
            return try applyRemoteMeetingSyncUpsert(
                aggregate,
                envelope: envelope,
                state: state,
                pendingGeneration: pendingGeneration,
                encryption: encryption,
                in: db)
        }
    }

    private static func applyRemoteMeetingSyncUpsert(
        _ aggregate: MeetingSyncAggregate,
        envelope: MeetingSyncEnvelope,
        state: MeetingSyncStateRecord?,
        pendingGeneration: Int?,
        encryption: MeetingSyncRecordEncryption,
        in db: Database
    ) throws -> MeetingSyncRemoteApplyResult {
        try validateRemoteMeetingSyncAggregate(
            aggregate,
            meetingID: envelope.meetingID)
        guard let pendingGeneration else {
            try replaceWithRemoteMeetingSyncAggregate(aggregate, in: db)
            try settleRemoteMeetingMutation(
                meetingID: envelope.meetingID,
                changedAt: envelope.changedAt,
                isDeleted: false,
                encryption: encryption,
                in: db)
            return .applied
        }
        // An upload without an edit must lose to a remote edit. After a zone was
        // lost, another Mac can also bring back an older copy, which must not win.
        if let state, !state.isDeleted, state.rewriteGeneration == pendingGeneration,
           state.hasCloudCopy || envelope.changedAt >= state.changedAt {
            try replaceWithRemoteMeetingSyncAggregate(aggregate, in: db)
            try settleRemoteMeetingMutation(
                meetingID: envelope.meetingID,
                changedAt: envelope.changedAt,
                isDeleted: false,
                encryption: encryption,
                in: db)
            return .rewriteSuperseded
        }
        guard state?.isDeleted != true, aggregate.formatVersion >= 2 else {
            return .localChangePending(generation: pendingGeneration)
        }
        try mergePendingRemoteCorrections(
            aggregate,
            meetingID: envelope.meetingID,
            localGeneration: pendingGeneration,
            in: db)
        let mergedGeneration = try MeetingSyncStateRecord.fetchOne(
            db,
            key: envelope.meetingID.rawValue.uuidString)?
            .localGeneration ?? pendingGeneration
        return .localChangePending(generation: mergedGeneration)
    }

    private static func mergePendingRemoteCorrections(
        _ aggregate: MeetingSyncAggregate,
        meetingID: MeetingID,
        localGeneration: Int,
        in db: Database
    ) throws {
        let localCorrections = try fetchTranscriptCorrectionHistory(
            meetingID: meetingID,
            in: db)
        guard !localCorrections.isEmpty || !aggregate.transcriptCorrections.isEmpty else {
            return
        }
        guard try hasCompatibleCorrectionBase(aggregate, meetingID: meetingID, in: db) else {
            throw PendingTranscriptCorrectionConflict(localGeneration: localGeneration)
        }
        do {
            _ = try mergeRemoteTranscriptCorrectionHistory(
                aggregate.transcriptCorrections,
                meetingID: meetingID,
                in: db)
        } catch is TranscriptCorrectionReplicaMergeError {
            throw PendingTranscriptCorrectionConflict(localGeneration: localGeneration)
        } catch is TranscriptCorrectionValidationError {
            throw PendingTranscriptCorrectionConflict(localGeneration: localGeneration)
        }
        // A `StorageError` from here is deliberately not caught. It means our
        // own merge produced a history we cannot read back, the meeting
        // vanished mid-write, or the remote event targets accepted rows this
        // replica does not have. None of those is peer disagreement the user
        // can resolve, so they stay loud instead of being filed as a
        // convergence conflict — see
        // `testPendingRemoteCorrectionStorageFailureIsNotReportedAsUserConflict`.
    }

    private static func hasCompatibleCorrectionBase(
        _ remote: MeetingSyncAggregate,
        meetingID: MeetingID,
        in db: Database
    ) throws -> Bool {
        let key = meetingID.rawValue.uuidString
        guard let localMeeting = try MeetingRecord.fetchOne(db, key: key),
              localMeeting.deletedAt == nil,
              remote.meeting.value.transcriptRevision == localMeeting.transcriptRevision
        else { return false }
        let localSegments = try meetingSyncSegments(meetingKey: key, in: db)
        guard localSegments.count == remote.segments.count else { return false }
        return zip(localSegments, remote.segments).allSatisfy { local, remote in
            sameCorrectionBaseSegment(local.value, remote.value)
        }
    }

    private static func sameCorrectionBaseSegment(
        _ lhs: TranscriptSegment,
        _ rhs: TranscriptSegment
    ) -> Bool {
        lhs.id == rhs.id
            && lhs.meetingID == rhs.meetingID
            && lhs.speakerID == rhs.speakerID
            && lhs.channel == rhs.channel
            && lhs.text == rhs.text
            && lhs.language == rhs.language
            && lhs.startTime == rhs.startTime
            && lhs.endTime == rhs.endTime
            && lhs.confidence == rhs.confidence
            && lhs.isFinal == rhs.isFinal
    }

    private static func meetingSyncAggregate(
        meetingID: MeetingID,
        in db: Database
    ) throws -> MeetingSyncAggregate? {
        let key = meetingID.rawValue.uuidString
        guard let meetingRecord = try MeetingRecord
            .filter(Column("id") == key)
            .filter(Column("deletedAt") == nil)
            .fetchOne(db)
        else { return nil }

        var meeting = try meetingRecord.meeting
        meeting.audioDirectory = nil
        return MeetingSyncAggregate(
            meeting: MeetingSyncTimed(
                value: meeting,
                createdAt: meetingRecord.createdAt,
                updatedAt: meetingRecord.updatedAt),
            speakers: try meetingSyncSpeakers(meetingKey: key, in: db),
            segments: try meetingSyncSegments(meetingKey: key, in: db),
            summaries: try meetingSyncSummaries(
                meetingID: meetingID,
                meetingKey: key,
                in: db),
            contextItems: try meetingSyncContextItems(meetingKey: key, in: db),
            companionCards: try meetingSyncCompanionCards(meetingKey: key, in: db),
            transcriptCorrections: try fetchTranscriptCorrectionHistory(
                meetingID: meetingID,
                in: db))
    }

    private static func meetingSyncSpeakers(
        meetingKey: String,
        in db: Database
    ) throws -> [MeetingSyncTimed<Speaker>] {
        try SpeakerRecord
            .filter(Column("meetingID") == meetingKey)
            .filter(Column("deletedAt") == nil)
            .order(Column("createdAt"), Column("id"))
            .fetchAll(db)
            .map { record in
                var speaker = try record.speaker
                speaker.personID = nil
                return MeetingSyncTimed(
                    value: speaker,
                    createdAt: record.createdAt,
                    updatedAt: record.updatedAt)
            }
    }

    private static func meetingSyncSegments(
        meetingKey: String,
        in db: Database
    ) throws -> [MeetingSyncTimed<TranscriptSegment>] {
        try SegmentRecord
            .filter(Column("meetingID") == meetingKey)
            .filter(Column("deletedAt") == nil)
            .order(Column("startTime"), Column("id"))
            .fetchAll(db)
            .map { record in
                MeetingSyncTimed(
                    value: try record.segment,
                    createdAt: record.createdAt,
                    updatedAt: record.updatedAt)
            }
    }

    static func meetingSyncSummaries(
        meetingID: MeetingID,
        meetingKey: String,
        in db: Database
    ) throws -> [MeetingSyncSummary] {
        try SummaryRecord
            .filter(Column("meetingID") == meetingKey)
            .filter(Column("deletedAt") == nil)
            .order(Column("createdAt"), Column("id"))
            .fetchAll(db)
            .map { record in
                let snapshot = try summarySnapshot(record, meetingID: meetingID, in: db)
                let items = try ActionItemRecord
                    .filter(Column("summaryID") == record.id)
                    .filter(Column("deletedAt") == nil)
                    .order(Column("createdAt"), Column("id"))
                    .fetchAll(db)
                    .map { item in
                        MeetingSyncTimed(
                            value: try item.actionItem,
                            createdAt: item.createdAt,
                            updatedAt: item.updatedAt)
                    }
                return MeetingSyncSummary(
                    id: try PersistedIdentity.required(
                        record.id,
                        table: SummaryRecord.databaseTableName,
                        column: "id"),
                    meetingID: meetingID,
                    recipeID: record.recipeID,
                    language: record.language,
                    markdown: record.markdown,
                    version: snapshot.version,
                    fingerprint: record.fingerprint,
                    createdAt: record.createdAt,
                    actionItems: items,
                    claims: snapshot.draft.claims,
                    decisionEvidence: snapshot.draft.decisionEvidence,
                    sectionEvidence: snapshot.draft.sectionEvidence,
                    actionItemEvidence: snapshot.draft.actionItemEvidence)
            }
    }

    private static func meetingSyncContextItems(
        meetingKey: String,
        in db: Database
    ) throws -> [MeetingSyncTimed<ContextItem>] {
        try ContextItemRecord
            .filter(Column("meetingID") == meetingKey)
            .filter(Column("deletedAt") == nil)
            .order(Column("timestamp"), Column("id"))
            .fetchAll(db)
            .map { record in
                MeetingSyncTimed(
                    value: try record.item,
                    createdAt: record.createdAt,
                    updatedAt: record.updatedAt)
            }
    }

    private static func meetingSyncCompanionCards(
        meetingKey: String,
        in db: Database
    ) throws -> [MeetingSyncTimed<CompanionCard>] {
        try CompanionCardRecord
            .filter(Column("meetingID") == meetingKey)
            .filter(Column("deletedAt") == nil)
            .order(Column("askedAt"), Column("id"))
            .fetchAll(db)
            .map { record in
                let card = try record.card.withEvidence(
                    companionCardEvidence(
                        cardID: try PersistedIdentity.required(
                            record.id,
                            table: CompanionCardRecord.databaseTableName,
                            column: "id"),
                        in: db))
                return MeetingSyncTimed(
                    value: card,
                    createdAt: record.createdAt,
                    updatedAt: record.updatedAt)
            }
    }
}
