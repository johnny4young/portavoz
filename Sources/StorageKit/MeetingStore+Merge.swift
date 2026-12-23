import Foundation
import GRDB
import PortavozCore

/// Input bundle passed to `MeetingStore.mergeMeeting(_:)`.
public struct MeetingMergeCommitRequest: Sendable {
    public let sourceID: MeetingID
    public let targetID: MeetingID
    public let offsetSeconds: TimeInterval
    public let mergedAudioDuration: TimeInterval?
    public let newAudioDirectory: String?
    public let audioAssets: [AudioAsset]
    public let expectedTargetRevision: Int
    public let expectedSourceRevision: Int
    public let audioDirectoryHoldDuration: TimeInterval
    /// Note added where the later session starts, already in the user's language.
    public let continuityNote: String?
    public let timestamp: Date

    public init(
        sourceID: MeetingID,
        targetID: MeetingID,
        offsetSeconds: TimeInterval,
        mergedAudioDuration: TimeInterval?,
        newAudioDirectory: String?,
        audioAssets: [AudioAsset],
        expectedTargetRevision: Int,
        expectedSourceRevision: Int,
        audioDirectoryHoldDuration: TimeInterval = 7 * 24 * 3_600,
        continuityNote: String? = nil,
        timestamp: Date = Date()
    ) {
        self.sourceID = sourceID
        self.targetID = targetID
        self.offsetSeconds = offsetSeconds
        self.mergedAudioDuration = mergedAudioDuration
        self.newAudioDirectory = newAudioDirectory
        self.audioAssets = audioAssets
        self.expectedTargetRevision = expectedTargetRevision
        self.expectedSourceRevision = expectedSourceRevision
        self.audioDirectoryHoldDuration = audioDirectoryHoldDuration
        self.continuityNote = continuityNote
        self.timestamp = timestamp
    }
}

extension MeetingStore {
    /// Fetches one live (non-tombstoned) meeting by ID.
    public func liveMeeting(_ id: MeetingID) async throws -> Meeting? {
        let key = id.rawValue.uuidString
        return try await database.read { db in
            try MeetingRecord
                .filter(Column("id") == key)
                .filter(Column("deletedAt") == nil)
                .fetchOne(db)?
                .meeting
        }
    }

    /// Atomically merges `source` (later session) into `target` (earlier
    /// session), minting fresh UUIDs for all copied rows so CloudKit Sync never
    /// hits primary-key collisions, preserving confirmed user records intact,
    /// invalidating only derived projections, and recording a time-bounded hold
    /// on the superseded target audio directory.
    public func mergeMeeting(_ request: MeetingMergeCommitRequest) async throws -> MeetingMergeResult {
        guard request.sourceID != request.targetID else {
            throw StorageError.meetingMergeUnavailable("cannot merge a meeting with itself")
        }
        guard request.offsetSeconds.isFinite, request.offsetSeconds >= 0 else {
            throw StorageError.meetingMergeUnavailable("invalid merge offset")
        }
        if let newDirectory = request.newAudioDirectory {
            try StoredAudioPath.validate(newDirectory)
        }
        for asset in request.audioAssets {
            guard asset.meetingID == request.targetID else {
                throw StorageError.invalidAudioAsset("merged audio asset must belong to target meeting")
            }
            try StoredAudioPath.validate(asset.relativePath)
        }

        return try await database.write { db in
            try Self.performMergeCommit(request, in: db)
        }
    }

    /// Throws unless both meetings are settled enough to merge, before any file
    /// is repaired or written. Returns where the earlier transcript ends.
    public func admitMeetingMerge(
        targetID: MeetingID,
        sourceID: MeetingID
    ) async throws -> TimeInterval? {
        try await database.read { db in
            for id in [targetID, sourceID] {
                guard let meeting = try MeetingRecord
                    .filter(Column("id") == id.rawValue.uuidString)
                    .filter(Column("deletedAt") == nil)
                    .fetchOne(db)
                else { throw StorageError.meetingNotFound(id) }
                try Self.requireMergeable(meeting, id: id, in: db)
            }
            return try Self.lastSegmentEnd(targetID.rawValue.uuidString, in: db)
        }
    }

    /// No folder and no trace that this Mac ever had one. Audio does not sync, so
    /// this may be a text-only meeting or one recorded on another Mac.
    static let audioMayBeElsewhereSQL = """
        (COALESCE(TRIM(meeting.audioDirectory), '') = ''
            AND NOT EXISTS (SELECT 1 FROM audioAsset WHERE audioAsset.meetingID = meeting.id))
        """

