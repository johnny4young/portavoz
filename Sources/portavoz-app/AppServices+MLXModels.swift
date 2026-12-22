import Foundation
import IntelligenceKit
import ModelStoreKit
import PortavozCore

@MainActor
extension AppServices {
    @MainActor
    final class MLXRuntimeLoad {
        let generation: UUID
        let directoryKey: String
        let modelSizeBytes: UInt64?
        let workloadClass: ResourceWorkloadClass
        let ticket: ResourceModelLoadTicket
        let task: Task<ModelStore.ModelLease?, Error>
        var waiters: [UUID: CheckedContinuation<MLXRuntimeLease, Error>] = [:]
        var cancelledWaiterIDs: Set<UUID> = []
        var cancelledForPressure = false
        var isFinished = false

        init(
            generation: UUID,
            directoryKey: String,
            modelSizeBytes: UInt64?,
            workloadClass: ResourceWorkloadClass,
            ticket: ResourceModelLoadTicket,
            task: Task<ModelStore.ModelLease?, Error>
        ) {
            self.generation = generation
            self.directoryKey = directoryKey
            self.modelSizeBytes = modelSizeBytes
            self.workloadClass = workloadClass
            self.ticket = ticket
            self.task = task
        }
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

    /// Creates a cheap provider over the single process-owned MLX runtime.
    /// The client crosses back through this composition root for every
    /// generation, so ad hoc provider structs cannot create hidden caches.
    func makeMLXSummaryProvider(
        modelDirectory: URL,
        modelID: String? = nil,
        modelSizeBytes: UInt64? = nil,
        priority: IntelligenceScheduler.Priority = .interactive,
        workloadClass: ResourceWorkloadClass = .userInitiated
    ) -> MLXSummaryProvider {
        let resolvedModelID = modelID ?? selectedMLXDescriptor.id
        let resolvedSize = modelSizeBytes ?? Self.catalogSizeBytes(forModelID: resolvedModelID)
        return MLXSummaryProvider(
            modelDirectory: modelDirectory,
            modelID: resolvedModelID,
            priority: priority,
            runtime: mlxRuntimeClient(workloadClass: workloadClass, modelSizeBytes: resolvedSize))
    }

    /// Reuses the exact process-owned MLX runtime and residency policy for
    /// grounded Ask. A second provider value is cheap; a second runtime is
    /// deliberately impossible from application composition.
    func makeMLXRAGAnswerer(
        modelDirectory: URL,
        modelSizeBytes: UInt64? = nil,
        priority: IntelligenceScheduler.Priority = .interactive,
        workloadClass: ResourceWorkloadClass = .userInitiated
    ) -> MLXRAGAnswerer {
        let resolvedSize = modelSizeBytes ?? UInt64(selectedMLXDescriptor.totalSizeBytes)
        return MLXRAGAnswerer(
            modelDirectory: modelDirectory,
            priority: priority,
            runtime: mlxRuntimeClient(workloadClass: workloadClass, modelSizeBytes: resolvedSize))
    }

    /// Reuses the single process-owned MLX runtime for Apuntador live answers.
    func makeMLXCompanionAnswerer(
        modelDirectory: URL,
        modelID: String? = nil,
        modelSizeBytes: UInt64? = nil,
        priority: IntelligenceScheduler.Priority = .interactive,
        workloadClass: ResourceWorkloadClass = .liveInteractive
    ) -> MLXCompanionAnswerer {
        let resolvedModelID = modelID ?? selectedMLXDescriptor.id
        let resolvedSize = modelSizeBytes ?? Self.catalogSizeBytes(forModelID: resolvedModelID)
        return MLXCompanionAnswerer(
            modelDirectory: modelDirectory,
            modelID: resolvedModelID,
            priority: priority,
            runtime: mlxRuntimeClient(workloadClass: workloadClass, modelSizeBytes: resolvedSize))
    }

    /// Reuses the single process-owned MLX runtime for speaker-name suggestions.
    func makeMLXSpeakerNamer(
        modelDirectory: URL,
        modelSizeBytes: UInt64? = nil,
        priority: IntelligenceScheduler.Priority = .interactive,
        workloadClass: ResourceWorkloadClass = .userInitiated
    ) -> MLXSpeakerNamer {
        let resolvedSize = modelSizeBytes ?? UInt64(selectedMLXDescriptor.totalSizeBytes)
        return MLXSpeakerNamer(
            modelDirectory: modelDirectory,
            priority: priority,
            runtime: mlxRuntimeClient(workloadClass: workloadClass, modelSizeBytes: resolvedSize))
    }

    /// The one client every MLX feature receives; generation tuning travels
    /// with each call so summary sampling never leaks into other features.
    private func mlxRuntimeClient(
        workloadClass: ResourceWorkloadClass,
        modelSizeBytes: UInt64?
    ) -> AppMLXSummaryRuntimeClient {
        AppMLXSummaryRuntimeClient { [weak self] system, user, directory, tuning in
            guard let self else { throw MLXRuntimeError.servicesUnavailable }
            return try await self.respondWithMLXRuntime(
                system: system,
                user: user,
                directory: directory,
                tuning: tuning,
                workloadClass: workloadClass,
                modelSizeBytes: modelSizeBytes)
        }
    }

