import Foundation
import PortavozCore

public enum CloudMeetingTransportError: Error, Equatable, Sendable {
    case invalidState(String)
    case consentRequired
    case accountUnavailable
    case staleGeneration
    case generationCollision
    case payloadMissing
    case payloadCorrupted
}

public enum CloudSyncAccountStatus: String, Codable, Equatable, Sendable {
    case unknown
    case available
    case signedOut
    case restricted
    case temporarilyUnavailable
}

public enum CloudSyncAttemptPhase: String, Codable, Equatable, Sendable {
    case ready
    case retryWaiting
    case blocked
}

public enum CloudSyncFailureCategory: String, Codable, Equatable, Sendable {
    case transient
    case serverConflict
    case terminal
}

public enum CloudSyncInitialSeedState: Equatable, Sendable {
    case blocked
    case notRequested
    case requested
    case complete
}

public enum CloudSyncReplayDecision: Equatable, Sendable {
    case apply
    case ignoreOwnDevice
    case ignoreDuplicate
    case ignoreStale
}

public struct CloudSyncFailureResolution: Equatable, Sendable {
    public let category: CloudSyncFailureCategory
    public let shouldRetry: Bool

    public init(category: CloudSyncFailureCategory, shouldRetry: Bool) {
        self.category = category
        self.shouldRetry = shouldRetry
    }
}

public struct CloudSyncAttempt: Codable, Equatable, Sendable {
    public let meetingID: MeetingID
    public let sourceDeviceID: UUID
    public let generation: Int
    public let changedAt: Date
    public let payloadFileName: String
    public let payloadSHA256: String
    public let payloadByteCount: Int
    public var phase: CloudSyncAttemptPhase
    public var attemptCount: Int
    public var nextRetryAt: Date?
    public var lastFailure: CloudSyncFailureCategory?
}

public struct CloudSyncReplayCursor: Codable, Equatable, Sendable {
    public let meetingID: MeetingID
    public let sourceDeviceID: UUID
    public let generation: Int
    public let payloadSHA256: String
}

public struct CloudSyncRecordMetadata: Codable, Equatable, Sendable {
    public let meetingID: MeetingID
    public let systemFields: Data
}

public enum CloudSyncUndecodableReason: String, Codable, Equatable, Sendable {
    case unsupportedVersion = "unsupported-version"
    case other
}

public struct CloudSyncUndecodableRecord: Codable, Equatable, Sendable {
    public let meetingID: MeetingID
    public var reason: CloudSyncUndecodableReason
    public var remoteFormatVersion: Int?
    public var observedAppVersion: String
    public var observedCodecVersion: Int
    public var retryCount: Int
    public var nextRetryAt: Date?

    public init(
        meetingID: MeetingID,
        reason: CloudSyncUndecodableReason,
        remoteFormatVersion: Int? = nil,
        observedAppVersion: String,
        observedCodecVersion: Int,
        retryCount: Int = 0,
        nextRetryAt: Date? = nil
    ) {
        self.meetingID = meetingID
        self.reason = reason
        self.remoteFormatVersion = remoteFormatVersion
        self.observedAppVersion = observedAppVersion
        self.observedCodecVersion = observedCodecVersion
        self.retryCount = retryCount
        self.nextRetryAt = nextRetryAt
    }
}

public enum CloudMeetingRecoveryFetchOutcome: Equatable, Sendable {
    case completed
    case paused
}

/// A fetched live envelope that StorageKit deliberately deferred behind an
/// unsent local generation. The protected payload survives CKSyncEngine's
/// fetch checkpoint and is discarded only when a later local save supersedes
/// it or account-scoped state is reset.
public struct CloudSyncDeferredReplay: Codable, Equatable, Sendable {
    public let meetingID: MeetingID
    public let sourceDeviceID: UUID
    public let generation: Int
    public let changedAt: Date
    public let payloadFileName: String
    public let payloadSHA256: String
    public let payloadByteCount: Int
    /// A correction conflict cannot safely publish either replica. Keeping
    /// this bit beside the protected remote payload makes the send fence
    /// survive relaunch without teaching the transport about correction data.
    public let blocksOutgoing: Bool
    public let encryption: MeetingSyncRecordEncryption

