import Foundation
import IntelligenceKit
import ModelStoreKit
import PortavozCore

@MainActor
extension AppServices {
    struct MLXRuntimeLoad {
        let generation: UUID
        let directoryKey: String
        let ticket: ResourceModelLoadTicket
        let task: Task<ModelStore.ModelLease?, Error>
    }

    struct MLXRuntimeLease {
        let directoryKey: String
        fileprivate let residency: ResourceModelUseLease
    }

    enum MLXRuntimeError: Error {
        case inconsistentResidency
        case modelInUse
        case servicesUnavailable
    }

    // MARK: - Embedded MLX model catalog

    var selectedMLXProfile: MLXSummaryProfile {
        ModelCatalog.mlxSummaryProfile(
            id: UserDefaults.standard.string(forKey: Self.selectedMLXModelIDKey))
    }

    var selectedMLXDescriptor: ModelDescriptor {
        selectedMLXProfile.descriptor
    }

    func selectMLXProfile(_ profile: MLXSummaryProfile) {
        UserDefaults.standard.set(profile.id, forKey: Self.selectedMLXModelIDKey)
        mlxDownloaded = mlxInstalledIDs.contains(profile.id)
    }

    var recommendedMLXProfile: MLXSummaryProfile {
        let memoryGB = Int(ProcessInfo.processInfo.physicalMemory / (1024 * 1024 * 1024))
        return ModelCatalog.recommendedMLXSummaryProfile(physicalMemoryGB: memoryGB)
    }

    @discardableResult
    func refreshMLXReadiness(forceVerification: Bool = false) async -> Bool {
        let installed = await refreshMLXVariants(forceVerification: forceVerification)
        return installed.contains(selectedMLXDescriptor.id)
    }

    @discardableResult
    func refreshMLXVariants(forceVerification: Bool = false) async -> Set<String> {
        var installed: Set<String> = []
        for profile in ModelCatalog.mlxSummaryProfiles {
            let entry = await modelLifecycle.installation(
                for: profile.descriptor,
                forceVerification: forceVerification)
            if entry != nil {
                installed.insert(profile.id)
            }
        }
        var retired: [ModelDescriptor] = []
        for legacy in ModelCatalog.retiredMLXSummaryModels {
            let entry = await modelLifecycle.installation(
                for: legacy,
                forceVerification: forceVerification)
            if entry != nil {
                retired.append(legacy)
            }
        }
        guard !Task.isCancelled else { return mlxInstalledIDs }
        mlxInstalledIDs = installed
        mlxRetiredInstalled = retired
        mlxDownloaded = installed.contains(selectedMLXDescriptor.id)
        return installed
    }

    /// Verified download (D7) with progress for the selected MLX model.
    func downloadMLX(progress: @escaping @MainActor (String) -> Void) async throws {
        try await downloadMLXModel(selectedMLXDescriptor, progress: progress)
    }

    func downloadMLXModel(
        _ descriptor: ModelDescriptor,
        progress: @escaping @MainActor (String) -> Void
    ) async throws {
        let sizeLabel = ByteCountFormatter.string(
            fromByteCount: Int64(descriptor.totalSizeBytes),
            countStyle: .file)
        _ = try await modelLifecycle.install(descriptor) { update in
            guard update.totalBytes > 0 else { return }
            let percent = Int(update.fraction * 100)
            Task { @MainActor in
                progress(L10n.format("Downloading (%@, one time only)… %d%%", sizeLabel, percent))
            }
        }
        mlxInstalledIDs.insert(descriptor.id)
        mlxDownloaded = mlxInstalledIDs.contains(selectedMLXDescriptor.id)
    }

    func deleteMLXModel() async throws {
        try await deleteMLXModel(selectedMLXDescriptor)
    }

    func deleteMLXModel(_ descriptor: ModelDescriptor) async throws {
        guard mlxRuntimeLoad == nil else {
            throw MLXRuntimeError.modelInUse
        }
        if mlxRuntimeDirectoryKey != nil,
           !(await releaseMLXRuntime()) {
            throw MLXRuntimeError.modelInUse
        }
        try await modelLifecycle.remove(descriptor)
        mlxInstalledIDs.remove(descriptor.id)
        mlxRetiredInstalled.removeAll { $0.id == descriptor.id }
        mlxDownloaded = mlxInstalledIDs.contains(selectedMLXDescriptor.id)
    }

    /// Creates a cheap provider over the single process-owned MLX runtime.
    /// The client crosses back through this composition root for every
    /// generation, so ad hoc provider structs cannot create hidden caches.
    func makeMLXSummaryProvider(
        modelDirectory: URL,
        modelID: String? = nil,
        priority: IntelligenceScheduler.Priority = .interactive,
        workloadClass: ResourceWorkloadClass = .userInitiated
    ) -> MLXSummaryProvider {
        let resolvedModelID = modelID ?? selectedMLXDescriptor.id
        let client = AppMLXSummaryRuntimeClient { [weak self] system, user, directory in
            guard let self else { throw MLXRuntimeError.servicesUnavailable }
            return try await self.respondWithMLXRuntime(
                system: system,
                user: user,
                directory: directory,
                workloadClass: workloadClass)
        }
        return MLXSummaryProvider(
            modelDirectory: modelDirectory,
            modelID: resolvedModelID,
            priority: priority,
            runtime: client)
    }