    static func audioMayBeElsewhere(_ meetingKey: String, in db: Database) throws -> Bool {
        try Bool.fetchOne(
            db, sql: "SELECT \(audioMayBeElsewhereSQL) FROM meeting WHERE id = ?", arguments: [meetingKey]) ?? false
    }

    /// Superseded folders still kept for a meeting, so purging it can delete them.
    public func heldAudioDirectories(for meetingID: MeetingID) async throws -> [String] {
        try await database.read { db in
            try String.fetchAll(
                db,
                sql: "SELECT relativeDirectory FROM audioDirectoryHold WHERE meetingID = ? ORDER BY relativeDirectory",
                arguments: [meetingID.rawValue.uuidString])
        }
    }

    /// Returns held directories whose recovery window has elapsed and that are
    /// no longer referenced by any meeting or live audio asset.
    public func expiredAudioDirectoryHolds(at now: Date = Date()) async throws -> [String] {
        try await database.read { db in
            let expired = try String.fetchAll(
                db,
                sql: "SELECT relativeDirectory FROM audioDirectoryHold WHERE expiresAt <= ? ORDER BY expiresAt ASC",
                arguments: [now])
            guard !expired.isEmpty else { return [] }
            let liveMeetings = Set(try String.fetchAll(
                db,
                sql: "SELECT DISTINCT audioDirectory FROM meeting WHERE audioDirectory IS NOT NULL"))
            return expired.filter { !liveMeetings.contains($0) }
        }
    }

    /// Removes a hold entry once its directory has been reclaimed from disk.
    public func removeAudioDirectoryHold(_ relativeDirectory: String) async throws {
        try await database.write { db in
            try db.execute(
                sql: "DELETE FROM audioDirectoryHold WHERE relativeDirectory = ?",
                arguments: [relativeDirectory])
        }
    }
}

private extension MeetingStore {
    struct MergeContext {
        let sourceKey: String
        let targetKey: String
        let targetID: MeetingID
        let offsetSeconds: TimeInterval
        let newRevision: Int
        let timestamp: Date
    }

    static func performMergeCommit(
        _ request: MeetingMergeCommitRequest,
        in db: Database
    ) throws -> MeetingMergeResult {
        let targetKey = request.targetID.rawValue.uuidString
        let sourceKey = request.sourceID.rawValue.uuidString
        guard var target = try MeetingRecord
            .filter(Column("id") == targetKey)
            .filter(Column("deletedAt") == nil)
            .fetchOne(db)
        else { throw StorageError.meetingNotFound(request.targetID) }
        guard var source = try MeetingRecord
            .filter(Column("id") == sourceKey)
            .filter(Column("deletedAt") == nil)
            .fetchOne(db)
        else { throw StorageError.meetingNotFound(request.sourceID) }

        try validateMergePreconditions(target: target, source: source, request: request, in: db)

        let nextRevision = target.transcriptRevision + 1
        let ctx = MergeContext(
            sourceKey: sourceKey,
            targetKey: targetKey,
            targetID: request.targetID,
            offsetSeconds: request.offsetSeconds,
            newRevision: nextRevision,
            timestamp: request.timestamp)

        let speakerMap = try mergeSpeakers(ctx, in: db)
        let segmentMap = try mergeSegmentsAndWords(ctx, speakerMap: speakerMap, in: db)
        let contextMap = try mergeContextItems(ctx, continuityNote: request.continuityNote, in: db)
        let copiedCardsCount = try mergeCompanionCards(ctx, segmentMap: segmentMap, in: db)
        try relinkConfirmedHistory(
            ctx, sourceRevision: source.transcriptRevision,
            copies: segmentMap.merging(contextMap) { segment, _ in segment }, in: db)

        try applyMergedAudioAndHold(
            target: &target,
            newAudioDirectory: request.newAudioDirectory,
            audioAssets: request.audioAssets,
            holdDuration: request.audioDirectoryHoldDuration,
            at: request.timestamp,
            in: db)
        try finalizeMergedMeetings(
            target: &target, source: &source,
            mergedDuration: request.mergedAudioDuration, ctx: ctx, in: db)
        try invalidateDerivedProjectionsAfterMerge(
            targetKey: targetKey, targetID: request.targetID,
            mergedDuration: request.mergedAudioDuration, at: request.timestamp, in: db)

        return MeetingMergeResult(
            targetMeetingID: request.targetID,
            sourceMeetingID: request.sourceID,
            offsetSeconds: request.offsetSeconds,
            mergedAudioDuration: request.mergedAudioDuration,
            newAudioDirectory: target.audioDirectory,
            copiedSegmentCount: segmentMap.count,
            copiedContextItemCount: contextMap.count + (request.continuityNote == nil ? 0 : 1),
            copiedCompanionCardCount: copiedCardsCount,
            newTranscriptRevision: nextRevision)
    }

