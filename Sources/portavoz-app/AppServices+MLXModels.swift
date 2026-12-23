import Foundation
import IntelligenceKit
import ModelStoreKit
import PortavozCore

@MainActor
extension AppServices {
    struct MLXRuntimeLoad {
        let generation: UUID
        let directoryKey: String
        var workloadClass: ResourceWorkloadClass
        let sizeBytes: UInt64?
        let ticket: ResourceModelLoadTicket
        let task: Task<ModelStore.ModelLease?, Error>
    }

    struct MLXRuntimeLease {
        let directoryKey: String
        fileprivate let residency: ResourceModelUseLease
    }

    /// Lets critical pressure refuse a job that will run again, but only until
    /// its first pass has the model: refusing a later one loses finished work.
    @MainActor
    final class MLXFirstLoadPressureGate {
        private(set) var isArmed = true
        func disarm() { isArmed = false }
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
        workloadClass: ResourceWorkloadClass = .userInitiated,
        retriesLater: Bool = false
    ) -> MLXSummaryProvider {
        MLXSummaryProvider(
            modelDirectory: modelDirectory,
            modelID: modelID ?? selectedMLXDescriptor.id,
            priority: priority,
            runtime: mlxRuntimeClient(workloadClass: workloadClass, retriesLater: retriesLater))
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
        workloadClass: ResourceWorkloadClass = .userInitiated,
        retriesLater: Bool = false
    ) -> MLXSpeakerNamer {
        MLXSpeakerNamer(
            modelDirectory: modelDirectory,
            priority: priority,
            runtime: mlxRuntimeClient(workloadClass: workloadClass, retriesLater: retriesLater))
    }

