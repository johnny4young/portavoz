import Foundation
import IntelligenceKit
import ModelStoreKit
import PortavozCore

@MainActor
extension AppServices {
    struct MLXRuntimeLoad {
        let generation: UUID
        let directoryKey: String
        let workloadClass: ResourceWorkloadClass
        let sizeBytes: UInt64?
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

    /// Creates a cheap provider over the single process-owned MLX runtime.
    /// The client crosses back through this composition root for every
    /// generation, so ad hoc provider structs cannot create hidden caches.
    func makeMLXSummaryProvider(
        modelDirectory: URL,
        modelID: String? = nil,
        priority: IntelligenceScheduler.Priority = .interactive,
        workloadClass: ResourceWorkloadClass = .userInitiated
    ) -> MLXSummaryProvider {
        MLXSummaryProvider(
            modelDirectory: modelDirectory,
            modelID: modelID ?? selectedMLXDescriptor.id,
            priority: priority,
            runtime: mlxRuntimeClient(workloadClass: workloadClass))
    }

    /// Reuses the exact process-owned MLX runtime and residency policy for
    /// grounded Ask. A second provider value is cheap; a second runtime is
    /// deliberately impossible from application composition.
    func makeMLXRAGAnswerer(
        modelDirectory: URL,
        priority: IntelligenceScheduler.Priority = .interactive,
        workloadClass: ResourceWorkloadClass = .userInitiated
    ) -> MLXRAGAnswerer {
        MLXRAGAnswerer(
            modelDirectory: modelDirectory,
            priority: priority,
            runtime: mlxRuntimeClient(workloadClass: workloadClass))
    }

    /// Reuses the single process-owned MLX runtime for Apuntador live answers.
    func makeMLXCompanionAnswerer(
        modelDirectory: URL,
        modelID: String,
        priority: IntelligenceScheduler.Priority = .interactive,
        workloadClass: ResourceWorkloadClass = .liveInteractive
    ) -> MLXCompanionAnswerer {
        MLXCompanionAnswerer(
            modelDirectory: modelDirectory,
            modelID: modelID,
            priority: priority,
            runtime: mlxRuntimeClient(workloadClass: workloadClass))
    }

    /// Reuses the single process-owned MLX runtime for speaker-name suggestions.
    func makeMLXSpeakerNamer(
        modelDirectory: URL,
        priority: IntelligenceScheduler.Priority = .interactive,
        workloadClass: ResourceWorkloadClass = .userInitiated
    ) -> MLXSpeakerNamer {
        MLXSpeakerNamer(
            modelDirectory: modelDirectory,
            priority: priority,
            runtime: mlxRuntimeClient(workloadClass: workloadClass))
    }

    /// The one client every MLX feature receives; generation tuning travels
    /// with each call so summary sampling never leaks into other features.
    private func mlxRuntimeClient(workloadClass: ResourceWorkloadClass) -> AppMLXSummaryRuntimeClient {
        AppMLXSummaryRuntimeClient { [weak self] system, user, directory, tuning in
            guard let self else { throw MLXRuntimeError.servicesUnavailable }
            return try await self.respondWithMLXRuntime(
                system: system,
                user: user,
                directory: directory,
                tuning: tuning,
                workloadClass: workloadClass)
        }
    }

    /// Acquires the exact runtime, generates while its active-use token is
    /// held, and arms the existing idle policy on every terminal outcome.
    private func respondWithMLXRuntime(
        system: String,
        user: String,
        directory: URL,
        tuning: MLXGenerationTuning,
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
        workloadClass: ResourceWorkloadClass
    ) async throws -> MLXRuntimeLease {
        modelIdleReleaseScheduler.cancel(.language)
        // An accepted release cannot be revoked; wait for it and load cold.
        if let release = mlxRuntimeRelease {
            _ = await release.value
            try Task.checkCancellation()
        }
        let directoryKey = Self.mlxDirectoryKey(directory)
        let descriptor = await Self.installedMLXDescriptor(directoryKey: directoryKey, in: modelStore)
        let sizeBytes = descriptor.map { UInt64($0.totalSizeBytes) }
        // Capture also gates resident weights: running a heavy model starves
        // the recording as much as loading it.
        if mlxRuntimeDirectoryKey != directoryKey || resourceCaptureState.current != .inactive {
            try await admitModelRuntimeLoad(
                .languageIntelligence, workloadClass: workloadClass, requestedFootprintBytes: sizeBytes)
        }
        if let runtime = try residentMLXRuntime(directoryKey: directoryKey) {
            return runtime
        }

        if let active = mlxRuntimeLoad, active.task.isCancelled {
            // Pressure cancelled this load and has cleared since: let it unwind, then start over.
            if let late = try? await finishMLXRuntimeLoad(active) { finishMLXRuntime(late) }
            try Task.checkCancellation()
            return try await acquireMLXRuntime(directory: directory, workloadClass: workloadClass)
        }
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
            .languageIntelligence, workloadClass: workloadClass, requestedFootprintBytes: sizeBytes
        ) else {
            throw MLXRuntimeError.inconsistentResidency
        }
        let telemetry = workloadTelemetry
        let runtime = mlxSummaryRuntime
        let store = modelStore
        let task = Task<ModelStore.ModelLease?, Error> {
            var installationLease: ModelStore.ModelLease?
            if let descriptor { installationLease = try await store.lease(descriptor) }
            let source = installationLease?.directory ?? directory
            try await telemetry.measure(ResourceWorkloadDescriptor(
                workloadClass: workloadClass,
                kind: .languageInference,
                operation: .load)
            ) {
                try await runtime.prepare(source)
            }
            return installationLease
        }
        let load = MLXRuntimeLoad(
            generation: UUID(),
            directoryKey: directoryKey,
            workloadClass: workloadClass,
            sizeBytes: sizeBytes,
            ticket: ticket,
            task: task)
        mlxRuntimeLoad = load
        return try await finishMLXRuntimeLoad(load)
    }

    /// Only critical pressure cancels the shared load; a caller that gives up
    /// leaves it running for the others.
    func cancelInFlightMLXLoadForPressure() {
        mlxRuntimeLoad?.task.cancel()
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

    func finishMLXRuntimeLoad(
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
            try await admitModelRuntimeLoad(
                .languageIntelligence, workloadClass: load.workloadClass, requestedFootprintBytes: load.sizeBytes)
            guard mlxRuntimeLoad?.generation == load.generation else {
                guard let runtime = try residentMLXRuntime(
                    directoryKey: load.directoryKey)
                else { throw CancellationError() }
                return runtime
            }
            guard modelResidencyLedger.finishLoad(
                load.ticket,
                measuredFootprintBytes: load.sizeBytes)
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
            if error is CancellationError, load.task.isCancelled, !Task.isCancelled {
                throw AppResourceGovernorAdmissionError.hostPressureDeferred
            }
            throw error
        }
    }

    nonisolated private static func installedMLXDescriptor(
        directoryKey: String,
        in store: ModelStore
    ) async -> ModelDescriptor? {
        for descriptor in ModelCatalog.all where descriptor.tasks.contains(.summarization) {
            guard let installed = await store.verifiedInstallation(descriptor),
                  mlxDirectoryKey(installed.directory) == directoryKey
            else { continue }
            return descriptor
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