    /// Acquires the exact runtime, generates while its active-use token is
    /// held, and arms the existing idle policy on every terminal outcome.
    private func respondWithMLXRuntime(
        system: String,
        user: String,
        directory: URL,
        tuning: MLXGenerationTuning,
        workloadClass: ResourceWorkloadClass,
        modelSizeBytes: UInt64?
    ) async throws -> String {
        let lease = try await acquireMLXRuntime(
            directory: directory,
            workloadClass: workloadClass,
            modelSizeBytes: modelSizeBytes)
        do {
            try Task.checkCancellation()
            let response = try await mlxSummaryRuntime.respondPrepared(
                system: system,
                user: user,
                directory: directory,
                tuning: tuning)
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
        workloadClass: ResourceWorkloadClass,
        modelSizeBytes: UInt64? = nil
    ) async throws -> MLXRuntimeLease {
        modelIdleReleaseScheduler.cancel(.language)
        // An accepted release cannot be revoked; wait for it and load cold.
        if let release = mlxRuntimeRelease {
            _ = await release.value
            try Task.checkCancellation()
        }
        let directoryKey = Self.mlxDirectoryKey(directory)
        let resolvedSizeBytes = modelSizeBytes ?? Self.catalogSizeBytes(forDirectoryKey: directoryKey)
        if mlxRuntimeDirectoryKey == directoryKey {
            if resourceCaptureState.current != .inactive {
                try await admitModelRuntimeLoad(
                    .languageIntelligence,
                    workloadClass: workloadClass,
                    requestedFootprintBytes: resolvedSizeBytes)
            }
            if let runtime = try residentMLXRuntime(directoryKey: directoryKey) {
                return runtime
            }
        }
        try await admitModelRuntimeLoad(
            .languageIntelligence,
            workloadClass: workloadClass,
            requestedFootprintBytes: resolvedSizeBytes)

        if let active = mlxRuntimeLoad {
            guard active.directoryKey == directoryKey, !active.cancelledForPressure else {
                throw MLXRuntimeError.modelInUse
            }
            return try await awaitMLXRuntimeLoad(active)
        }
        if mlxRuntimeDirectoryKey != nil,
           !(await releaseMLXRuntime()) {
            throw MLXRuntimeError.modelInUse
        }

        guard let ticket = try await beginAdmittedModelRuntimeLoad(
            .languageIntelligence,
            workloadClass: workloadClass,
            requestedFootprintBytes: resolvedSizeBytes
        ) else {
            throw MLXRuntimeError.inconsistentResidency
        }
        let load = startMLXRuntimeLoad(
            directory: directory,
            directoryKey: directoryKey,
            modelSizeBytes: resolvedSizeBytes,
            workloadClass: workloadClass,
            ticket: ticket)
        return try await awaitMLXRuntimeLoad(load)
    }

    private func startMLXRuntimeLoad(
        directory: URL,
        directoryKey: String,
        modelSizeBytes: UInt64?,
        workloadClass: ResourceWorkloadClass,
        ticket: ResourceModelLoadTicket
    ) -> MLXRuntimeLoad {
        let telemetry = workloadTelemetry
        let runtime = mlxSummaryRuntime
        let store = modelStore
        let task = Task<ModelStore.ModelLease?, Error> {
            let installationLease = try await Self.acquireMLXModelLease(
                for: directory,
                directoryKey: directoryKey,
                in: store)
            try Task.checkCancellation()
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
            modelSizeBytes: modelSizeBytes,
            workloadClass: workloadClass,
            ticket: ticket,
            task: task)
        mlxRuntimeLoad = load
        Task { @MainActor [weak self] in
            await self?.completeMLXRuntimeLoad(load)
        }
        return load
    }

    func cancelInFlightMLXLoadForPressure() {
        guard let load = mlxRuntimeLoad, !load.isFinished else { return }
        load.cancelledForPressure = true
        load.task.cancel()
        let waiters = load.waiters
        load.waiters.removeAll()
        for continuation in waiters.values {
            continuation.resume(throwing: AppResourceGovernorAdmissionError.hostPressureDeferred)
        }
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

    private func awaitMLXRuntimeLoad(
        _ load: MLXRuntimeLoad
    ) async throws -> MLXRuntimeLease {
        let waiterID = UUID()
        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                if Task.isCancelled || load.cancelledWaiterIDs.remove(waiterID) != nil {
                    continuation.resume(throwing: CancellationError())
                    return
                }
                if load.cancelledForPressure {
                    continuation.resume(
                        throwing: AppResourceGovernorAdmissionError.hostPressureDeferred)
                    return
                }
                if load.isFinished {
                    if let runtime = try? residentMLXRuntime(directoryKey: load.directoryKey) {
                        continuation.resume(returning: runtime)
                    } else {
                        continuation.resume(throwing: CancellationError())
                    }
                    return
                }
                load.waiters[waiterID] = continuation
            }
        } onCancel: {
            Task { @MainActor [weak self] in
                self?.cancelMLXLoadWaiter(waiterID, on: load)
            }
        }
    }

