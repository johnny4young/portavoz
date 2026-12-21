import Foundation
import GRDB
import PortavozCore

/// Stored capture-channel metadata used to estimate AAC savings without decoding files.
public struct AudioCompressionCandidateChannel: Equatable, Sendable {
    public let channel: AudioChannel
    public let durationSeconds: TimeInterval?
    public let sampleRate: Double?
    public let channelCount: Int?

    public init(
        channel: AudioChannel,
        durationSeconds: TimeInterval?,
        sampleRate: Double?,
        channelCount: Int?
    ) {
        self.channel = channel
        self.durationSeconds = durationSeconds
        self.sampleRate = sampleRate
        self.channelCount = channelCount
    }
}

/// Settled meeting eligible for audio compression inspection or batch processing.
public struct AudioCompressionCandidate: Equatable, Sendable {
    public let meetingID: MeetingID
    public let relativeAudioDirectory: String
    public let startedAt: Date
    public let settledAnchorDate: Date
    public let channelAssets: [AudioCompressionCandidateChannel]

    public init(
        meetingID: MeetingID,
        relativeAudioDirectory: String,
        startedAt: Date,
        settledAnchorDate: Date? = nil,
        channelAssets: [AudioCompressionCandidateChannel] = []
    ) {
        self.meetingID = meetingID
        self.relativeAudioDirectory = relativeAudioDirectory
        self.startedAt = startedAt
        self.settledAnchorDate = settledAnchorDate ?? startedAt
        self.channelAssets = channelAssets
    }
}

extension MeetingStore {
    /// Lists every live `ready` meeting directory admitted by `settledAudioOwner`,
    /// with stored capture-channel durations for savings estimation. Unlike
    /// manual compression, the batch never admits `needsAttention` meetings.
    public func audioCompressionCandidates() async throws -> [AudioCompressionCandidate] {
        try await database.read { db in
            let rows = try MeetingRecord
                .filter(Column("deletedAt") == nil)
                .filter(Column("audioDirectory") != nil)
                .order(Column("startedAt").asc, Column("id").asc)
                .fetchAll(db)

            struct AdmittedMeeting {
                let meetingID: MeetingID
                let key: String
                let directory: String
                let startedAt: Date
                let settledAnchorDate: Date
            }
            var admitted: [AdmittedMeeting] = []
            for row in rows {
                guard let directory = row.audioDirectory,
                      let meeting = try Self.settledAudioOwner(
                        relativeAudioDirectory: directory,
                        expectedMeetingID: nil,
                        admitsNeedsAttention: false,
                        in: db),
                      meeting.id == row.id,
                      let uuid = UUID(uuidString: meeting.id)
                else { continue }
                let anchor = try Self.audioSettledAnchorDate(for: meeting, in: db)
                admitted.append(AdmittedMeeting(
                    meetingID: MeetingID(rawValue: uuid),
                    key: meeting.id,
                    directory: directory,
                    startedAt: meeting.startedAt,
                    settledAnchorDate: anchor))
            }
            guard !admitted.isEmpty else { return [] }

            let keys = admitted.map(\.key)
            let assetRows = try AudioAssetRecord
                .filter(keys.contains(Column("meetingID")))
                .filter(Column("role") == AudioAssetRole.capture.rawValue)
                .filter(Column("deletedAt") == nil)
                .filter(Column("supersededAt") == nil)
                .order(Column("channel"), Column("createdAt"))
                .fetchAll(db)
            let grouped = Dictionary(grouping: assetRows, by: \.meetingID)

            return admitted.map { item in
                let channels = (grouped[item.key] ?? []).compactMap { asset -> AudioCompressionCandidateChannel? in
                    guard let channel = AudioChannel(rawValue: asset.channel) else { return nil }
                    return AudioCompressionCandidateChannel(
                        channel: channel,
                        durationSeconds: asset.durationSeconds,
                        sampleRate: asset.sampleRate,
                        channelCount: asset.channelCount)
                }
                return AudioCompressionCandidate(
                    meetingID: item.meetingID,
                    relativeAudioDirectory: item.directory,
                    startedAt: item.startedAt,
                    settledAnchorDate: item.settledAnchorDate,
                    channelAssets: channels)
            }
        }
    }