    static func finalizeMergedMeetings(
        target: inout MeetingRecord,
        source: inout MeetingRecord,
        mergedDuration: TimeInterval?,
        ctx: MergeContext,
        in db: Database
    ) throws {
        if let mergedDuration, mergedDuration.isFinite, mergedDuration > 0 {
            // The later session may have outlived its audio.
            let laterDuration = max(
                source.endedAt?.timeIntervalSince(source.startedAt) ?? 0,
                try lastSegmentEnd(ctx.sourceKey, in: db) ?? 0)
            target.endedAt = target.startedAt.addingTimeInterval(
                max(mergedDuration, ctx.offsetSeconds + laterDuration))
        } else {
            target.endedAt = max(target.endedAt ?? target.startedAt, source.endedAt ?? source.startedAt)
        }
        target.lastSessionEndedAt = source.lastSessionEndedAt ?? source.endedAt ?? source.startedAt
        target.transcriptRevision = ctx.newRevision
        if target.excludeFromSystemIndex || source.excludeFromSystemIndex {
            target.excludeFromSystemIndex = true
            target.systemIndexExclusionChangedAt = ctx.timestamp
        }
        try recoverFailedTranscription(&target, at: ctx.timestamp, in: db)
        target.updatedAt = ctx.timestamp
        try target.update(db)

        source.deletedAt = ctx.timestamp
        source.updatedAt = ctx.timestamp
        try source.update(db)
    }

    /// A failed transcription read audio the merge replaced. Its job is retired
    /// too: left as failed, the next finished job would bring the error back.
    static func recoverFailedTranscription(
        _ target: inout MeetingRecord,
        at timestamp: Date,
        in db: Database
    ) throws {
        let kinds = [ProcessingJobKind.transcription.rawValue, ProcessingJobKind.refine.rawValue]
        let failed = try ProcessingJobRecord
            .filter(Column("meetingID") == target.id)
            .filter(kinds.contains(Column("kind")))
            .filter(Column("state") == ProcessingJobState.failed.rawValue)
            .fetchAll(db)
        for var job in failed {
            job.state = ProcessingJobState.cancelled.rawValue
            job.updatedAt = timestamp
            try job.update(db)
        }
        guard target.lifecycleState == MeetingLifecycleState.needsAttention.rawValue else { return }
        let error = target.lastProcessingError
        guard error == nil || error?.hasPrefix("transcription.") == true
            || failed.contains(where: { $0.errorCode == error })
        else { return }
        target.lifecycleState = MeetingLifecycleState.ready.rawValue
        target.lastProcessingError = nil
    }

    static func lastSegmentEnd(_ meetingKey: String, in db: Database) throws -> TimeInterval? {
        try Double.fetchOne(
            db,
            sql: "SELECT MAX(endTime) FROM segment WHERE meetingID = ? AND deletedAt IS NULL",
            arguments: [meetingKey])
    }

    /// Audio must be as settled as compression requires: an interrupted capture
    /// still owns the only copy of files the merge would leave behind.
    static func requireMergeable(_ meeting: MeetingRecord, id: MeetingID, in db: Database) throws {
        guard meeting.lifecycleState != MeetingLifecycleState.recording.rawValue else {
            throw StorageError.meetingMergeUnavailable("recording is still active")
        }
        let activeCount = try ProcessingJobRecord
            .filter(Column("meetingID") == meeting.id)
            .filter([ProcessingJobState.pending.rawValue, ProcessingJobState.running.rawValue]
                .contains(Column("state")))
            .fetchCount(db)
        guard activeCount == 0 else {
            throw StorageError.meetingMergeUnavailable("background processing jobs are still running")
        }
        guard try !audioMayBeElsewhere(meeting.id, in: db) else {
            throw StorageError.meetingMergeAudioElsewhere
        }
        guard let directory = meeting.audioDirectory else { return }
        guard try settledAudioOwner(
            relativeAudioDirectory: directory, expectedMeetingID: id, admitsNeedsAttention: true, in: db) != nil
        else {
            throw StorageError.meetingMergeUnavailable("audio is not settled")
        }
    }

