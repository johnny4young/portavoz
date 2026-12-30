import Foundation
import ModelStoreKit
import PortavozCore
import TranscriptionKit

extension AppServices {
    enum WhisperPreparationState: Equatable {
        case idle
        case preparing(
            variantID: String,
            size: String,
            percent: Int,
            isDownloading: Bool)
        case ready(variantID: String)
        case failed(variantID: String, message: String)

        var isPreparing: Bool {
            if case .preparing = self { return true }
            return false
        }
    }

    static let qualityModelPreferenceKey = "qualitySpeechModelID"

    enum QualitySpeechEngine {
        case whisper(WhisperEngine)
        case cohereTranscribe2(CohereTranscribe2Engine)
    }

    enum PreparedQualitySpeechModel: Sendable {
        case whisper(WhisperEngine.PreparedModel)
        case cohereTranscribe2(CohereTranscribe2Engine.PreparedModel)

        var descriptorID: String {
            switch self {
            case .whisper(let model): model.descriptorID
            case .cohereTranscribe2(let model): model.descriptorID
            }
        }
    }

    enum WhisperVariantKind: Equatable {
        case turbo
        case compact
        case cohere2
    }

    struct WhisperVariant: Identifiable {
        let id: String
        let kind: WhisperVariantKind
        let downloaded: Bool
        /// On-disk bytes if complete, otherwise the expected model size.
        let bytes: Int64
        let minimumRAMGB: Int

        var compact: Bool { kind == .compact }

        var accessibilitySuffix: String {
            switch kind {
            case .turbo: "turbo"
            case .compact: "compact"
            case .cohere2: "cohere2"
            }
        }
    }

    struct WhisperPreparation {
        let generation: UUID
        let descriptorID: String
        let task: Task<PreparedQualitySpeechModel, Error>
    }

    struct WhisperRuntimeLoad {
        let generation: UUID
        let descriptorID: String
        let ticket: ResourceModelLoadTicket
        let task: Task<QualitySpeechEngine, Error>
    }

    struct WhisperRuntimeLease {
        let engine: QualitySpeechEngine
        let descriptorID: String
        fileprivate let residency: ResourceModelUseLease
    }

    typealias WhisperPreparationObserver =
        @MainActor @Sendable (_ size: String, _ percent: Int, _ isDownloading: Bool) -> Void

    /// The D7 quality re-pass engine. Refine and Import join the same verified
    /// preparation that Settings can start explicitly in the background.
    func acquireWhisperRuntime(
        descriptor requestedDescriptor: ModelDescriptor? = nil,
        workloadClass: ResourceWorkloadClass = .userInitiated,
        progress: @escaping @MainActor (String) -> Void,
        preparationProgress: WhisperPreparationObserver? = nil
    ) async throws -> WhisperRuntimeLease {
        let descriptor = requestedDescriptor ?? Self.preferredWhisperDescriptor()
        modelIdleReleaseScheduler.cancel(.quality)
        if let runtime = try residentWhisperRuntime(descriptorID: descriptor.id) {
            return runtime
        }
        try await admitModelRuntimeLoad(.qualitySpeech)

        let prepared = try await preparedWhisperModel(
            descriptor,
            workloadClass: workloadClass,
            observer: preparationProgress)
        progress(
            descriptor.id == ModelCatalog.cohereTranscribe2.id
                ? L10n.text("Loading Cohere Transcribe 2.0…")
                : L10n.text("Loading Whisper…"))

        if let runtime = try residentWhisperRuntime(descriptorID: descriptor.id) {
            return runtime
        }
        if let active = whisperRuntimeLoad {
            guard active.descriptorID == descriptor.id else {
                throw WhisperRuntimeError.variantInUse
            }
            return try await finishWhisperRuntimeLoad(active)
        }
        if whisper != nil, !releaseWhisper() {
            throw WhisperRuntimeError.variantInUse
        }

        guard let ticket = try await beginAdmittedModelRuntimeLoad(
            .qualitySpeech
        ) else {
            throw WhisperRuntimeError.inconsistentResidency
        }
        let telemetry = workloadTelemetry
        let task = Task<QualitySpeechEngine, Error> { @MainActor in
            try await telemetry.measure(
                ResourceWorkloadDescriptor(
                    workloadClass: workloadClass,
                    kind: .qualityTranscription,
                    operation: .load)
            ) {
                switch prepared {
                case .whisper(let model):
                    return .whisper(try await WhisperEngine.loadPrepared(model))
                case .cohereTranscribe2(let model):
                    return .cohereTranscribe2(
                        try await CohereTranscribe2Engine.loadPrepared(model))
                }
            }
        }
        let load = WhisperRuntimeLoad(
            generation: UUID(),
            descriptorID: descriptor.id,
            ticket: ticket,
            task: task)
        whisperRuntimeLoad = load
        return try await finishWhisperRuntimeLoad(load)
    }