    /// Single source of truth for settled meeting audio: one live owner,
    /// `ready` lifecycle, completed import authority when applicable, and zero
    /// `pending` or `running` processing jobs. Trim rewrites the transcript, so
    /// it keeps requiring `ready`.
    public func isMeetingAudioSettled(
        meetingID: MeetingID,
        relativeAudioDirectory: String
    ) async throws -> Bool {
        try await database.read { db in
            try Self.settledAudioOwner(
                relativeAudioDirectory: relativeAudioDirectory,
                expectedMeetingID: meetingID,
                admitsNeedsAttention: false,
                in: db) != nil
        }
    }

    /// Destructive replacement requires one live, settled recording owner.
    /// An import's immutable copy remains Retry authority until job success.
    /// A `needsAttention` meeting with no job in flight may compress, as it
    /// could before settled admission existed.
    public func canCompressMeetingAudio(relativeAudioDirectory: String) async throws -> Bool {
        try await database.read { db in
            try Self.settledAudioOwner(
                relativeAudioDirectory: relativeAudioDirectory,
                expectedMeetingID: nil,
                admitsNeedsAttention: true,
                in: db) != nil
        }
    }

    /// The batch's per-meeting re-check: like its candidate list, `ready` only.
    public func canBatchCompressMeetingAudio(relativeAudioDirectory: String) async throws -> Bool {
        try await database.read { db in
            try Self.settledAudioOwner(
                relativeAudioDirectory: relativeAudioDirectory,
                expectedMeetingID: nil,
                admitsNeedsAttention: false,
                in: db) != nil
        }
    }

    /// Inserts or updates derived `.compressed` `audioAsset` rows for a live
    /// meeting without altering capture rows (`supersededAt` remains nil) or
    /// bumping `meetingSyncState`.
    public func recordCompressedAudioAssets(
        _ assets: [CompressedAudioAssetMetadata],
        forRelativeAudioDirectory relativeAudioDirectory: String,
        at timestamp: Date = Date()
    ) async throws {
        guard !assets.isEmpty else { return }
        guard Self.isValidAudioDirectoryPath(relativeAudioDirectory) else { return }
        for asset in assets {
            try StoredAudioPath.validate(asset.relativePath)
            guard asset.relativePath.hasPrefix("\(relativeAudioDirectory)/"),
                  asset.sampleRate.isFinite, asset.sampleRate > 0,
                  asset.channelCount > 0,
                  asset.durationSeconds.isFinite, asset.durationSeconds >= 0,
                  asset.byteCount >= 0,
                  asset.sha256.count == 64
            else {
                throw StorageError.invalidAudioAsset(
                    "invalid compressed audio metadata for \(asset.relativePath)")
            }
        }

        try await database.write { db in
            guard let meeting = try Self.singleLiveAudioDirectoryOwner(
                relativeAudioDirectory, in: db)
            else { return }
            let meetingID = MeetingID(rawValue: try PersistedIdentity.required(
                meeting.id, table: MeetingRecord.databaseTableName, column: "id"))
            let existingAssets = try AudioAssetRecord
                .filter(Column("meetingID") == meeting.id)
                .fetchAll(db)

            for asset in assets {
                try Self.upsertCompressedAsset(
                    asset,
                    meetingID: meetingID,
                    existingAssets: existingAssets,
                    at: timestamp,
                    in: db)
            }
        }
    }

    /// SHA-256 digests of live `.compressed` rows, keyed by channel name
    /// (`system`, `microphone`).
    public func compressedAudioDigests(
        forRelativeAudioDirectory relativeAudioDirectory: String
    ) async throws -> [String: String] {
        guard Self.isValidAudioDirectoryPath(relativeAudioDirectory) else { return [:] }
        return try await database.read { db in
            guard let meeting = try Self.singleLiveAudioDirectoryOwner(
                relativeAudioDirectory, in: db)
            else { return [:] }
            let rows = try AudioAssetRecord
                .filter(Column("meetingID") == meeting.id)
                .filter(Column("role") == AudioAssetRole.compressed.rawValue)
                .filter(Column("deletedAt") == nil)
                .filter(Column("supersededAt") == nil)
                .fetchAll(db)
            var digests: [String: String] = [:]
            for row in rows {
                if let digest = row.sha256 { digests[row.channel] = digest }
            }
            return digests
        }
    }