    static func validateMergePreconditions(
        target: MeetingRecord,
        source: MeetingRecord,
        request: MeetingMergeCommitRequest,
        in db: Database
    ) throws {
        guard target.transcriptRevision == request.expectedTargetRevision else {
            throw StorageError.staleMergeRevision(
                meetingID: request.targetID,
                expected: request.expectedTargetRevision,
                actual: target.transcriptRevision)
        }
        guard source.transcriptRevision == request.expectedSourceRevision else {
            throw StorageError.staleMergeRevision(
                meetingID: request.sourceID,
                expected: request.expectedSourceRevision,
                actual: source.transcriptRevision)
        }
        try requireMergeable(target, id: request.targetID, in: db)
        try requireMergeable(source, id: request.sourceID, in: db)
        guard try source.startedAt >= target.meeting.sessionEnd else {
            throw StorageError.meetingMergeOverlap
        }
    }

    static func mergeSpeakers(
        _ ctx: MergeContext,
        in db: Database
    ) throws -> [String: String] {
        let targetSpeakers = try SpeakerRecord
            .filter(Column("meetingID") == ctx.targetKey)
            .filter(Column("deletedAt") == nil)
            .fetchAll(db)
        let sourceSpeakers = try SpeakerRecord
            .filter(Column("meetingID") == ctx.sourceKey)
            .filter(Column("deletedAt") == nil)
            .order(Column("label").asc, Column("id").asc)
            .fetchAll(db)

        let targetMe = targetSpeakers.first(where: \.isMe)
        var targetByPersonID: [String: SpeakerRecord] = [:]
        for speaker in targetSpeakers {
            if let pid = speaker.personID {
                targetByPersonID[pid] = speaker
            }
        }
        var usedLabels = Set(targetSpeakers.map(\.label))
        var nextIndex = 1
        func nextSequentialLabel() -> String {
            while usedLabels.contains("S\(nextIndex)") {
                nextIndex += 1
            }
            let label = "S\(nextIndex)"
            usedLabels.insert(label)
            nextIndex += 1
            return label
        }

        var map: [String: String] = [:]
        for src in sourceSpeakers {
            if src.isMe, let targetMe {
                map[src.id] = targetMe.id
                continue
            }
            if let pid = src.personID, let existing = targetByPersonID[pid] {
                map[src.id] = existing.id
                continue
            }
            let newID = SpeakerID()
            let newLabel = src.isMe ? "Me" : nextSequentialLabel()
            let speaker = Speaker(
                id: newID,
                meetingID: ctx.targetID,
                label: newLabel,
                displayName: src.displayName,
                isMe: src.isMe,
                personID: src.personID.flatMap(UUID.init).map { PersonID(rawValue: $0) })
            let inserted = SpeakerRecord(speaker, createdAt: ctx.timestamp, updatedAt: ctx.timestamp)
            try inserted.insert(db)
            map[src.id] = newID.rawValue.uuidString
            if let pid = src.personID {
                targetByPersonID[pid] = inserted
            }
        }
        return map
    }

    static func mergeSegmentsAndWords(
        _ ctx: MergeContext,
        speakerMap: [String: String],
        in db: Database
    ) throws -> [String: String] {
        let sourceSegments = try SegmentRecord
            .filter(Column("meetingID") == ctx.sourceKey)
            .filter(Column("deletedAt") == nil)
            .order(Column("startTime").asc, Column("endTime").asc, Column("id").asc)
            .fetchAll(db)

        var segmentMap: [String: String] = [:]
        for src in sourceSegments {
            let originalDomain = try src.segment
            let newID = UUID()
            let remappedSpeaker = src.speakerID.flatMap { speakerMap[$0] }
                .flatMap(UUID.init).map { SpeakerID(rawValue: $0) }
            let shifted = TranscriptSegment(
                id: newID,
                meetingID: ctx.targetID,
                speakerID: remappedSpeaker,
                channel: originalDomain.channel,
                text: originalDomain.text,
                rawText: originalDomain.rawText,
                language: originalDomain.language,
                startTime: originalDomain.startTime + ctx.offsetSeconds,
                endTime: originalDomain.endTime + ctx.offsetSeconds,
                confidence: originalDomain.confidence,
                isFinal: originalDomain.isFinal)
            try SegmentRecord(shifted, createdAt: ctx.timestamp, updatedAt: ctx.timestamp).insert(db)
            segmentMap[src.id] = newID.uuidString

            if let rawWords = try Data.fetchOne(
                db,
                sql: "SELECT data FROM segmentWords WHERE segmentID = ?",
                arguments: [src.id]),
               let decoded = SegmentWordsCodec.decode(rawWords, for: originalDomain) {
                let shiftedWords = decoded.map { word in
                    TimedWord(
                        text: word.text,
                        startTime: word.startTime + ctx.offsetSeconds,
                        endTime: word.endTime + ctx.offsetSeconds,
                        hasLeadingSpace: word.hasLeadingSpace,
                        isInterpolated: word.isInterpolated)
                }
                if let encoded = SegmentWordsCodec.encode(shiftedWords, for: shifted) {
                    try db.execute(
                        sql: "INSERT INTO segmentWords (segmentID, data) VALUES (?, ?)",
                        arguments: [newID.uuidString, encoded])
                }
            }
        }
        return segmentMap
    }

