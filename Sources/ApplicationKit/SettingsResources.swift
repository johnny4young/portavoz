import Foundation

public struct AudioInputOption: Identifiable, Equatable, Sendable {
    public let uid: String
    public let name: String

    public var id: String { uid }

    public init(uid: String, name: String) {
        self.uid = uid
        self.name = name
    }
}

public protocol AudioInputListing: Sendable {
    func audioInputOptions() async throws -> [AudioInputOption]
}

public struct LoadAudioInputOptions: ApplicationUseCase {
    private let inputs: any AudioInputListing

    public init(inputs: any AudioInputListing) {
        self.inputs = inputs
    }

    public func execute(_ request: Void) async throws -> [AudioInputOption] {
        try await inputs.audioInputOptions()
    }
}

public struct RecordingStorageLocation: Equatable, Sendable {
    public let currentRoot: URL
    public let defaultRoot: URL
    public let isCustom: Bool
    public let unavailableCustomRootPath: String?

    public init(
        currentRoot: URL,
        defaultRoot: URL,
        isCustom: Bool,
        unavailableCustomRootPath: String? = nil
    ) {
        self.currentRoot = currentRoot
        self.defaultRoot = defaultRoot
        self.isCustom = isCustom
        self.unavailableCustomRootPath = unavailableCustomRootPath
    }
}

public struct RecordingStorageProgress: Equatable, Sendable {
    public let completed: Int
    public let total: Int

    public init(completed: Int, total: Int) {
        self.completed = max(0, completed)
        self.total = max(0, total)
    }
}

public typealias RecordingStorageProgressHandler =
    @Sendable (RecordingStorageProgress) async -> Void

public protocol RecordingStorageManaging: Sendable {
    func recordingStorageLocation() async -> RecordingStorageLocation
    func migrateRecordingStorage(
        to destination: URL?,
        progress: @escaping RecordingStorageProgressHandler
    ) async throws -> Int
    /// Returns to the default root without moving audio, only while the custom root is unavailable.
    func forgetUnavailableRecordingRoot() async throws
}

public enum ManageRecordingStorageAction: Sendable {
    case inspect
    /// `nil` restores the default root.
    case move(to: URL?)
    /// Drops a disconnected custom root; a reachable one is kept.
    case forgetUnavailableRoot
}

public struct ManageRecordingStorageRequest: Sendable {
    public let action: ManageRecordingStorageAction
    public let progress: RecordingStorageProgressHandler

    public init(
        action: ManageRecordingStorageAction,
        progress: @escaping RecordingStorageProgressHandler = { _ in }
    ) {
        self.action = action
        self.progress = progress
    }
}

public enum ManageRecordingStorageResult: Equatable, Sendable {
    case location(RecordingStorageLocation)
    case moved(location: RecordingStorageLocation, recordingCount: Int)
}

/// Whether capture or post-capture work still owns files under the recordings
/// root. Migration must not run while it does.
public protocol RecordingStorageActivity: Sendable {
    func recordingStorageIsBusy() async -> Bool
}

public enum ManageRecordingStorageError: Error, Equatable, LocalizedError, Sendable {
    /// A meeting is recording or still being processed, so its audio files are
    /// open. Moving them now would unlink the directory underneath the writers.
    case recordingInProgress

    /// Another storage operation (such as batch audio compression) is running.
    case storageBusy

    /// The configured custom recordings folder is disconnected or missing.
    case customRootUnavailable(path: String)

    /// The migration failed *and* could not put back everything it had moved.
    /// Carried as its own case because every other failure is a true no-op —
    /// telling the user "nothing was lost" here would be false, and the folder
    /// and count are the only two facts that let them recover.
    case recordingsStranded(count: Int, path: String)

    public var errorDescription: String? {
        switch self {
        case .recordingInProgress:
            "Finish the current recording before moving the recordings folder."
        case .storageBusy:
            "Wait for the current recording storage operation to finish before moving the recordings folder."
        case .customRootUnavailable(let path):
            "Reconnect your custom recordings folder (\(path)) before moving recordings to a new folder."
        case .recordingsStranded(let count, let path):
            """
            \(count) recording(s) were moved to \(path) and could not be put \
            back. They are safe there: move them into the Audio folder of your \
            recordings location, or point Portavoz at that folder.
            """
        }
    }
}

/// Coordinates the durable recording-root change while keeping filesystem
/// and marker-file behavior in an injected outer adapter.
///
/// Migration copies and then **deletes** each meeting directory when the
/// destination is on another volume, so a live capture's directory would be
/// unlinked while its writers still hold it open — every sample after the copy
/// point lands in an unlinked inode and Stop reports the truncated copy as
/// preserved audio. Recording safety outranks the setting, so this fails
/// closed instead.
public struct ManageRecordingStorage: ApplicationUseCase {
    private let storage: any RecordingStorageManaging
    private let activity: (any RecordingStorageActivity)?
    private let storageMutex: RecordingStorageOperationMutex

