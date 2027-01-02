import CloudKit
import Foundation
import PortavozCore
#if os(macOS)
import Security
#endif

public struct CloudKitMeetingSyncSignedCapabilities: Equatable, Sendable {
    public let containerIdentifiers: [String]
    public let services: [String]
    public let containerEnvironment: String?
    public let pushEnvironment: String?
    public let hasEmbeddedProvisioningProfile: Bool

    public init(
        containerIdentifiers: [String],
        services: [String],
        containerEnvironment: String?,
        pushEnvironment: String?,
        hasEmbeddedProvisioningProfile: Bool
    ) {
        self.containerIdentifiers = containerIdentifiers
        self.services = services
        self.containerEnvironment = containerEnvironment
        self.pushEnvironment = pushEnvironment
        self.hasEmbeddedProvisioningProfile = hasEmbeddedProvisioningProfile
    }
}

public enum CloudKitMeetingSyncCapabilityIssue: String, Equatable, Sendable {
    case missingContainer
    case missingCloudKitService
    case missingContainerEnvironment
    case missingPushEnvironment
    case environmentMismatch
    case missingProvisioningProfile
}

public struct CloudKitMeetingSyncCapabilityReport: Equatable, Sendable {
    public let issues: [CloudKitMeetingSyncCapabilityIssue]

    public init(issues: [CloudKitMeetingSyncCapabilityIssue]) {
        self.issues = issues
    }

    public var isAvailable: Bool { issues.isEmpty }
}

/// Reads only the current code signature and app bundle. It never creates a
/// CKContainer, checks an account, or performs network work.
public enum CloudKitMeetingSyncCapabilityProbe {
    public static let containerIdentifier = "iCloud.app.portavoz.mac"

    public static func evaluate(
        _ capabilities: CloudKitMeetingSyncSignedCapabilities
    ) -> CloudKitMeetingSyncCapabilityReport {
        var issues: [CloudKitMeetingSyncCapabilityIssue] = []
        if !capabilities.containerIdentifiers.contains(containerIdentifier) {
            issues.append(.missingContainer)
        }
        if !capabilities.services.contains("CloudKit") {
            issues.append(.missingCloudKitService)
        }
        if !["Development", "Production"].contains(capabilities.containerEnvironment) {
            issues.append(.missingContainerEnvironment)
        }
        if !["development", "production"].contains(capabilities.pushEnvironment) {
            issues.append(.missingPushEnvironment)
        }
        if let containerEnvironment = capabilities.containerEnvironment,
           let pushEnvironment = capabilities.pushEnvironment,
           ["Development", "Production"].contains(containerEnvironment),
           ["development", "production"].contains(pushEnvironment),
           containerEnvironment.lowercased() != pushEnvironment {
            issues.append(.environmentMismatch)
        }
        if !capabilities.hasEmbeddedProvisioningProfile {
            issues.append(.missingProvisioningProfile)
        }
        return CloudKitMeetingSyncCapabilityReport(issues: issues)
    }

    public static func current(
        bundle: Bundle = .main
    ) -> CloudKitMeetingSyncCapabilityReport {
        evaluate(readSignedCapabilities(bundle: bundle))
    }
}