    private func cancelMLXLoadWaiter(_ waiterID: UUID, on load: MLXRuntimeLoad) {
        if let continuation = load.waiters.removeValue(forKey: waiterID) {
            continuation.resume(throwing: CancellationError())
        } else {
            load.cancelledWaiterIDs.insert(waiterID)
        }
        // Only cancel the shared load when the last active waiter leaves.
        if load.waiters.isEmpty, !load.isFinished {
            load.task.cancel()
        }
    }

    private func completeMLXRuntimeLoad(_ load: MLXRuntimeLoad) async {
        let result = await load.task.result
        load.isFinished = true
        let activeWaiters = load.waiters
        load.waiters.removeAll()

        let shouldAbort = load.cancelledForPressure
            || load.task.isCancelled
            || activeWaiters.isEmpty
            || mlxRuntimeLoad?.generation != load.generation

        if shouldAbort {
            let error: Error = load.cancelledForPressure
                ? AppResourceGovernorAdmissionError.hostPressureDeferred
                : CancellationError()
            await abortMLXRuntimeLoad(load, waiters: activeWaiters, error: error)
            return
        }

        do {
            let installationLease = try result.get()
            try await admitModelRuntimeLoad(
                .languageIntelligence,
                workloadClass: load.workloadClass,
                requestedFootprintBytes: load.modelSizeBytes)
            guard !load.cancelledForPressure, mlxRuntimeLoad?.generation == load.generation else {
                throw load.cancelledForPressure
                    ? AppResourceGovernorAdmissionError.hostPressureDeferred
                    : CancellationError()
            }
            guard modelResidencyLedger.finishLoad(
                load.ticket,
                measuredFootprintBytes: load.modelSizeBytes)
            else {
                throw MLXRuntimeError.inconsistentResidency
            }
            mlxRuntimeLoad = nil
            mlxModelLease = installationLease
            mlxRuntimeDirectoryKey = load.directoryKey
            resumeMLXLoadWaiters(activeWaiters, directoryKey: load.directoryKey)
        } catch {
            await abortMLXRuntimeLoad(load, waiters: activeWaiters, error: error)
        }
    }

    private func abortMLXRuntimeLoad(
        _ load: MLXRuntimeLoad,
        waiters: [UUID: CheckedContinuation<MLXRuntimeLease, Error>],
        error: Error
    ) async {
        if mlxRuntimeLoad?.generation == load.generation {
            mlxRuntimeLoad = nil
            mlxModelLease = nil
            _ = modelResidencyLedger.failLoad(load.ticket)
            await mlxSummaryRuntime.release()
        }
        for continuation in waiters.values {
            continuation.resume(throwing: error)
        }
    }

    private func resumeMLXLoadWaiters(
        _ waiters: [UUID: CheckedContinuation<MLXRuntimeLease, Error>],
        directoryKey: String
    ) {
        for continuation in waiters.values {
            do {
                guard let runtime = try residentMLXRuntime(directoryKey: directoryKey)
                else { throw MLXRuntimeError.inconsistentResidency }
                continuation.resume(returning: runtime)
            } catch {
                continuation.resume(throwing: error)
            }
        }
    }

    nonisolated private static func catalogSizeBytes(forModelID modelID: String) -> UInt64? {
        ModelCatalog.mlxSummaryProfile(id: modelID).map { UInt64($0.totalSizeBytes) }
    }

    nonisolated private static func catalogSizeBytes(forDirectoryKey directoryKey: String) -> UInt64? {
        for descriptor in ModelCatalog.all where descriptor.tasks.contains(.summarization) {
            if directoryKey.contains(descriptor.folderName) {
                return UInt64(descriptor.totalSizeBytes)
            }
        }
        return nil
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

    nonisolated static func mlxDirectoryKey(_ directory: URL) -> String {
        directory.standardizedFileURL.resolvingSymlinksInPath().path
    }
}

private struct AppMLXSummaryRuntimeClient: MLXSummaryRuntimeClient {
    let operation: @Sendable (
        _ system: String,
        _ user: String,
        _ directory: URL,
        _ tuning: MLXGenerationTuning
    ) async throws -> String

    init(
        operation: @escaping @Sendable (
            _ system: String,
            _ user: String,
            _ directory: URL,
            _ tuning: MLXGenerationTuning
        ) async throws -> String
    ) {
        self.operation = operation
    }

    func respond(
        system: String,
        user: String,
        directory: URL,
        tuning: MLXGenerationTuning
    ) async throws -> String {
        try await operation(system, user, directory, tuning)
    }
}