    public init(
        meetingID: MeetingID,
        sourceDeviceID: UUID,
        generation: Int,
        changedAt: Date,
        payloadFileName: String,
        payloadSHA256: String,
        payloadByteCount: Int,
        blocksOutgoing: Bool = false,
        encryption: MeetingSyncRecordEncryption = .unknown
    ) {
        self.meetingID = meetingID
        self.sourceDeviceID = sourceDeviceID
        self.generation = generation
        self.changedAt = changedAt
        self.payloadFileName = payloadFileName
        self.payloadSHA256 = payloadSHA256
        self.payloadByteCount = payloadByteCount
        self.blocksOutgoing = blocksOutgoing
        self.encryption = encryption
    }

    private enum CodingKeys: String, CodingKey {
        case meetingID
        case sourceDeviceID
        case generation
        case changedAt
        case payloadFileName
        case payloadSHA256
        case payloadByteCount
        case blocksOutgoing
        case encryption
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        meetingID = try container.decode(MeetingID.self, forKey: .meetingID)
        sourceDeviceID = try container.decode(UUID.self, forKey: .sourceDeviceID)
        generation = try container.decode(Int.self, forKey: .generation)
        changedAt = try container.decode(Date.self, forKey: .changedAt)
        payloadFileName = try container.decode(String.self, forKey: .payloadFileName)
        payloadSHA256 = try container.decode(String.self, forKey: .payloadSHA256)
        payloadByteCount = try container.decode(Int.self, forKey: .payloadByteCount)
        blocksOutgoing = try container.decodeIfPresent(
            Bool.self,
            forKey: .blocksOutgoing) ?? false
        encryption = try container.decodeIfPresent(
            MeetingSyncRecordEncryption.self,
            forKey: .encryption) ?? .unknown
    }
}

public struct CloudMeetingSyncSnapshot: Codable, Equatable, Sendable {
    public static let currentFormatVersion = 1

    public var formatVersion = Self.currentFormatVersion
    public var accountStatus: CloudSyncAccountStatus = .unknown
    public var currentAccountFingerprint: String?
    public var accountScopeFingerprint: String?
    public var consentedAccountFingerprint: String?
    public var consentGrantedAt: Date?
    public var initialSeedRequestedAt: Date?
    public var initialSeedPreparedAt: Date?
    public var initialSeedCompletedAt: Date?
    public var initialSeedAccountFingerprint: String?
    public var initialSeedCursorMeetingID: MeetingID?
    public var engineStateData: Data?
    public var attempts: [CloudSyncAttempt] = []
    public var deferredReplays: [CloudSyncDeferredReplay] = []
    public var replayCursors: [CloudSyncReplayCursor] = []
    public var activeRecords: [CloudSyncReplayCursor] = []
    public var recordMetadata: [CloudSyncRecordMetadata] = []
    public var undecodableRecords: [CloudSyncUndecodableRecord] = []
    public var fullFetchCompletedVersion: Int?
    public var pendingLegacyAssetRewriteIDs: [MeetingID] = []

    public init() {}

