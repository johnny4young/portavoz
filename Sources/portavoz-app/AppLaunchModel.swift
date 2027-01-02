import Foundation
import ModelStoreKit
import Observation
import StorageKit

struct AppDatabaseLaunchFailure: Equatable, Sendable {
    let evidence: MeetingStoreOpenFailureEvidence
    let occurredAt: Date
    let databaseFilePresent: Bool
    let databaseFileBytes: UInt64?

    // Recovery needs the authority, but neither the view nor the exported
    // diagnostic document receives its path.
    let databaseURL: URL
}

struct AppLaunchDiagnosticDocument: Codable, Equatable, Sendable {
    struct Application: Codable, Equatable, Sendable {
        let version: String
        let build: String
    }

    struct OperatingSystem: Codable, Equatable, Sendable {
        let major: Int
        let minor: Int
        let patch: Int
    }

    struct Database: Codable, Equatable, Sendable {
        let filePresent: Bool
        let fileBytes: UInt64?
    }

    let schemaVersion: Int
    let generatedAt: Date
    let application: Application
    let operatingSystem: OperatingSystem
    let failure: MeetingStoreOpenFailureEvidence
    let database: Database
}

@MainActor
@Observable
final class AppLaunchModel {
    enum Phase {
        case opening
        case ready(AppServices)
        case databaseUnavailable(AppDatabaseLaunchFailure)
    }

    enum ArtifactState: Equatable {
        case idle
        case working
        case succeeded
        case failed
    }

    typealias ServicesFactory = @MainActor () throws -> AppServices

    private(set) var phase: Phase = .opening
    private(set) var recoveryCopyState: ArtifactState = .idle
    private(set) var diagnosticsState: ArtifactState = .idle

    @ObservationIgnored private let arguments: [String]
    @ObservationIgnored private let environment: [String: String]
    @ObservationIgnored private let storagePolicy: AppStorageIsolationPolicy
    @ObservationIgnored private let databaseURL: URL
    @ObservationIgnored private let now: () -> Date
    @ObservationIgnored private let servicesFactory: ServicesFactory?
    @ObservationIgnored private var openGeneration: UInt64 = 0
    @ObservationIgnored private var activatedServices = false

    init(
        arguments: [String] = ProcessInfo.processInfo.arguments,
        environment: [String: String] = ProcessInfo.processInfo.environment,
        now: @escaping () -> Date = Date.init,
        servicesFactory: ServicesFactory? = nil
    ) {
        self.arguments = arguments
        self.environment = environment
        let preparedPolicy = AppServices.prepareStoragePolicy(
            arguments: arguments,
            environment: environment,
            override: nil,
            defaults: .standard)
        storagePolicy = preparedPolicy
        databaseURL = preparedPolicy.meetingStoreURL
        self.now = now
        self.servicesFactory = servicesFactory
        guard !ProductionSyncQualificationConfiguration.isRequested(
            arguments: arguments),
              !BenchMode.runsBeforeAppServices(arguments: arguments)
        else { return }
        if servicesFactory != nil {
            openServices()
        } else {
            openGeneration &+= 1
            let generation = openGeneration
            Task { @MainActor [weak self] in
                await self?.openDefaultServicesOffMainActor(generation: generation)
            }
        }
    }

    var services: AppServices? {
        guard case let .ready(services) = phase else { return nil }
        return services
    }

    var hasOperationInProgress: Bool {
        recoveryCopyState == .working || diagnosticsState == .working
    }

    func retry() async {
        guard !hasOperationInProgress else { return }
        phase = .opening
        PortavozAppEntityCatalogLaunch.markOpening()
        PortavozAppIntentBridge.markDatabaseAvailable()
        openGeneration &+= 1
        let generation = openGeneration
        await Task.yield()
        if servicesFactory != nil {
            openServices()
            activateReadyServicesIfNeeded()
        } else {
            await openDefaultServicesOffMainActor(generation: generation)
        }
    }

    func saveRecoveryCopy(to destinationRoot: URL) async {
        guard case let .databaseUnavailable(failure) = phase,
              !hasOperationInProgress else { return }
        recoveryCopyState = .working
        do {
            _ = try await MeetingStore.makeReadOnlyRecoveryCopy(
                of: failure.databaseURL,
                in: destinationRoot,
                at: now())
            recoveryCopyState = .succeeded
        } catch {
            recoveryCopyState = .failed
        }
    }