    static func mergeContextItems(
        _ ctx: MergeContext,
        continuityNote: String?,
        in db: Database
    ) throws -> [String: String] {
        let sourceItems = try ContextItemRecord
            .filter(Column("meetingID") == ctx.sourceKey)
            .filter(Column("deletedAt") == nil)
            .order(Column("timestamp").asc, Column("id").asc)
            .fetchAll(db)

        if let continuityNote {
            let note = ContextItem(
                id: UUID(),
                meetingID: ctx.targetID,
                kind: .note,
                content: continuityNote,
                timestamp: ctx.offsetSeconds)
            try ContextItemRecord(note, createdAt: ctx.timestamp, updatedAt: ctx.timestamp).insert(db)
        }

        var map: [String: String] = [:]
        for src in sourceItems {
            let domain = try src.item
            let newID = UUID()
            map[src.id] = newID.uuidString
            let copied = ContextItem(
                id: newID,
                meetingID: ctx.targetID,
                kind: domain.kind,
                content: domain.content,
                timestamp: domain.timestamp + ctx.offsetSeconds)
            try ContextItemRecord(copied, createdAt: ctx.timestamp, updatedAt: ctx.timestamp).insert(db)
        }
        return map
    }

    /// Radar items and topics confirmed in the later meeting now belong to the
    /// merged one, with their evidence on the copied lines.
    static func relinkConfirmedHistory(
        _ ctx: MergeContext,
        sourceRevision: Int,
        copies: [String: String],
        in db: Database
    ) throws {
        for (oldID, newID) in copies.merging([ctx.sourceKey: ctx.targetKey], uniquingKeysWith: { $1 }) {
            try db.execute(
                sql: "INSERT INTO meetingMergeRelink (oldID, newID) VALUES (?, ?)",
                arguments: [oldID, newID])
        }
        for history in MeetingMergeHistory.all {
            try history.relink(
                from: ctx.sourceKey, revision: sourceRevision,
                to: ctx.targetKey, revision: ctx.newRevision, in: db)
        }
        try db.execute(sql: "DELETE FROM meetingMergeRelink")
    }

    static func mergeCompanionCards(
        _ ctx: MergeContext,
        segmentMap: [String: String],
        in db: Database
    ) throws -> Int {
        let sourceCards = try CompanionCardRecord
            .filter(Column("meetingID") == ctx.sourceKey)
            .filter(Column("deletedAt") == nil)
            .order(Column("askedAt").asc, Column("id").asc)
            .fetchAll(db)

        for src in sourceCards {
            let newCardID = UUID().uuidString
            var copied = src
            copied.id = newCardID
            copied.meetingID = ctx.targetKey
            copied.askedAt = src.askedAt + ctx.offsetSeconds
            copied.generationRunID = nil
            copied.createdAt = ctx.timestamp
            copied.updatedAt = ctx.timestamp
            copied.deletedAt = nil
            try copied.insert(db)

            if let evidence = try CompanionCardEvidenceRecord
                .filter(Column("cardID") == src.id)
                .fetchOne(db) {
                let newEvidenceID = UUID().uuidString
                let copiedEvidence = CompanionCardEvidenceRecord(
                    id: newEvidenceID,
                    cardID: newCardID,
                    sourceTranscriptRevision: ctx.newRevision,
                    createdAt: ctx.timestamp)
                try copiedEvidence.insert(db)

                let segLinks = try CompanionCardEvidenceSegmentRecord
                    .filter(Column("evidenceID") == evidence.id)
                    .order(Column("role").asc, Column("ordinal").asc)
                    .fetchAll(db)
                for link in segLinks {
                    let remapped = link.segmentID.flatMap { segmentMap[$0] }
                    let copiedLink = CompanionCardEvidenceSegmentRecord(
                        id: UUID().uuidString,
                        evidenceID: newEvidenceID,
                        role: link.role,
                        segmentID: remapped,
                        ordinal: link.ordinal,
                        createdAt: ctx.timestamp)
                    try copiedLink.insert(db)
                }
            }
        }
        return sourceCards.count
    }