    private enum CodingKeys: String, CodingKey {
        case formatVersion
        case accountStatus
        case currentAccountFingerprint
        case accountScopeFingerprint
        case consentedAccountFingerprint
        case consentGrantedAt
        case initialSeedRequestedAt
        case initialSeedPreparedAt
        case initialSeedCompletedAt
        case initialSeedAccountFingerprint
        case initialSeedCursorMeetingID
        case engineStateData
        case attempts
        case deferredReplays
        case replayCursors
        case activeRecords
        case recordMetadata
        case undecodableRecords
        case fullFetchCompletedVersion
        case pendingLegacyAssetRewriteIDs
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        formatVersion = try container.decodeIfPresent(Int.self, forKey: .formatVersion)
            ?? Self.currentFormatVersion
        accountStatus = try container.decodeIfPresent(CloudSyncAccountStatus.self, forKey: .accountStatus)
            ?? .unknown
        currentAccountFingerprint = try container.decodeIfPresent(String.self, forKey: .currentAccountFingerprint)
        accountScopeFingerprint = try container.decodeIfPresent(String.self, forKey: .accountScopeFingerprint)
        consentedAccountFingerprint = try container.decodeIfPresent(String.self, forKey: .consentedAccountFingerprint)
        consentGrantedAt = try container.decodeIfPresent(Date.self, forKey: .consentGrantedAt)
        initialSeedRequestedAt = try container.decodeIfPresent(Date.self, forKey: .initialSeedRequestedAt)
        initialSeedPreparedAt = try container.decodeIfPresent(Date.self, forKey: .initialSeedPreparedAt)
        initialSeedCompletedAt = try container.decodeIfPresent(Date.self, forKey: .initialSeedCompletedAt)
        initialSeedAccountFingerprint = try container.decodeIfPresent(
            String.self,
            forKey: .initialSeedAccountFingerprint)
        initialSeedCursorMeetingID = try container.decodeIfPresent(
            MeetingID.self,
            forKey: .initialSeedCursorMeetingID)
        engineStateData = try container.decodeIfPresent(Data.self, forKey: .engineStateData)
        attempts = try container.decodeIfPresent([CloudSyncAttempt].self, forKey: .attempts) ?? []
        deferredReplays = try container.decodeIfPresent(
            [CloudSyncDeferredReplay].self,
            forKey: .deferredReplays) ?? []
        replayCursors = try container.decodeIfPresent(
            [CloudSyncReplayCursor].self,
            forKey: .replayCursors) ?? []
        activeRecords = try container.decodeIfPresent(
            [CloudSyncReplayCursor].self,
            forKey: .activeRecords) ?? []
        recordMetadata = try container.decodeIfPresent(
            [CloudSyncRecordMetadata].self,
            forKey: .recordMetadata) ?? []
        undecodableRecords = try container.decodeIfPresent(
            [CloudSyncUndecodableRecord].self,
            forKey: .undecodableRecords) ?? []
        fullFetchCompletedVersion = try container.decodeIfPresent(
            Int.self,
            forKey: .fullFetchCompletedVersion)
        pendingLegacyAssetRewriteIDs = try container.decodeIfPresent(
            [MeetingID].self,
            forKey: .pendingLegacyAssetRewriteIDs) ?? []
    }

    /// With consent any meeting may leave at any moment. Without it, these were
    /// queued, sent or received, whether or not the reply arrived.
    public var exposure: MeetingSyncExposure {
        guard consentedAccountFingerprint == nil else { return .everyMeeting }
        return .meetings(Set(
            attempts.map(\.meetingID)
                + recordMetadata.map(\.meetingID)
                + deferredReplays.map(\.meetingID)
                + replayCursors.map(\.meetingID)
                + activeRecords.map(\.meetingID)
                + undecodableRecords.map(\.meetingID)
                + pendingLegacyAssetRewriteIDs))
    }

    public var isTransportReady: Bool {
        accountStatus == .available
            && currentAccountFingerprint != nil
            && currentAccountFingerprint == consentedAccountFingerprint
    }

    public var initialSeedState: CloudSyncInitialSeedState {
        guard isTransportReady else { return .blocked }
        guard initialSeedAccountFingerprint == currentAccountFingerprint else {
            return .notRequested
        }
        if initialSeedCompletedAt != nil {
            return .complete
        }
        return initialSeedRequestedAt == nil ? .notRequested : .requested
    }
}

public enum CloudMeetingSyncPhase: String, Equatable, Sendable {
    case localOnly
    case pending
    case synchronized
    case paused
    case retrying
    case failed
}