    @discardableResult
    func finishWhisperRuntime(_ runtime: WhisperRuntimeLease) -> Bool {
        modelResidencyLedger.finishUse(runtime.residency)
    }

    /// Starts app-scoped verification and downloads only missing/corrupt
    /// artifacts. Closing Settings does not cancel it; a later Refine joins
    /// the exact same task.
    func prepareWhisperVariant(_ id: String) {
        guard let descriptor = Self.whisperDescriptor(id),
              !whisperPreparationState.isPreparing
        else { return }
        whisperBackgroundPreparation = Task { @MainActor [weak self] in
            guard let self else { return }
            defer { self.whisperBackgroundPreparation = nil }
            _ = try? await self.preparedWhisperModel(
                descriptor,
                workloadClass: .userInitiated,
                observer: nil)
        }
    }

    static func preferredWhisperDescriptor(defaults: UserDefaults = .standard) -> ModelDescriptor {
        if let stored = defaults.string(forKey: qualityModelPreferenceKey),
           let descriptor = whisperDescriptor(stored) {
            return descriptor
        }
        return defaults.bool(forKey: "whisperCompact")
            ? ModelCatalog.whisperLargeV3_626MB
            : ModelCatalog.whisperLargeV3Turbo
    }

    static func qualityProviderID(for descriptor: ModelDescriptor) -> String {
        descriptor.id == ModelCatalog.cohereTranscribe2.id
            ? "fluidaudio/cohere-transcribe-2.0"
            : "whisperkit/coreml"
    }

    static func qualityDisplayName(for descriptor: ModelDescriptor) -> String {
        descriptor.id == ModelCatalog.cohereTranscribe2.id
            ? "Cohere Transcribe 2.0"
            : "Whisper"
    }

    static var compactQualityModelID: String {
        ModelCatalog.whisperLargeV3_626MB.id
    }

    static func activeQualityModelID(
        storedID: String,
        whisperCompact: Bool,
        variants: [WhisperVariant]
    ) -> String {
        if !storedID.isEmpty, variants.contains(where: { $0.id == storedID }) {
            return storedID
        }
        return whisperCompact
            ? ModelCatalog.whisperLargeV3_626MB.id
            : ModelCatalog.whisperLargeV3Turbo.id
    }

    func whisperVariants() async -> [WhisperVariant] {
        let forcedMissing = ProcessInfo.processInfo.arguments.contains("-use-temp-store")
        if forcedMissing {
            return [
                Self.whisperVariant(
                    ModelCatalog.whisperLargeV3Turbo,
                    kind: .turbo,
                    downloaded: false),
                Self.whisperVariant(
                    ModelCatalog.whisperLargeV3_626MB,
                    kind: .compact,
                    downloaded: false),
                Self.whisperVariant(
                    ModelCatalog.cohereTranscribe2,
                    kind: .cohere2,
                    downloaded: false)
            ]
        }
        async let tokenizer = modelLifecycle.installation(
            for: ModelCatalog.whisperTokenizer)
        async let turbo = modelLifecycle.installation(
            for: ModelCatalog.whisperLargeV3Turbo)
        async let compact = modelLifecycle.installation(
            for: ModelCatalog.whisperLargeV3_626MB)
        async let cohere = modelLifecycle.installation(
            for: ModelCatalog.cohereTranscribe2)
        let (tokenizerInstallation, turboInstallation, compactInstallation, cohereInstallation) =
            await (tokenizer, turbo, compact, cohere)
        let tokenizerReady = tokenizerInstallation != nil
        return [
            Self.whisperVariant(
                ModelCatalog.whisperLargeV3Turbo,
                kind: .turbo,
                downloaded: tokenizerReady && turboInstallation != nil),
            Self.whisperVariant(
                ModelCatalog.whisperLargeV3_626MB,
                kind: .compact,
                downloaded: tokenizerReady && compactInstallation != nil),
            Self.whisperVariant(
                ModelCatalog.cohereTranscribe2,
                kind: .cohere2,
                downloaded: cohereInstallation != nil)
        ]
    }