    static func applyMergedAudioAndHold(
        target: inout MeetingRecord,
        newAudioDirectory: String?,
        audioAssets: [AudioAsset],
        holdDuration: TimeInterval,
        at timestamp: Date,
        in db: Database
    ) throws {
        guard let newAudioDirectory else { return }
        if let previousDirectory = target.audioDirectory,
           previousDirectory != newAudioDirectory {
            let expiresAt = timestamp.addingTimeInterval(max(0, holdDuration))
            try db.execute(
                sql: """
                    INSERT OR REPLACE INTO audioDirectoryHold (relativeDirectory, meetingID, expiresAt)
                    VALUES (?, ?, ?)
                    """,
                arguments: [previousDirectory, target.id, expiresAt])
        }
        // The merged file is no import copy; a stale claim would keep it from
        // ever being compressed, trimmed or expired. The input row cascades.
        try db.execute(
            sql: "DELETE FROM processingJob WHERE meetingID = ? AND kind = ?",
            arguments: [target.id, ProcessingJobKind.audioImport.rawValue])
        // Replace target's audioAsset rows cleanly so old directories are not
        // pinned permanently by tombstoned audioAsset rows.
        try db.execute(
            sql: "DELETE FROM audioAsset WHERE meetingID = ?",
            arguments: [target.id])
        for asset in audioAssets {
            try AudioAssetRecord(asset).insert(db)
        }
        target.audioDirectory = newAudioDirectory
    }

    static func invalidateDerivedProjectionsAfterMerge(
        targetKey: String,
        targetID: MeetingID,
        mergedDuration: TimeInterval?,
        at timestamp: Date,
        in db: Database
    ) throws {
        try db.execute(sql: "DELETE FROM meetingVoiceColumns WHERE meetingID = ?", arguments: [targetKey])
        try db.execute(
            sql: """
                DELETE FROM meetingBriefLine WHERE sourceID IN (
                    SELECT id FROM meetingBriefSource WHERE sourceMeetingID = ?
                )
                """,
            arguments: [targetKey])
        try db.execute(sql: "DELETE FROM meetingBriefSource WHERE sourceMeetingID = ?", arguments: [targetKey])
        try db.execute(sql: "DELETE FROM speakerNameProposal WHERE meetingID = ?", arguments: [targetKey])
        try db.execute(sql: "DELETE FROM skillOfferProposal WHERE meetingID = ?", arguments: [targetKey])

        // Clear derived memory-graph edges for target; triggers and cursor force rebuild.
        try db.execute(sql: "DELETE FROM meetingMemoryGraphMeetingPerson WHERE meetingID = ?", arguments: [targetKey])
        try db.execute(sql: "DELETE FROM meetingMemoryGraphMeetingTopic WHERE meetingID = ?", arguments: [targetKey])
        try db.execute(
            sql: "DELETE FROM meetingMemoryGraphMeetingDecision WHERE meetingID = ?",
            arguments: [targetKey])
        try db.execute(
            sql: "DELETE FROM meetingMemoryGraphMeetingCommitment WHERE meetingID = ?",
            arguments: [targetKey])

        try refreshTranscriptCorrectionSearchProjection(meetingID: targetID, in: db)
        // Like a correction, a merge is the user's own act: the summary it needs
        // must not run out of the readmissions kept for automatic renames.
        try db.execute(sql: "DELETE FROM summaryNameReadmission WHERE meetingID = ?", arguments: [targetKey])

        if let mergedDuration, mergedDuration.isFinite, mergedDuration > 0 {
            try db.execute(
                sql: """
                    UPDATE meetingPlaybackPosition
                    SET positionSeconds = 0, heardAt = NULL, updatedAt = ?
                    WHERE meetingID = ? AND positionSeconds > ?
                    """,
                arguments: [timestamp, targetKey, mergedDuration])
        }
    }
}