public enum CloudMeetingSyncLifecycleFailure: String, Equatable, Sendable {
    case capabilityUnavailable
    case accountCheckFailed
    case accountIdentityUnavailable
    case transportCreationFailed
    case synchronizationFailed
    case journalUnavailable
    case transportStateUnavailable
}

public struct CloudMeetingSyncProgress: Equatable, Sendable {
    public let pendingLocalChanges: Int
    public let queuedTransfers: Int
    public let retryingTransfers: Int
    public let failedTransfers: Int
    public let conflictCount: Int
    public let unsupportedFormatCount: Int
    public let failedRecoveryCount: Int
    public let pendingLegacyAssetRewrites: Int

    public init(
        pendingLocalChanges: Int,
        queuedTransfers: Int,
        retryingTransfers: Int,
        failedTransfers: Int,
        conflictCount: Int = 0,
        unsupportedFormatCount: Int = 0,
        failedRecoveryCount: Int = 0,
        pendingLegacyAssetRewrites: Int = 0
    ) {
        self.pendingLocalChanges = pendingLocalChanges
        self.queuedTransfers = queuedTransfers
        self.retryingTransfers = retryingTransfers
        self.failedTransfers = failedTransfers
        self.conflictCount = conflictCount
        self.unsupportedFormatCount = unsupportedFormatCount
        self.failedRecoveryCount = failedRecoveryCount
        self.pendingLegacyAssetRewrites = pendingLegacyAssetRewrites
    }
}

public struct CloudMeetingSyncStatus: Equatable, Sendable {
    public let phase: CloudMeetingSyncPhase
    public let accountStatus: CloudSyncAccountStatus
    public let isEnabled: Bool
    public let initialSeedState: CloudSyncInitialSeedState
    public let progress: CloudMeetingSyncProgress
    public let nextRetryAt: Date?
    public let failure: CloudMeetingSyncLifecycleFailure?
    public let hasPendingRecovery: Bool
    public let canContinueRecovery: Bool

    public init(
        phase: CloudMeetingSyncPhase,
        accountStatus: CloudSyncAccountStatus,
        isEnabled: Bool,
        initialSeedState: CloudSyncInitialSeedState,
        progress: CloudMeetingSyncProgress,
        nextRetryAt: Date?,
        failure: CloudMeetingSyncLifecycleFailure?,
        hasPendingRecovery: Bool = false,
        canContinueRecovery: Bool = false
    ) {
        self.phase = phase
        self.accountStatus = accountStatus
        self.isEnabled = isEnabled
        self.initialSeedState = initialSeedState
        self.progress = progress
        self.nextRetryAt = nextRetryAt
        self.failure = failure
        self.hasPendingRecovery = hasPendingRecovery
        self.canContinueRecovery = canContinueRecovery
    }

    /// A transcript-edit conflict or unsupported format clears only after an edit or update.
    public var canRetry: Bool {
        switch phase {
        case .retrying:
            true
        case .failed:
            failure != nil
                || progress.failedTransfers > 0
                || progress.retryingTransfers > 0
                || progress.failedRecoveryCount > 0
        case .localOnly, .pending, .synchronized, .paused:
            false
        }
    }
}

public struct CloudSyncRetryPolicy: Equatable, Sendable {
    public let baseDelay: TimeInterval
    public let maximumDelay: TimeInterval

    public init(baseDelay: TimeInterval = 5, maximumDelay: TimeInterval = 21_600) {
        precondition(baseDelay > 0 && maximumDelay >= baseDelay)
        self.baseDelay = baseDelay
        self.maximumDelay = maximumDelay
    }

    public func delay(afterAttempt attempt: Int, serverRetryAfter: TimeInterval?) -> TimeInterval {
        let exponent = max(0, min(attempt - 1, 20))
        let exponential = baseDelay * pow(2, Double(exponent))
        return min(max(exponential, serverRetryAfter ?? 0), maximumDelay)
    }
}