    func deleteWhisperVariant(_ id: String) async {
        guard let descriptor = Self.whisperDescriptor(id) else { return }
        if case .preparing(let activeID, _, _, _) = whisperPreparationState,
            activeID == id { return }
        if whisperRuntimeLoad?.descriptorID == id { return }
        if whisperVariantID == id, !releaseWhisper() { return }
        if whisperPreparedModel?.descriptorID == id {
            whisperPreparedModel = nil
        }
        try? await modelLifecycle.remove(descriptor)
        switch whisperPreparationState {
        case .ready(let variantID) where variantID == id:
            whisperPreparationState = .idle
        case .failed(let variantID, _) where variantID == id:
            whisperPreparationState = .idle
        default:
            break
        }
    }

    /// Drops the loaded runtime but never removes the verified files.
    @discardableResult
    func releaseWhisper() -> Bool {
        guard whisperRuntimeLoad == nil else { return false }
        guard whisper != nil else {
            return modelResidencyLedger.record(for: .qualitySpeech).status == .unloaded
        }
        guard let ticket = modelResidencyLedger.beginRelease(.qualitySpeech) else {
            return false
        }
        let retainedRuntime = whisper
        let retainedVariantID = whisperVariantID
        let span = workloadTelemetry.begin(ResourceWorkloadDescriptor(
            workloadClass: .maintenance,
            kind: .qualityTranscription,
            operation: .release))
        whisper = nil
        whisperVariantID = nil
        workloadTelemetry.finish(span, outcome: .completed)
        guard modelResidencyLedger.finishRelease(ticket) else {
            whisper = retainedRuntime
            whisperVariantID = retainedVariantID
            _ = modelResidencyLedger.cancelRelease(ticket)
            return false
        }
        return true
    }

    func scheduleWhisperRelease() {
        modelIdleReleaseScheduler.schedule(.quality, profile: modelMemoryPreferences.profile) { [weak self] in
            _ = self?.releaseWhisper()
        }
    }

    private func finishWhisperRuntimeLoad(
        _ load: WhisperRuntimeLoad
    ) async throws -> WhisperRuntimeLease {
        do {
            let engine = try await load.task.value
            guard whisperRuntimeLoad?.generation == load.generation else {
                guard let runtime = try residentWhisperRuntime(
                    descriptorID: load.descriptorID)
                else {
                    throw CancellationError()
                }
                return runtime
            }
            try await admitModelRuntimeLoad(.qualitySpeech)
            guard whisperRuntimeLoad?.generation == load.generation else {
                guard let runtime = try residentWhisperRuntime(
                    descriptorID: load.descriptorID)
                else {
                    throw CancellationError()
                }
                return runtime
            }
            guard modelResidencyLedger.finishLoad(
                load.ticket,
                measuredFootprintBytes: nil)
            else {
                whisperRuntimeLoad = nil
                _ = modelResidencyLedger.failLoad(load.ticket)
                throw WhisperRuntimeError.inconsistentResidency
            }
            whisperRuntimeLoad = nil
            whisper = engine
            whisperVariantID = load.descriptorID
            guard let runtime = try residentWhisperRuntime(
                descriptorID: load.descriptorID)
            else {
                _ = releaseWhisper()
                throw WhisperRuntimeError.inconsistentResidency
            }
            return runtime
        } catch {
            if whisperRuntimeLoad?.generation == load.generation {
                whisperRuntimeLoad = nil
                _ = modelResidencyLedger.failLoad(load.ticket)
            }
            throw error
        }
    }

    private func residentWhisperRuntime(
        descriptorID: String
    ) throws -> WhisperRuntimeLease? {
        guard let whisper, whisperVariantID == descriptorID else { return nil }
        guard let residency = modelResidencyLedger.beginUse(.qualitySpeech) else {
            throw WhisperRuntimeError.inconsistentResidency
        }
        return WhisperRuntimeLease(
            engine: whisper,
            descriptorID: descriptorID,
            residency: residency)
    }
}

extension AppServices {
    private func preparedWhisperModel(
        _ descriptor: ModelDescriptor,
        workloadClass: ResourceWorkloadClass,
        observer: WhisperPreparationObserver?
    ) async throws -> PreparedQualitySpeechModel {
        if let whisperPreparedModel,
            whisperPreparedModel.descriptorID == descriptor.id {
            return whisperPreparedModel
        }
        let observerID = observer.map { observer in
            let id = UUID()
            whisperProgressObservers[id] = observer
            if case .preparing(
                let variantID,
                let size,
                let percent,
                let isDownloading) = whisperPreparationState,
                variantID == descriptor.id {
                observer(size, percent, isDownloading)
            }
            return id
        }
        defer {
            if let observerID { whisperProgressObservers[observerID] = nil }
        }

        while let active = whisperPreparation,
              active.descriptorID != descriptor.id {
            _ = try? await finishWhisperPreparation(active)
        }
        if let active = whisperPreparation {
            return try await finishWhisperPreparation(active)
        }

        let generation = UUID()
        let size = Self.whisperSizeLabel(descriptor)
        whisperPreparationState = .preparing(
            variantID: descriptor.id,
            size: size,
            percent: 0,
            isDownloading: false)
        for observer in whisperProgressObservers.values {
            observer(size, 0, false)
        }
        let task = makeWhisperPreparationTask(
            descriptor,
            workloadClass: workloadClass,
            size: size)
        let preparation = WhisperPreparation(
            generation: generation,
            descriptorID: descriptor.id,
            task: task)
        whisperPreparation = preparation
        return try await finishWhisperPreparation(preparation)
    }