    public init(
        storage: any RecordingStorageManaging,
        activity: (any RecordingStorageActivity)? = nil,
        storageMutex: RecordingStorageOperationMutex
    ) {
        self.storage = storage
        self.activity = activity
        self.storageMutex = storageMutex
    }

    public func execute(
        _ request: ManageRecordingStorageRequest
    ) async throws -> ManageRecordingStorageResult {
        switch request.action {
        case .inspect:
            return .location(await storage.recordingStorageLocation())
        case .move(let destination):
            let progress = request.progress
            return try await changeRoot { try await $0.migrateRecordingStorage(to: destination, progress: progress) }
        case .forgetUnavailableRoot:
            return try await changeRoot {
                try await $0.forgetUnavailableRecordingRoot()
                return 0
            }
        }
    }

    private func changeRoot(
        _ change: (any RecordingStorageManaging) async throws -> Int
    ) async throws -> ManageRecordingStorageResult {
        if await activity?.recordingStorageIsBusy() == true {
            throw ManageRecordingStorageError.recordingInProgress
        }
        guard await storageMutex.acquirePreemptingMaintenance(.folderMigration) else {
            throw ManageRecordingStorageError.storageBusy
        }
        defer { storageMutex.release(.folderMigration) }
        let count = try await change(storage)
        return .moved(
            location: await storage.recordingStorageLocation(),
            recordingCount: count)
    }
}

/// Retention window chosen when the user explicitly remembers another
/// participant's voiceprint.
public enum VoiceConsentRetention: String, CaseIterable, Sendable {
    case sixMonths
    case twelveMonths
    case noExpiry

    public func expiryDate(from date: Date = Date(), calendar: Calendar = .current) -> Date? {
        switch self {
        case .sixMonths:
            calendar.date(byAdding: .month, value: 6, to: date)
        case .twelveMonths:
            calendar.date(byAdding: .month, value: 12, to: date)
        case .noExpiry:
            nil
        }
    }
}

/// Safe projection for Settings. Voice embeddings never enter presentation.
public struct RememberedVoiceSummary: Identifiable, Equatable, Sendable {
    public let id: UUID
    public let name: String
    public let createdAt: Date
    public let consentedAt: Date?
    public let consentNote: String?
    public let expiresAt: Date?

    public init(
        id: UUID,
        name: String,
        createdAt: Date,
        consentedAt: Date? = nil,
        consentNote: String? = nil,
        expiresAt: Date? = nil
    ) {
        self.id = id
        self.name = name
        self.createdAt = createdAt
        self.consentedAt = consentedAt
        self.consentNote = consentNote
        self.expiresAt = expiresAt
    }

    public var hasRecordedConsent: Bool {
        consentedAt != nil
    }

    public func isExpiringSoon(
        at now: Date = Date(),
        within window: TimeInterval = 30 * 24 * 60 * 60
    ) -> Bool {
        guard let expiresAt, expiresAt > now else { return false }
        return expiresAt.timeIntervalSince(now) <= window
    }
}

public protocol RememberedVoiceCatalogManaging: Sendable {
    func rememberedVoiceSummaries() async throws -> [RememberedVoiceSummary]
    func removeRememberedVoice(id: UUID) async throws
    func removeAllRememberedVoices() async throws
    /// False when the voice expired or was forgotten in the meantime.
    func confirmRememberedVoiceConsent(id: UUID, consent: VoiceConsent) async throws -> Bool
}

public enum ManageRememberedVoicesRequest: Sendable {
    case list
    case remove(UUID)
    case removeAll
    case confirmConsent(UUID, VoiceConsent)
}

public enum ManageRememberedVoicesResult: Equatable, Sendable {
    case voices([RememberedVoiceSummary])
    case removed
    case updated
    case missing
}

/// Keeps encrypted gallery reads and destructive writes behind one explicit
/// Settings workflow. A failed deletion remains a failure to presentation.
public struct ManageRememberedVoices: ApplicationUseCase {
    private let catalog: any RememberedVoiceCatalogManaging

    public init(catalog: any RememberedVoiceCatalogManaging) {
        self.catalog = catalog
    }

    public func execute(
        _ request: ManageRememberedVoicesRequest
    ) async throws -> ManageRememberedVoicesResult {
        switch request {
        case .list:
            return .voices(try await catalog.rememberedVoiceSummaries())
        case .remove(let id):
            try await catalog.removeRememberedVoice(id: id)
            return .removed
        case .removeAll:
            try await catalog.removeAllRememberedVoices()
            return .removed
        case .confirmConsent(let id, let consent):
            return try await catalog.confirmRememberedVoiceConsent(id: id, consent: consent)
                ? .updated : .missing
        }
    }
}