    /// Soft-tombstones live `.compressed` `audioAsset` rows whose `.m4a` files
    /// are no longer present on disk, leaving `.capture` rows and sync untouched.
    @discardableResult
    public func tombstoneMissingCompressedAudioAssets(
        presentRelativePaths: Set<String>,
        forRelativeAudioDirectory relativeAudioDirectory: String,
        at timestamp: Date = Date()
    ) async throws -> Int {
        guard Self.isValidAudioDirectoryPath(relativeAudioDirectory) else { return 0 }
        return try await database.write { db in
            guard let meeting = try Self.singleLiveAudioDirectoryOwner(
                relativeAudioDirectory, in: db)
            else { return 0 }
            let compressedRows = try AudioAssetRecord
                .filter(Column("meetingID") == meeting.id)
                .filter(Column("role") == AudioAssetRole.compressed.rawValue)
                .filter(Column("deletedAt") == nil)
                .fetchAll(db)

            var tombstoned = 0
            for var row in compressedRows where !presentRelativePaths.contains(row.relativePath) {
                row.deletedAt = timestamp
                row.updatedAt = timestamp
                try row.update(db)
                tombstoned += 1
            }
            return tombstoned
        }
    }

    static func settledAudioOwner(
        relativeAudioDirectory: String,
        expectedMeetingID: MeetingID?,
        admitsNeedsAttention: Bool,
        in db: Database
    ) throws -> MeetingRecord? {
        guard isValidAudioDirectoryPath(relativeAudioDirectory) else { return nil }
        guard let meeting = try singleLiveAudioDirectoryOwner(relativeAudioDirectory, in: db) else {
            return nil
        }
        if let expectedMeetingID, meeting.id != expectedMeetingID.rawValue.uuidString {
            return nil
        }
        var admittedStates: [String] = [MeetingLifecycleState.ready.rawValue]
        if admitsNeedsAttention {
            admittedStates.append(MeetingLifecycleState.needsAttention.rawValue)
        }
        guard admittedStates.contains(meeting.lifecycleState) else { return nil }
        if meeting.lifecycleState == MeetingLifecycleState.needsAttention.rawValue {
            // An interrupted capture still owns unfinished files that recovery reads.
            let processingError: String = meeting.lastProcessingError ?? ""
            guard !processingError.hasPrefix("capture.") else { return nil }
            let pendingCapture = try AudioAssetRecord
                .filter(Column("meetingID") == meeting.id)
                .filter(Column("role") == AudioAssetRole.capture.rawValue)
                .filter(Column("healthStatus") == AudioAssetHealthStatus.pending.rawValue)
                .filter(Column("deletedAt") == nil)
                .filter(Column("supersededAt") == nil)
                .fetchCount(db)
            guard pendingCapture == 0 else { return nil }
        }

        let activeJobs = try ProcessingJobRecord
            .filter(Column("meetingID") == meeting.id)
            .filter([ProcessingJobState.pending.rawValue, ProcessingJobState.running.rawValue]
                .contains(Column("state")))
            .fetchCount(db)
        guard activeJobs == 0 else { return nil }

        let parts = relativeAudioDirectory.split(separator: "/", omittingEmptySubsequences: false)
        let importJobs = try ProcessingJobRecord
            .filter(Column("meetingID") == meeting.id)
            .filter(Column("kind") == ProcessingJobKind.audioImport.rawValue)
            .limit(2)
            .fetchAll(db)
        let input = try AudioImportInputRecord.fetchOne(db, key: meeting.id)
        guard let input else {
            // A missing authority row must not turn an import into an
            // ordinary recording, even if the job disappeared with it.
            return (importJobs.isEmpty && !parts.contains(where: { $0.lowercased() == "imports" }))
                ? meeting
                : nil
        }
        guard importJobs.count == 1, let job = importJobs.first,
              job.id == input.jobID, job.meetingID == input.meetingID,
              job.inputFingerprint == input.inputFingerprint,
              let request = try? input.decoded(),
              request.copyDirectory == relativeAudioDirectory,
              request.copiedAudioDirectory == relativeAudioDirectory,
              request.sourceBookmark == nil, request.copiedAudioDigest != nil,
              meeting.transcriptRevision > 0,
              let validated = try? job.job,
              validated.state == .succeeded
        else { return nil }
        return meeting
    }