    /// The one client every MLX feature receives; generation tuning travels
    /// with each call so summary sampling never leaks into other features.
    /// `retriesLater` is true only for durable work that critical pressure may refuse.
    private func mlxRuntimeClient(
        workloadClass: ResourceWorkloadClass,
        retriesLater: Bool = false
    ) -> AppMLXSummaryRuntimeClient {
        let pressureGate = retriesLater ? MLXFirstLoadPressureGate() : nil
        return AppMLXSummaryRuntimeClient { [weak self] system, user, directory, tuning in
            guard let self else { throw MLXRuntimeError.servicesUnavailable }
            return try await self.respondWithMLXRuntime(
                system: system,
                user: user,
                directory: directory,
                tuning: tuning,
                workloadClass: workloadClass,
                pressureGate: pressureGate)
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
        pressureGate: MLXFirstLoadPressureGate?
    ) async throws -> String {
        let lease = try await acquireMLXRuntime(
            directory: directory,
            workloadClass: workloadClass,
            pressureGate: pressureGate)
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
        pressureGate: MLXFirstLoadPressureGate? = nil
    ) async throws -> MLXRuntimeLease {
        modelIdleReleaseScheduler.cancel(.language)
        do {
            let lease = try await admittedMLXRuntime(
                directory: directory,
                workloadClass: workloadClass,
                heedsHostPressure: pressureGate?.isArmed ?? false)
            pressureGate?.disarm()
            return lease
        } catch {
            // A refused request must not leave another model without its deadline.
            if mlxRuntimeDirectoryKey != nil { scheduleMLXRelease() }
            throw error
        }
    }

    private func admittedMLXRuntime(
        directory: URL,
        workloadClass: ResourceWorkloadClass,
        heedsHostPressure: Bool
    ) async throws -> MLXRuntimeLease {
        let directoryKey = Self.mlxDirectoryKey(directory)
        // Weights in memory keep the size read at load: an inference never hashes a model.
        let isResident = mlxRuntimeDirectoryKey == directoryKey
        let descriptor = isResident
            ? nil : await Self.installedMLXDescriptor(directoryKey: directoryKey, in: modelStore)
        let sizeBytes = isResident
            ? modelResidencyLedger.record(for: .languageIntelligence).measuredFootprintBytes
            : descriptor.map { UInt64($0.totalSizeBytes) }
        // Capture also gates resident weights: running a heavy model starves
        // the recording as much as loading it.
        if !isResident || resourceCaptureState.current != .inactive {
            try await admitModelRuntimeLoad(
                .languageIntelligence, operation: isResident ? .execute : .load,
                workloadClass: workloadClass, requestedFootprintBytes: sizeBytes,
                heedsHostPressure: heedsHostPressure)
        }
        try await waitForOtherMLXModel(than: directoryKey)
        // An accepted release cannot be revoked; wait for it and load cold.
        // Nothing may suspend between this wait and the claim below.
        while let release = mlxRuntimeRelease { _ = await release.value }
        try Task.checkCancellation()
        if let runtime = try residentMLXRuntime(directoryKey: directoryKey) {
            return runtime
        }
        if isResident {
            // Released meanwhile: judge it again, now as a load.
            return try await admittedMLXRuntime(
                directory: directory, workloadClass: workloadClass, heedsHostPressure: heedsHostPressure)
        }

        if let active = mlxRuntimeLoad {
            guard active.directoryKey == directoryKey else {
                throw MLXRuntimeError.modelInUse
            }
            // A capture must not discard a load someone is waiting for live.
            if workloadClass != .postCapture { mlxRuntimeLoad?.workloadClass = workloadClass }
            return try await finishMLXRuntimeLoad(active)
        }
        if mlxRuntimeDirectoryKey != nil,
           !(await releaseMLXRuntime()) {
            throw MLXRuntimeError.modelInUse
        }

        guard let ticket = try await beginAdmittedModelRuntimeLoad(
            .languageIntelligence, workloadClass: workloadClass, requestedFootprintBytes: sizeBytes,
            heedsHostPressure: heedsHostPressure
        ) else {
            throw MLXRuntimeError.inconsistentResidency
        }
        let load = MLXRuntimeLoad(
            generation: UUID(),
            directoryKey: directoryKey,
            workloadClass: workloadClass,
            sizeBytes: sizeBytes,
            ticket: ticket,
            task: prepareMLXRuntime(descriptor, at: directory, workloadClass: workloadClass))
        mlxRuntimeLoad = load
        return try await finishMLXRuntimeLoad(load)
    }

    private func prepareMLXRuntime(
        _ descriptor: ModelDescriptor?,
        at directory: URL,
        workloadClass: ResourceWorkloadClass
    ) -> Task<ModelStore.ModelLease?, Error> {
        let telemetry = workloadTelemetry
        let runtime = mlxSummaryRuntime
        let store = modelStore
        return Task<ModelStore.ModelLease?, Error> {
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
    }

    /// The capture model differs from the summary one, so a request can arrive
    /// while the other still finishes an inference; it queues instead of failing.
    private func waitForOtherMLXModel(than directoryKey: String) async throws {
        let deadline = ContinuousClock.now + mlxHandoverTimeout
        while let holder = mlxRuntimeLoad?.directoryKey ?? mlxRuntimeDirectoryKey,
              holder != directoryKey, !(await releaseMLXRuntime()), ContinuousClock.now < deadline {
            try await Task.sleep(for: .milliseconds(200))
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
            try await admitModelRuntimeLoad(
                .languageIntelligence, workloadClass: mlxRuntimeLoad?.workloadClass ?? load.workloadClass,
                requestedFootprintBytes: load.sizeBytes)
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
            throw error
        }
    }

    nonisolated private static func installedMLXDescriptor(
        directoryKey: String,
        in store: ModelStore
    ) async -> ModelDescriptor? {
        for descriptor in ModelCatalog.all where descriptor.tasks.contains(.summarization) {
            // Compared first: verifying another model could hash gigabytes.
            guard let expected = try? await store.directory(for: descriptor),
                  mlxDirectoryKey(expected) == directoryKey
            else { continue }
            return await store.verifiedInstallation(descriptor) == nil ? nil : descriptor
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