    func exportDiagnostics(to destinationURL: URL) async {
        guard case let .databaseUnavailable(failure) = phase,
              !hasOperationInProgress else { return }
        diagnosticsState = .working
        do {
            let data = try diagnosticData(for: failure, generatedAt: now())
            try await Self.writeDiagnosticData(data, to: destinationURL)
            diagnosticsState = .succeeded
        } catch {
            diagnosticsState = .failed
        }
    }

    func diagnosticData(
        for failure: AppDatabaseLaunchFailure,
        generatedAt: Date
    ) throws -> Data {
        let document = Self.diagnosticDocument(
            for: failure,
            generatedAt: generatedAt)
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        return try encoder.encode(document)
    }

    /// Starts every process owner exactly once and only after the authoritative
    /// database opened. Failed launch attempts therefore have no worker,
    /// scheduler, model, or sync side effects.
    func activateReadyServicesIfNeeded() {
        guard !activatedServices, let services else { return }
        activatedServices = true

        let runsIsolatedBenchmark =
            BenchMode.runsIsolatedBenchmark(arguments: arguments)
        if !runsIsolatedBenchmark {
            services.installAutomationEntityCatalog()
            PortavozAppDelegate.didActivateServices(services)
        }

        BenchMode.runRecordBenchIfRequested(
            services: services,
            recording: services.recording)
        BenchMode.runRefineResourcePreparationIfRequested(services: services)
        BenchMode.runRefineResourceBenchIfRequested(services: services)
        BenchMode.runSummaryResourceBenchIfRequested(services: services)
        BenchMode.runAskResourceBenchIfRequested(services: services)
        BenchMode.runIndexingResourceBenchIfRequested(services: services)
        BenchMode.runMemoryGraphQueryBenchIfRequested(services: services)
        // Resource evidence owns this process. Do not start sync, recovery,
        // provider discovery, or retention beside a measured window; temporary
        // storage alone would not isolate their resource use.
        guard !runsIsolatedBenchmark else { return }

        Task(priority: .utility) { [store = services.store, databaseBackups = services.databaseBackups] in
            _ = await store.checkpointWALForErasureIfPossible()
            await databaseBackups.refresh()
        }
        services.latchVoiceAutoNamingPreference()
        services.purgeExpiredVoices()
        services.startResourcePressureMonitoring()
        services.startExternalDatabaseChangeMonitoring()
        Task(priority: .utility) { [modelStore = services.modelStore] in
            try? await modelStore.collectUnused(keeping: ModelCatalog.all)
        }
        services.startWatchingSharedModels()
        services.seedSharedModelFixtureIfRequested()
        Task { await services.standingPreMeetingBriefs.start() }
        services.startFloatingRecordPrompts()
        services.requestSearchReconciliation()
        services.legacyDictation.open()
        services.audioStorageMaintenance.start()
        LegacyDictationOwnershipRelease.startIfNeeded(usesTemporaryStore: services.usesTemporaryMeetingStore)
        Task { @MainActor in
            await services.commitmentReminders.send(.start)
        }
        Task { @MainActor in
            await services.meetingSync.start()
            // Sync can resume after the license was read; check it against the plan here too.
            if services.proEntitlement.status != .unread { await services.meetingSync.enforcePro() }
        }
        Task { @MainActor in
            await services.libraryMarkdownBackup.recoverAtLaunch()
        }
        Task { @MainActor in
            await RecordingRecoveryCoordinator.runIfNeeded(services: services)
            services.audioImports.start()
            await PostCaptureProcessingCoordinator.resumeAfterRecovery(
                services: services)
            services.backgroundWork.installUITestFixtureIfRequested(
                arguments: arguments)
            await services.configureInitialSummaryProviderIfNeeded()
        }

        announceServicesReady()
    }
}

private extension AppLaunchModel {
    func announceServicesReady() {
        // The AppKit delegate may already have observed application launch
        // while the database was unavailable. Clear unavailability and
        // re-publish any unexpired buffered App Intent now that routes exist.
        PortavozAppIntentBridge.markDatabaseAvailable()
        PortavozAppIntentBridge.notifyPendingStartRecordingRequest()
        PortavozAppIntentBridge.notifyPendingStopRecordingRequest()
        PortavozAppIntentBridge.notifyPendingNavigationRequest()
        BenchResourceLaunchProbe.reportServicesReadyIfRequested(arguments: arguments)
    }