    /// Reuses the exact process-owned MLX runtime and residency policy for
    /// grounded Ask. A second provider value is cheap; a second runtime is
    /// deliberately impossible from application composition.
    func makeMLXRAGAnswerer(
        modelDirectory: URL,
        priority: IntelligenceScheduler.Priority = .interactive,
        workloadClass: ResourceWorkloadClass = .userInitiated
    ) -> MLXRAGAnswerer {
        let client = AppMLXSummaryRuntimeClient { [weak self] system, user, directory in
            guard let self else { throw MLXRuntimeError.servicesUnavailable }
            return try await self.respondWithMLXRuntime(
                system: system,
                user: user,
                directory: directory,
                workloadClass: workloadClass)
        }
        return MLXRAGAnswerer(
            modelDirectory: modelDirectory,
            priority: priority,
            runtime: client)
    }

    /// Reuses the single process-owned MLX runtime for Apuntador live answers.
    func makeMLXCompanionAnswerer(
        modelDirectory: URL,
        priority: IntelligenceScheduler.Priority = .interactive,
        workloadClass: ResourceWorkloadClass = .liveInteractive
    ) -> MLXCompanionAnswerer {
        let client = AppMLXSummaryRuntimeClient { [weak self] system, user, directory in
            guard let self else { throw MLXRuntimeError.servicesUnavailable }
            return try await self.respondWithMLXRuntime(
                system: system,
                user: user,
                directory: directory,
                workloadClass: workloadClass)
        }
        return MLXCompanionAnswerer(
            modelDirectory: modelDirectory,
            modelID: selectedMLXDescriptor.id,
            priority: priority,
            runtime: client)
    }

    /// Reuses the single process-owned MLX runtime for speaker-name suggestions.
    func makeMLXSpeakerNamer(
        modelDirectory: URL,
        priority: IntelligenceScheduler.Priority = .interactive,
        workloadClass: ResourceWorkloadClass = .userInitiated
    ) -> MLXSpeakerNamer {
        let client = AppMLXSummaryRuntimeClient { [weak self] system, user, directory in
            guard let self else { throw MLXRuntimeError.servicesUnavailable }
            return try await self.respondWithMLXRuntime(
                system: system,
                user: user,
                directory: directory,
                workloadClass: workloadClass)
        }
        return MLXSpeakerNamer(
            modelDirectory: modelDirectory,
            priority: priority,
            runtime: client)
    }

    /// Acquires the exact runtime, generates while its active-use token is
    /// held, and arms the existing idle policy on every terminal outcome.
    private func respondWithMLXRuntime(
        system: String,
        user: String,
        directory: URL,
        workloadClass: ResourceWorkloadClass
    ) async throws -> String {
        let lease = try await acquireMLXRuntime(
            directory: directory,
            workloadClass: workloadClass)
        do {
            try Task.checkCancellation()
            let response = try await mlxSummaryRuntime.respondPrepared(
                system: system,
                user: user,
                directory: directory)
            finishMLXRuntime(lease)
            scheduleMLXRelease()
            return response
        } catch {
            finishMLXRuntime(lease)
            scheduleMLXRelease()
            throw error
        }
    }

    func acquireMLXRuntime(
        directory: URL,
        workloadClass: ResourceWorkloadClass
    ) async throws -> MLXRuntimeLease {
        modelIdleReleaseScheduler.cancel(.language)
        // An accepted release cannot be revoked; wait for it and load cold.
        if let release = mlxRuntimeRelease {
            _ = await release.value
            try Task.checkCancellation()
        }
        let directoryKey = Self.mlxDirectoryKey(directory)
        if let runtime = try residentMLXRuntime(directoryKey: directoryKey) {
            return runtime
        }
        try await admitModelRuntimeLoad(.languageIntelligence)

        if let active = mlxRuntimeLoad {
            guard active.directoryKey == directoryKey else {
                throw MLXRuntimeError.modelInUse
            }
            return try await finishMLXRuntimeLoad(active)
        }
        if mlxRuntimeDirectoryKey != nil,
           !(await releaseMLXRuntime()) {
            throw MLXRuntimeError.modelInUse
        }

        guard let ticket = try await beginAdmittedModelRuntimeLoad(
            .languageIntelligence
        ) else {
            throw MLXRuntimeError.inconsistentResidency
        }
        let telemetry = workloadTelemetry
        let runtime = mlxSummaryRuntime
        let store = modelStore
        let task = Task<ModelStore.ModelLease?, Error> {
            let installationLease = try await Self.acquireMLXModelLease(
                for: directory,
                directoryKey: directoryKey,
                in: store)
            try await telemetry.measure(ResourceWorkloadDescriptor(
                workloadClass: workloadClass,
                kind: .languageInference,
                operation: .load)
            ) {
                try await runtime.prepare(installationLease?.directory ?? directory)
            }
            return installationLease
        }
        let load = MLXRuntimeLoad(
            generation: UUID(),
            directoryKey: directoryKey,
            ticket: ticket,
            task: task)
        mlxRuntimeLoad = load
        return try await finishMLXRuntimeLoad(load)
    }

