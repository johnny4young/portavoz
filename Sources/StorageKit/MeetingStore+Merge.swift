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
    public let syncExposure: MeetingSyncExposure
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
        syncExposure: MeetingSyncExposure,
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
        self.syncExposure = syncExposure
        self.timestamp = timestamp
    }
}

/// Where the audio of a merged meeting lives now, compared with a held original.
public struct HeldAudioReplacement: Equatable, Sendable {
    public let relativeDirectory: String
    public let channels: [AudioChannel]

    public init(relativeDirectory: String, channels: [AudioChannel]) {
        self.relativeDirectory = relativeDirectory
        self.channels = channels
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
        sourceID: MeetingID,
        syncExposure: MeetingSyncExposure
    ) async throws -> TimeInterval? {
        try await database.read { db in
            for id in [targetID, sourceID] {
                guard let meeting = try MeetingRecord
                    .filter(Column("id") == id.rawValue.uuidString)
                    .filter(Column("deletedAt") == nil)
                    .fetchOne(db)
                else { throw StorageError.meetingNotFound(id) }
                try Self.requireMergeable(meeting, id: id, syncExposure: syncExposure, in: db)
            }
            try Self.requireTranscriptsKeepTheirAudio(targetID, sourceID, in: db)
            return try Self.lastSegmentEnd(targetID.rawValue.uuidString, in: db)
        }
    }

    /// No folder and no trace that this Mac ever had one. Audio does not sync, so
    /// this may be a text-only meeting or one recorded on another Mac.
    static func audioMayBeElsewhere(_ meetingKey: String, in db: Database) throws -> Bool {
        try Bool.fetchOne(
            db,
            sql: """
                SELECT COALESCE(TRIM(audioDirectory), '') = ''
                    AND NOT EXISTS (SELECT 1 FROM audioAsset WHERE audioAsset.meetingID = meeting.id)
                FROM meeting WHERE id = ?
                """,
            arguments: [meetingKey]) ?? false
    }

    /// An interrupted capture still owns files that only recovery can finish.
    static func captureIsUnfinished(_ meeting: MeetingRecord, in db: Database) throws -> Bool {
        guard meeting.audioDirectory != nil,
              meeting.lifecycleState == MeetingLifecycleState.needsAttention.rawValue
        else { return false }
        if meeting.lastProcessingError?.hasPrefix("capture.") == true { return true }
        return try AudioAssetRecord
            .filter(Column("meetingID") == meeting.id)
            .filter(Column("role") == AudioAssetRole.capture.rawValue)
            .filter(Column("healthStatus") == AudioAssetHealthStatus.pending.rawValue)
            .filter(Column("deletedAt") == nil)
            .filter(Column("supersededAt") == nil)
            .fetchCount(db) > 0
    }

    /// One rule for the banner, the sheet and the merge: what is offered can be merged.
    static func mergeRefusal(
        _ id: MeetingID, syncExposure: MeetingSyncExposure, in db: Database
    ) throws -> StorageError? {
        let meetingKey = id.rawValue.uuidString
        guard let meeting = try MeetingRecord.fetchOne(db, key: meetingKey) else { return nil }
        // First: once synced, no other Mac can merge it either.
        if try syncExposure.includes(id) || wasHandedToSync(meetingKey, in: db) { return .meetingMergeSynced }
        if try audioMayBeElsewhere(meetingKey, in: db) { return .meetingMergeAudioElsewhere }
        if try captureIsUnfinished(meeting, in: db) { return .meetingMergeCaptureUnfinished }
        return try transcriptionIsUnfinished(meeting, in: db) ? .meetingMergeTranscriptUnfinished : nil
    }

    static func requireNoMergeRefusal(
        _ id: MeetingID, syncExposure: MeetingSyncExposure, in db: Database
    ) throws {
        if let refusal = try mergeRefusal(id, syncExposure: syncExposure, in: db) { throw refusal }
    }