/// The sole production CKContainer owner. Construction is inert; the first
/// container is created only after the lifecycle proves prior account-scoped
/// consent or receives an explicit Enable action.
public actor CloudKitMeetingSyncPlatform: CloudMeetingSyncPlatform {
    private var container: CKContainer?

    public init() {}

    public func accountIdentity() async throws -> CloudMeetingSyncAccountIdentity {
        let container = try availableContainer()
        let status: CKAccountStatus
        do {
            status = try await container.accountStatus()
        } catch {
            throw CloudMeetingSyncPlatformError.accountCheckFailed
        }

        switch status {
        case .available:
            do {
                let currentUser = try await container.userRecordID()
                return CloudMeetingSyncAccountIdentity(
                    status: .available,
                    fingerprint: CloudMeetingSyncStateStore.accountFingerprint(
                        forCloudRecordName: currentUser.recordName))
            } catch {
                throw CloudMeetingSyncPlatformError.accountIdentityUnavailable
            }
        case .noAccount:
            return CloudMeetingSyncAccountIdentity(status: .signedOut, fingerprint: nil)
        case .restricted:
            return CloudMeetingSyncAccountIdentity(status: .restricted, fingerprint: nil)
        case .couldNotDetermine, .temporarilyUnavailable:
            return CloudMeetingSyncAccountIdentity(
                status: .temporarilyUnavailable,
                fingerprint: nil)
        @unknown default:
            return CloudMeetingSyncAccountIdentity(status: .unknown, fingerprint: nil)
        }
    }

    public func makeDriver(
        delegate: CloudMeetingSyncEngineDelegate
    ) async throws -> any CloudMeetingSyncEngineDriving {
        let container = try availableContainer()
        do {
            let engine = try await CloudMeetingSyncRuntime.make(
                database: container.privateCloudDatabase,
                delegate: delegate)
            return CloudKitMeetingSyncDriver(engine: engine, delegate: delegate)
        } catch {
            throw CloudMeetingSyncPlatformError.transportCreationFailed
        }
    }
}

/// A bounded manual cycle for the automaticallySync=false engine. Fetching
/// first reports a deleted or purged zone before sending could recreate it and
/// upload into it; the last send publishes what replay or conflict resolution
/// produced.
public actor CloudKitMeetingSyncDriver: CloudMeetingSyncEngineDriving {
    struct Steps: Sendable {
        var fetch: @Sendable () async throws -> Void
        var prepare: @Sendable () async throws -> Int
        var send: @Sendable () async throws -> Void
        var canSend: @Sendable () async -> Bool
    }

    private let engine: CKSyncEngine
    private let delegate: CloudMeetingSyncEngineDelegate

    public init(
        engine: CKSyncEngine,
        delegate: CloudMeetingSyncEngineDelegate
    ) {
        self.engine = engine
        self.delegate = delegate
    }

    public func synchronize() async throws {
        do {
            try await Self.runCycle(Steps(
                fetch: { [engine] in try await engine.fetchChanges() },
                prepare: { [engine, delegate] in try await delegate.preparePendingChanges(in: engine) },
                send: { [engine] in try await engine.sendChanges() },
                canSend: { [delegate] in await delegate.canSend() }))
        } catch is CancellationError {
            throw CancellationError()
        } catch {
            throw CloudMeetingSyncPlatformError.synchronizationFailed
        }
    }

    static func runCycle(_ steps: Steps) async throws {
        try await steps.fetch()
        guard await steps.canSend() else { return }
        _ = try await steps.prepare()
        try await steps.send()
        guard await steps.canSend(), try await steps.prepare() > 0 else { return }
        try await steps.send()
    }

    public func recoverAllRecords(
        expectedAccountFingerprint: String
    ) async throws -> CloudMeetingRecoveryFetchOutcome {
        var token: CKServerChangeToken?
        var moreComing = true
        while moreComing {
            try Task.checkCancellation()
            guard await delegate.canContinueRecovery(for: expectedAccountFingerprint) else {
                return .paused
            }
            guard let page = try await fetchZoneChangePage(since: token) else {
                return .completed
            }
            try Task.checkCancellation()
            let deleted = page.deletions.map { ($0.recordID, Result<CKRecord, Error>.failure(CKError(.unknownItem))) }
            for (recordID, result) in page.modifications.mapValues({ $0.map(\.record) }) + deleted {
                guard await delegate.handleRecovered(
                    result,
                    for: recordID,
                    account: expectedAccountFingerprint)
                else { return .paused }
            }
            token = page.changeToken
            moreComing = page.moreComing
        }
        return .completed
    }

    private struct ZoneChangePage {
        let modifications: [CKRecord.ID: Result<CKDatabase.RecordZoneChange.Modification, Error>]
        let deletions: [CKDatabase.RecordZoneChange.Deletion]
        let changeToken: CKServerChangeToken
        let moreComing: Bool
    }

    private func fetchZoneChangePage(
        since token: CKServerChangeToken?
    ) async throws -> ZoneChangePage? {
        do {
            let result = try await engine.database.recordZoneChanges(
                inZoneWith: CloudMeetingRecordCodec.zoneID,
                since: token)
            return ZoneChangePage(
                modifications: result.modificationResultsByID,
                deletions: result.deletions,
                changeToken: result.changeToken,
                moreComing: result.moreComing)
        } catch let error as CKError where error.code == .zoneNotFound {
            return nil
        } catch is CancellationError {
            throw CancellationError()
        } catch {
            throw CloudMeetingSyncPlatformError.synchronizationFailed
        }
    }

    public func recoverRecords(
        for meetingIDs: [MeetingID],
        expectedAccountFingerprint: String
    ) async throws {
        do {
            let results = try await engine.database.records(
                for: meetingIDs.map(CloudMeetingRecordCodec.recordID(for:)))
            for (recordID, result) in results {
                guard await delegate.handleRecovered(
                    result,
                    for: recordID,
                    account: expectedAccountFingerprint)
                else { return }
            }
        } catch is CancellationError {
            throw CancellationError()
        } catch {
            throw CloudMeetingSyncPlatformError.synchronizationFailed
        }
    }

    public func cancel() async {
        await engine.cancelOperations()
    }
}