    private func makeWhisperPreparationTask(
        _ descriptor: ModelDescriptor,
        workloadClass: ResourceWorkloadClass,
        size: String
    ) -> Task<PreparedQualitySpeechModel, Error> {
        let telemetry = workloadTelemetry
        let store = modelStore
        return Task { [weak self] in
            try await telemetry.measure(ResourceWorkloadDescriptor(
                workloadClass: workloadClass,
                kind: .qualityTranscription,
                operation: .prepare)
            ) {
                if descriptor.id == ModelCatalog.cohereTranscribe2.id {
                    let prepared = try await CohereTranscribe2Engine.prepare(
                        store: store,
                        descriptor: descriptor
                    ) { update in
                        let percent = min(100, max(0, Int(update.fraction * 100)))
                        Task { @MainActor in
                            self?.reportWhisperProgress(
                                descriptorID: descriptor.id,
                                size: size,
                                percent: percent,
                                isDownloading: update.isDownloading)
                        }
                    }
                    return .cohereTranscribe2(prepared)
                }
                let prepared = try await WhisperEngine.prepare(
                    store: store,
                    descriptor: descriptor
                ) { update in
                    let percent = min(100, max(0, Int(update.fraction * 100)))
                    Task { @MainActor in
                        self?.reportWhisperProgress(
                            descriptorID: descriptor.id,
                            size: size,
                            percent: percent,
                            isDownloading: update.isDownloading)
                    }
                }
                return .whisper(prepared)
            }
        }
    }

    private func finishWhisperPreparation(
        _ preparation: WhisperPreparation
    ) async throws -> PreparedQualitySpeechModel {
        do {
            let prepared = try await preparation.task.value
            if whisperPreparation?.generation == preparation.generation {
                whisperPreparation = nil
                whisperPreparedModel = prepared
                whisperPreparationState = .ready(variantID: preparation.descriptorID)
            }
            return prepared
        } catch {
            if whisperPreparation?.generation == preparation.generation {
                whisperPreparation = nil
                whisperPreparationState = error is CancellationError
                    ? .idle
                    : .failed(
                        variantID: preparation.descriptorID,
                        message: error.localizedDescription)
            }
            throw error
        }
    }

    private func reportWhisperProgress(
        descriptorID: String,
        size: String,
        percent: Int,
        isDownloading: Bool
    ) {
        guard whisperPreparation?.descriptorID == descriptorID else { return }
        whisperPreparationState = .preparing(
            variantID: descriptorID,
            size: size,
            percent: percent,
            isDownloading: isDownloading)
        for observer in whisperProgressObservers.values {
            observer(size, percent, isDownloading)
        }
    }

    private static func whisperDescriptor(_ id: String) -> ModelDescriptor? {
        switch id {
        case ModelCatalog.whisperLargeV3Turbo.id:
            ModelCatalog.whisperLargeV3Turbo
        case ModelCatalog.whisperLargeV3_626MB.id:
            ModelCatalog.whisperLargeV3_626MB
        case ModelCatalog.cohereTranscribe2.id:
            ModelCatalog.cohereTranscribe2
        default:
            nil
        }
    }

    private static func whisperSizeLabel(_ descriptor: ModelDescriptor) -> String {
        switch descriptor.id {
        case ModelCatalog.whisperLargeV3_626MB.id: "626 MB"
        case ModelCatalog.cohereTranscribe2.id: "4.3 GB"
        default: "1.6 GB"
        }
    }

    private static func whisperVariant(
        _ descriptor: ModelDescriptor,
        kind: WhisperVariantKind,
        downloaded: Bool
    ) -> WhisperVariant {
        return WhisperVariant(
            id: descriptor.id,
            kind: kind,
            downloaded: downloaded,
            bytes: Int64(descriptor.totalSizeBytes),
            minimumRAMGB: descriptor.minimumRAMGB)
    }
}

private enum WhisperRuntimeError: Error {
    case inconsistentResidency
    case variantInUse
}