    /// Each part passes `mergeRefusal` alone; only the pair shows this.
    static func requireTranscriptsKeepTheirAudio(
        _ first: MeetingID, _ second: MeetingID, in db: Database
    ) throws {
        func content(_ id: MeetingID) throws -> MeetingMergeContent {
            let key = id.rawValue.uuidString
            return MeetingMergeContent(
                segmentCount: try SegmentRecord
                    .filter(Column("meetingID") == key)
                    .filter(Column("deletedAt") == nil)
                    .fetchCount(db),
                audioDirectory: try MeetingRecord.fetchOne(db, key: key)?.audioDirectory)
        }
        if try content(first).losesTranscript(mergedWith: content(second)) {
            throw StorageError.meetingMergeTranscriptWithoutAudio
        }
    }

    /// Sent to or received from another Mac at any time, or about to be sent.
    static func wasHandedToSync(_ meetingKey: String, in db: Database) throws -> Bool {
        try Bool.fetchOne(
            db,
            sql: """
                SELECT acknowledgedGeneration > 0 OR stagedAt IS NOT NULL
                FROM meetingSyncState WHERE meetingID = ?
                """,
            arguments: [meetingKey]) ?? false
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

    /// Held directories whose window has elapsed and that no meeting points to.
    /// `audioReplacing(heldDirectory:)` decides whether each may really go.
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

    /// The folder and channels that took the place of a held one. Nil when the
    /// meeting is gone or its audio was removed, so nothing is left to wait for.
    public func audioReplacing(heldDirectory: String) async throws -> HeldAudioReplacement? {
        try await database.read { db in
            guard let row = try Row.fetchOne(
                db,
                sql: """
                    SELECT meeting.id, meeting.audioDirectory FROM audioDirectoryHold
                    JOIN meeting ON meeting.id = audioDirectoryHold.meetingID
                    WHERE relativeDirectory = ? AND meeting.audioDirectory IS NOT NULL
                    """,
                arguments: [heldDirectory])
            else { return nil }
            let channels = try String.fetchAll(
                db,
                sql: "SELECT DISTINCT channel FROM audioAsset WHERE meetingID = ? AND deletedAt IS NULL",
                arguments: [row["id"] as String])
            return HeldAudioReplacement(
                relativeDirectory: row["audioDirectory"],
                channels: channels.compactMap(AudioChannel.init(rawValue:)))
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

extension MeetingStore {
    struct MergeContext {
        let sourceKey: String
        let targetKey: String
        let targetID: MeetingID
        let offsetSeconds: TimeInterval
        let sourceRevision: Int
        let targetRevision: Int
        /// Above both: evidence left stale must match no current revision.
        let newRevision: Int
        let timestamp: Date

        init(_ request: MeetingMergeCommitRequest, target: MeetingRecord, source: MeetingRecord) {
            sourceKey = source.id
            targetKey = target.id
            targetID = request.targetID
            offsetSeconds = request.offsetSeconds
            sourceRevision = source.transcriptRevision
            targetRevision = target.transcriptRevision
            newRevision = max(target.transcriptRevision, source.transcriptRevision) + 1
            timestamp = request.timestamp
        }
    }
}

private extension MeetingStore {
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

        let ctx = MergeContext(request, target: target, source: source)

        let runs = try copyPrivacyRecords(from: sourceKey, to: targetKey, in: db)
        let corrected = try correctedSegmentIDs(in: [sourceKey, targetKey], db: db)
        let (speakerMap, newSpeakers) = try mergeSpeakers(ctx, in: db)
        let segmentMap = try mergeSegmentsAndWords(ctx, speakerMap: speakerMap, in: db)
        let contextMap = try mergeContextItems(ctx, continuityNote: request.continuityNote, in: db)
        try renewCardEvidence(ctx, corrected: corrected, in: db)
        let copiedCardsCount = try mergeCompanionCards(
            ctx, segmentMap: segmentMap.filter { !corrected.contains($0.key) }, runs: runs, in: db)
        try relinkConfirmedHistory(
            ctx, copies: segmentMap.merging(contextMap) { segment, _ in segment }, corrected: corrected, in: db)

        for key in [sourceKey, targetKey] { try keepCompletedImport(key, at: request.timestamp, in: db) }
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
        try carryPostMeetingAction(from: sourceKey, to: targetKey, in: db)
        try invalidateDerivedProjectionsAfterMerge(
            targetKey: targetKey, targetID: request.targetID,
            addedAudio: request.newAudioDirectory != nil, at: request.timestamp, in: db)
        try carrySpeakerNaming(
            from: request.sourceID, to: request.targetID, newSpeakers: newSpeakers,
            revision: ctx.newRevision, at: request.timestamp, in: db)

        return MeetingMergeResult(
            targetMeetingID: request.targetID,
            sourceMeetingID: request.sourceID,
            offsetSeconds: request.offsetSeconds,
            mergedAudioDuration: request.mergedAudioDuration,
            newAudioDirectory: target.audioDirectory,
            copiedSegmentCount: segmentMap.count,
            copiedContextItemCount: contextMap.count + (request.continuityNote == nil ? 0 : 1),
            copiedCompanionCardCount: copiedCardsCount,
            newTranscriptRevision: ctx.newRevision)
    }

    static func finalizeMergedMeetings(
        target: inout MeetingRecord,
        source: inout MeetingRecord,
        mergedDuration: TimeInterval?,
        ctx: MergeContext,
        in db: Database
    ) throws {
        // The end follows the joined timeline, with or without audio: the real
        // one would count the gap as meeting time. A session may outlive its audio.
        let laterDuration = max(
            source.endedAt?.timeIntervalSince(source.startedAt) ?? 0,
            try lastSegmentEnd(ctx.sourceKey, in: db) ?? 0)
        target.endedAt = target.startedAt.addingTimeInterval(
            max(mergedDuration ?? 0, ctx.offsetSeconds + laterDuration))
        target.lastSessionEndedAt = source.lastSessionEndedAt ?? source.endedAt ?? source.startedAt
        target.transcriptRevision = ctx.newRevision
        if source.excludeFromSystemIndex { target.excludeFromSystemIndex = true }
        target.language = target.language ?? source.language
        try settleFinishedTranscription(of: &target, at: ctx.timestamp, in: db)
        target.updatedAt = ctx.timestamp
        try target.update(db)

        try db.execute(
            sql: """
                UPDATE meeting SET calendarEventID = (SELECT calendarEventID FROM meeting WHERE id = ?)
                WHERE id = ? AND calendarEventID IS NULL
                """,
            arguments: [ctx.sourceKey, ctx.targetKey])

        // The receipt cannot vouch for a part from before egress was tracked.
        try db.execute(
            sql: """
                UPDATE meeting SET contentStoredSince = (
                    SELECT MIN(COALESCE(contentStoredSince, createdAt)) FROM meeting WHERE id IN (?, ?))
                WHERE id = ?
                """,
            arguments: [ctx.targetKey, ctx.sourceKey, ctx.targetKey])

        source.deletedAt = ctx.timestamp
        source.updatedAt = ctx.timestamp
        try source.update(db)
    }

    static func lastSegmentEnd(_ meetingKey: String, in db: Database) throws -> TimeInterval? {
        try Double.fetchOne(
            db,
            sql: "SELECT MAX(endTime) FROM segment WHERE meetingID = ? AND deletedAt IS NULL",
            arguments: [meetingKey])
    }

    /// Audio must be as settled as compression requires: an interrupted capture
    /// still owns the only copy of files the merge would leave behind.
    static func requireMergeable(
        _ meeting: MeetingRecord, id: MeetingID, syncExposure: MeetingSyncExposure, in db: Database
    ) throws {
        guard meeting.lifecycleState != MeetingLifecycleState.recording.rawValue else {
            throw StorageError.meetingMergeUnavailable("recording is still active")
        }
        try requireNoMergeRefusal(id, syncExposure: syncExposure, in: db)
        let activeCount = try ProcessingJobRecord
            .filter(Column("meetingID") == meeting.id)
            .filter([ProcessingJobState.pending.rawValue, ProcessingJobState.running.rawValue]
                .contains(Column("state")))
            .fetchCount(db)
        guard activeCount == 0 else {
            throw StorageError.meetingMergeUnavailable("background processing jobs are still running")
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
        try requireMergeable(target, id: request.targetID, syncExposure: request.syncExposure, in: db)
        try requireMergeable(source, id: request.sourceID, syncExposure: request.syncExposure, in: db)
        try requireTranscriptsKeepTheirAudio(request.targetID, request.sourceID, in: db)
        guard try source.startedAt >= target.meeting.sessionEnd else {
            throw StorageError.meetingMergeOverlap
        }
    }

    static func mergeSpeakers(
        _ ctx: MergeContext,
        in db: Database
    ) throws -> (map: [String: String], added: [String: SpeakerRecord]) {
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
        var targetByPersonID = Dictionary(
            targetSpeakers.compactMap { speaker in speaker.personID.map { ($0, speaker) } },
            uniquingKeysWith: { _, last in last })
        let usedLabels = Set(targetSpeakers.map(\.label))
        var freeLabels = (1...).lazy.map { "S\($0)" }.filter { !usedLabels.contains($0) }.makeIterator()

        let sameName = speakersSharingAName(sourceSpeakers, targetSpeakers)

        var map: [String: String] = [:]
        var added: [String: SpeakerRecord] = [:]
        for src in sourceSpeakers {
            if src.isMe, let targetMe {
                map[src.id] = targetMe.id
                continue
            }
            if let pid = src.personID, let existing = targetByPersonID[pid] {
                map[src.id] = existing.id
                continue
            }
            if var existing = sameName[src.id] {
                if existing.personID == nil, let personID = src.personID {
                    existing.personID = personID
                    existing.updatedAt = ctx.timestamp
                    try existing.update(db)
                    targetByPersonID[personID] = existing
                }
                map[src.id] = existing.id
                continue
            }
            let newID = SpeakerID()
            let newLabel = src.isMe ? "Me" : freeLabels.next() ?? "S"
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
            added[src.id] = inserted
            if let pid = src.personID {
                targetByPersonID[pid] = inserted
            }
        }
        return (map, added)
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
    /// merged one, with their evidence on the copied lines. Those of the earlier
    /// one stay, at the new revision.
    static func relinkConfirmedHistory(
        _ ctx: MergeContext,
        copies: [String: String],
        corrected: Set<String>,
        in db: Database
    ) throws {
        for (oldID, newID) in copies.merging(
            [ctx.sourceKey: ctx.targetKey, ctx.targetKey: ctx.targetKey], uniquingKeysWith: { $1 }) {
            try db.execute(
                sql: "INSERT INTO meetingMergeRelink (oldID, newID) VALUES (?, ?)",
                arguments: [oldID, newID])
        }
        let correctedIDs = try jsonArray(corrected.union(corrected.compactMap { copies[$0] }))
        for history in MeetingMergeHistory.all {
            for (key, revision) in [(ctx.targetKey, ctx.targetRevision), (ctx.sourceKey, ctx.sourceRevision)] {
                try history.relink(
                    from: key, revision: revision, to: ctx.targetKey, revision: ctx.newRevision,
                    correctedIDs: correctedIDs, in: db)
            }
        }
        try db.execute(sql: "DELETE FROM meetingMergeRelink")
    }

    static func mergeCompanionCards(
        _ ctx: MergeContext,
        segmentMap: [String: String],
        runs: [String: String],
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
            copied.generationRunID = src.generationRunID.flatMap { runs[$0] }
            copied.createdAt = ctx.timestamp
            copied.updatedAt = ctx.timestamp
            copied.deletedAt = nil
            try copied.insert(db)

            // Same rule as the target's cards: evidence that is no longer current stays behind.
            if let evidence = try CompanionCardEvidenceRecord
                .filter(Column("cardID") == src.id)
                .filter(Column("sourceTranscriptRevision") == ctx.sourceRevision)
                .fetchOne(db) {
                let newEvidenceID = UUID().uuidString
                let segLinks = try CompanionCardEvidenceSegmentRecord
                    .filter(Column("evidenceID") == evidence.id)
                    .order(Column("role").asc, Column("ordinal").asc)
                    .fetchAll(db)
                guard segLinks.allSatisfy({ $0.segmentID.map { segmentMap[$0] != nil } ?? false }) else { continue }
                let copiedEvidence = CompanionCardEvidenceRecord(
                    id: newEvidenceID,
                    cardID: newCardID,
                    sourceTranscriptRevision: ctx.newRevision,
                    createdAt: ctx.timestamp)
                try copiedEvidence.insert(db)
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
        addedAudio: Bool,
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

        // The position stays valid; only the added audio has not been heard.
        if addedAudio {
            try db.execute(
                sql: """
                    UPDATE meetingPlaybackPosition SET heardAt = NULL, updatedAt = ?
                    WHERE meetingID = ? AND heardAt IS NOT NULL
                    """,
                arguments: [timestamp, targetKey])
        }
    }
}