    static func audioCompressionDirectoryOwners(_ directory: String) -> QueryInterfaceRequest<MeetingRecord> {
        MeetingRecord.filter(Column("audioDirectory") == directory).limit(2)
    }

    private static func isValidAudioDirectoryPath(_ relativeAudioDirectory: String) -> Bool {
        let parts = relativeAudioDirectory.split(separator: "/", omittingEmptySubsequences: false)
        return parts.count >= 2
            && parts[0] == "Audio"
            && parts.allSatisfy { !$0.isEmpty && $0 != "." && $0 != ".." }
    }

    private static func singleLiveAudioDirectoryOwner(
        _ relativeAudioDirectory: String,
        in db: Database
    ) throws -> MeetingRecord? {
        // The path has no uniqueness constraint. Even UUID-shaped paths
        // must reject a second owner instead of trusting their first ID.
        let matches = try audioCompressionDirectoryOwners(relativeAudioDirectory).fetchAll(db)
        guard matches.count == 1, let meeting = matches.first, meeting.deletedAt == nil,
              (try? meeting.meeting) != nil else { return nil }
        return meeting
    }

    private static func upsertCompressedAsset(
        _ asset: CompressedAudioAssetMetadata,
        meetingID: MeetingID,
        existingAssets: [AudioAssetRecord],
        at timestamp: Date,
        in db: Database
    ) throws {
        let captureSource = existingAssets.last {
            $0.channel == asset.channel.rawValue
                && $0.role == AudioAssetRole.capture.rawValue
                && $0.deletedAt == nil
                && $0.supersededAt == nil
        }
        let sourceID = captureSource?.id
        let inheritedHealth = captureSource?.healthStatus ?? AudioAssetHealthStatus.healthy.rawValue

        if var existing = try AudioAssetRecord
            .filter(Column("relativePath") == asset.relativePath)
            .fetchOne(db) {
            guard existing.meetingID == meetingID.rawValue.uuidString,
                  existing.role == AudioAssetRole.compressed.rawValue
            else {
                throw StorageError.invalidAudioAsset(
                    "compressed path \(asset.relativePath) collides with another asset")
            }
            let sameContent: Bool = existing.sha256 == asset.sha256
                && existing.byteCount == asset.byteCount
            let sameFormat: Bool = existing.durationSeconds == asset.durationSeconds
                && existing.sampleRate == asset.sampleRate
                && existing.channelCount == asset.channelCount
            let sameLineage: Bool = existing.healthStatus == inheritedHealth
                && existing.sourceAssetID == sourceID
            let isLive: Bool = existing.supersededAt == nil && existing.deletedAt == nil
            guard !(sameContent && sameFormat && sameLineage && isLive) else { return }
            existing.container = "m4a"
            existing.codec = "aac"
            existing.sampleRate = asset.sampleRate
            existing.channelCount = asset.channelCount
            existing.durationSeconds = asset.durationSeconds
            existing.byteCount = asset.byteCount
            existing.sha256 = asset.sha256
            existing.healthStatus = inheritedHealth
            existing.sourceAssetID = sourceID
            existing.supersededAt = nil
            existing.deletedAt = nil
            existing.updatedAt = timestamp
            try existing.update(db)
            return
        }

        let record = AudioAssetRecord(AudioAsset(
            meetingID: meetingID,
            channel: asset.channel,
            role: .compressed,
            relativePath: asset.relativePath,
            container: "m4a",
            codec: "aac",
            sampleRate: asset.sampleRate,
            channelCount: asset.channelCount,
            durationSeconds: asset.durationSeconds,
            byteCount: asset.byteCount,
            sha256: asset.sha256,
            healthStatus: AudioAssetHealthStatus(rawValue: inheritedHealth) ?? .healthy,
            sourceAssetID: sourceID.flatMap(UUID.init(uuidString:)).map(AudioAssetID.init(rawValue:)),
            createdAt: timestamp,
            updatedAt: timestamp))
        try record.insert(db)
    }
}