    @discardableResult
    func finishMLXRuntime(_ runtime: MLXRuntimeLease) -> Bool {
        modelResidencyLedger.finishUse(runtime.residency)
    }

    /// Drops resident weights only after the ledger proves there is no active
    /// summary. The runtime owns the concrete container; AppServices owns the
    /// accepted lifecycle transition.
    @discardableResult
    func releaseMLXRuntime() async -> Bool {
        if let release = mlxRuntimeRelease { return await release.value }
        guard mlxRuntimeLoad == nil else { return false }
        guard mlxRuntimeDirectoryKey != nil else {
            return modelResidencyLedger.record(
                for: .languageIntelligence).status == .unloaded
        }
        guard let ticket = modelResidencyLedger.beginRelease(
            .languageIntelligence)
        else { return false }

        let span = workloadTelemetry.begin(ResourceWorkloadDescriptor(
            workloadClass: .maintenance,
            kind: .languageInference,
            operation: .release))
        let release = Task { @MainActor in
            await mlxSummaryRuntime.release()
            mlxModelLease = nil
            mlxRuntimeDirectoryKey = nil
            workloadTelemetry.finish(span, outcome: .completed)
            let finished = modelResidencyLedger.finishRelease(ticket)
            assert(finished, "accepted MLX release ticket must remain current")
            mlxRuntimeRelease = nil
            return finished
        }
        mlxRuntimeRelease = release
        return await release.value
    }

    func scheduleMLXRelease() {
        modelIdleReleaseScheduler.schedule(.language, profile: modelMemoryPreferences.profile) { [weak self] in
            _ = await self?.releaseMLXRuntime()
        }
    }

    private func finishMLXRuntimeLoad(
        _ load: MLXRuntimeLoad
    ) async throws -> MLXRuntimeLease {
        do {
            let installationLease = try await load.task.value
            guard mlxRuntimeLoad?.generation == load.generation else {
                guard let runtime = try residentMLXRuntime(
                    directoryKey: load.directoryKey)
                else { throw CancellationError() }
                return runtime
            }
            try await admitModelRuntimeLoad(.languageIntelligence)
            guard mlxRuntimeLoad?.generation == load.generation else {
                guard let runtime = try residentMLXRuntime(
                    directoryKey: load.directoryKey)
                else { throw CancellationError() }
                return runtime
            }
            guard modelResidencyLedger.finishLoad(
                load.ticket,
                measuredFootprintBytes: nil)
            else {
                mlxRuntimeLoad = nil
                mlxModelLease = nil
                _ = modelResidencyLedger.failLoad(load.ticket)
                await mlxSummaryRuntime.release()
                throw MLXRuntimeError.inconsistentResidency
            }
            mlxRuntimeLoad = nil
            mlxModelLease = installationLease
            mlxRuntimeDirectoryKey = load.directoryKey
            guard let runtime = try residentMLXRuntime(
                directoryKey: load.directoryKey)
            else {
                _ = await releaseMLXRuntime()
                throw MLXRuntimeError.inconsistentResidency
            }
            return runtime
        } catch {
            if mlxRuntimeLoad?.generation == load.generation {
                mlxRuntimeLoad = nil
                mlxModelLease = nil
                _ = modelResidencyLedger.failLoad(load.ticket)
                await mlxSummaryRuntime.release()
            }
            throw error
        }
    }

    nonisolated private static func acquireMLXModelLease(
        for directory: URL,
        directoryKey: String,
        in store: ModelStore
    ) async throws -> ModelStore.ModelLease? {
        for descriptor in ModelCatalog.all where descriptor.tasks.contains(.summarization) {
            guard let installed = await store.verifiedInstallation(descriptor),
                  mlxDirectoryKey(installed.directory) == directoryKey
            else { continue }
            return try await store.lease(descriptor)
        }
        return nil
    }

    private func residentMLXRuntime(
        directoryKey: String
    ) throws -> MLXRuntimeLease? {
        guard mlxRuntimeDirectoryKey == directoryKey else { return nil }
        guard let residency = modelResidencyLedger.beginUse(
            .languageIntelligence)
        else { throw MLXRuntimeError.inconsistentResidency }
        return MLXRuntimeLease(
            directoryKey: directoryKey,
            residency: residency)
    }

    nonisolated private static func mlxDirectoryKey(_ directory: URL) -> String {
        directory.standardizedFileURL.resolvingSymlinksInPath().path
    }
}

private struct AppMLXSummaryRuntimeClient: MLXSummaryRuntimeClient {
    let operation: @Sendable (
        _ system: String,
        _ user: String,
        _ directory: URL
    ) async throws -> String

    init(
        operation: @escaping @Sendable (
            _ system: String,
            _ user: String,
            _ directory: URL
        ) async throws -> String
    ) {
        self.operation = operation
    }

    func respond(
        system: String,
        user: String,
        directory: URL
    ) async throws -> String {
        try await operation(system, user, directory)
    }
}