    func openServices() {
        guard let servicesFactory else { return }
        do {
            phase = .ready(try servicesFactory())
        } catch {
            recordOpenFailure(error)
        }
    }

    func openDefaultServicesOffMainActor(generation: UInt64) async {
        do {
            let openedStore = try await AppServices.openMeetingStoreOffMainActor(
                storagePolicy: storagePolicy)
            guard generation == openGeneration else { return }
            let composed = try AppServices(
                arguments: arguments,
                environment: environment,
                storagePolicy: storagePolicy,
                preopenedStore: openedStore)
            phase = .ready(composed)
            activateReadyServicesIfNeeded()
        } catch {
            guard generation == openGeneration else { return }
            recordOpenFailure(error)
        }
    }

    func recordOpenFailure(_ error: any Error) {
        PortavozAppDelegate.services = nil
        PortavozAppEntityCatalogLaunch.markUnavailable()
        PortavozAppIntentBridge.markDatabaseUnavailable()
        phase = .databaseUnavailable(Self.failure(
            error: error,
            databaseURL: databaseURL,
            occurredAt: now()))
    }

    static func failure(
        error: any Error,
        databaseURL: URL,
        occurredAt: Date
    ) -> AppDatabaseLaunchFailure {
        let manager = FileManager.default
        var isDirectory = ObjCBool(false)
        let isRegularFile = manager.fileExists(
            atPath: databaseURL.path,
            isDirectory: &isDirectory) && !isDirectory.boolValue
        let attributes = try? manager.attributesOfItem(
            atPath: databaseURL.path)
        let size = (attributes?[.size] as? NSNumber)?.uint64Value
        return AppDatabaseLaunchFailure(
            evidence: MeetingStore.openFailureEvidence(for: error),
            occurredAt: occurredAt,
            databaseFilePresent: isRegularFile,
            databaseFileBytes: size,
            databaseURL: databaseURL)
    }

    static func diagnosticDocument(
        for failure: AppDatabaseLaunchFailure,
        generatedAt: Date
    ) -> AppLaunchDiagnosticDocument {
        let version = ProcessInfo.processInfo.operatingSystemVersion
        return AppLaunchDiagnosticDocument(
            schemaVersion: 1,
            generatedAt: generatedAt,
            application: .init(
                version: Bundle.main.object(
                    forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "unknown",
                build: Bundle.main.object(
                    forInfoDictionaryKey: "CFBundleVersion") as? String ?? "unknown"),
            operatingSystem: .init(
                major: version.majorVersion,
                minor: version.minorVersion,
                patch: version.patchVersion),
            failure: failure.evidence,
            database: .init(
                filePresent: failure.databaseFilePresent,
                fileBytes: failure.databaseFileBytes))
    }

    static func writeDiagnosticData(
        _ data: Data,
        to destinationURL: URL
    ) async throws {
        try await Task.detached(priority: .utility) {
            let manager = FileManager.default
            let parent = destinationURL.deletingLastPathComponent()
            let stage = parent.appendingPathComponent(
                ".portavoz-launch-diagnostics-\(UUID().uuidString)")
            guard manager.createFile(
                atPath: stage.path,
                contents: nil,
                attributes: [.posixPermissions: 0o600]) else {
                throw CocoaError(.fileWriteUnknown)
            }
            var published = false
            defer {
                if !published { try? manager.removeItem(at: stage) }
            }

            let handle = try FileHandle(forWritingTo: stage)
            do {
                try handle.write(contentsOf: data)
                try handle.synchronize()
                try handle.close()
            } catch {
                try? handle.close()
                throw error
            }
            try manager.setAttributes(
                [.posixPermissions: 0o600],
                ofItemAtPath: stage.path)
            if manager.fileExists(atPath: destinationURL.path) {
                _ = try manager.replaceItemAt(
                    destinationURL,
                    withItemAt: stage,
                    backupItemName: nil,
                    options: .usingNewMetadataOnly)
            } else {
                try manager.moveItem(at: stage, to: destinationURL)
            }
            published = true
        }.value
    }
}