private extension CloudKitMeetingSyncPlatform {
    func availableContainer() throws -> CKContainer {
        let report = CloudKitMeetingSyncCapabilityProbe.current()
        guard report.isAvailable else {
            throw CloudMeetingSyncPlatformError.capabilityUnavailable
        }
        if let container { return container }
        let created = CKContainer(
            identifier: CloudKitMeetingSyncCapabilityProbe.containerIdentifier)
        container = created
        return created
    }
}

private extension CloudKitMeetingSyncCapabilityProbe {
#if os(macOS)
    static func readSignedCapabilities(
        bundle: Bundle
    ) -> CloudKitMeetingSyncSignedCapabilities {
        let task = SecTaskCreateFromSelf(nil)
        let containers = entitlement(
            "com.apple.developer.icloud-container-identifiers",
            task: task) as? [String] ?? []
        let services = entitlement(
            "com.apple.developer.icloud-services",
            task: task) as? [String] ?? []
        let containerEnvironment = entitlement(
            "com.apple.developer.icloud-container-environment",
            task: task) as? String
        let pushEnvironment = entitlement(
            "com.apple.developer.aps-environment",
            task: task) as? String
        let profile = bundle.bundleURL
            .appendingPathComponent("Contents/embedded.provisionprofile")
        return CloudKitMeetingSyncSignedCapabilities(
            containerIdentifiers: containers,
            services: services,
            containerEnvironment: containerEnvironment,
            pushEnvironment: pushEnvironment,
            hasEmbeddedProvisioningProfile: FileManager.default.fileExists(
                atPath: profile.path))
    }

    static func entitlement(_ key: String, task: SecTask?) -> Any? {
        guard let task,
              let value = SecTaskCopyValueForEntitlement(
                task,
                key as CFString,
                nil)
        else { return nil }
        return value
    }
#else
    static func readSignedCapabilities(
        bundle: Bundle
    ) -> CloudKitMeetingSyncSignedCapabilities {
        _ = bundle
        return CloudKitMeetingSyncSignedCapabilities(
            containerIdentifiers: [],
            services: [],
            containerEnvironment: nil,
            pushEnvironment: nil,
            hasEmbeddedProvisioningProfile: false)
    }
#endif
}
