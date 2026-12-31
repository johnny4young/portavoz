import Foundation
import PortavozCore

#if canImport(FoundationModels)
import FoundationModels

/// Logical feature purpose bound to every `LanguageModelSession` creation so
/// egress-backed providers can fail closed before constructing a session.
@available(macOS 26.0, iOS 26.0, *)
public enum LanguageModelSessionPurpose: String, CaseIterable, Equatable, Sendable {
    case summaryGeneration = "summary-generation"
    case companionKnowledgeAnswer = "companion-knowledge-answer"
    case askAnswerGeneration = "ask-answer-generation"
    case askWebAnswerGeneration = "ask-web-answer-generation"
    case companionClassification = "companion-classification"
    case titleSuggestion = "title-suggestion"
    case chapterTitling = "chapter-titling"
    case briefSynthesis = "brief-synthesis"
    case meetingTypeDetection = "meeting-type-detection"
    case objectiveCheck = "objective-check"
    case speakerNaming = "speaker-naming"
}

/// Cross-SDK classification of language-model failures so callers recover
/// identically on macOS 26 and macOS 27 without referencing deprecated cases
/// inside macOS 27 availability scopes.
@available(macOS 26.0, iOS 26.0, *)
public enum LanguageModelFailureKind: Equatable, Sendable {
    case contextWindowExceeded
    case decodingOrGuideFailure
    case other

    public static func classify(_ error: any Error) -> LanguageModelFailureKind {
        if error is CancellationError { return .other }
        if let summaryError = error as? SummaryGenerationError {
            return classifySummaryError(summaryError)
        }
        #if compiler(>=6.4)
        if #available(macOS 27.0, iOS 27.0, *) {
            if let modelError = error as? LanguageModelError {
                return classifyModelError(modelError)
            }
            if error is GeneratedContent.ParsingError {
                return .decodingOrGuideFailure
            }
            return .other
        }
        #endif
        return classifyLegacyGenerationError(error)
    }

    private static func classifySummaryError(
        _ error: SummaryGenerationError
    ) -> LanguageModelFailureKind {
        switch error {
        case .contextOverflow:
            .contextWindowExceeded
        case .invalidJSONShape, .reasoningUnfinished, .truncated:
            .decodingOrGuideFailure
        case .repetitionLoop:
            .other
        }
    }

    #if compiler(>=6.4)
    @available(macOS 27.0, iOS 27.0, *)
    private static func classifyModelError(
        _ error: LanguageModelError
    ) -> LanguageModelFailureKind {
        switch error {
        case .contextSizeExceeded:
            .contextWindowExceeded
        case .unsupportedGenerationGuide, .unsupportedCapability:
            .decodingOrGuideFailure
        default:
            .other
        }
    }
    #endif

    // Kept outside macOS 27 availability so newer SDK checks stay warning-free.
    #if compiler(>=6.4)
    @available(macOS, introduced: 26.0, obsoleted: 27.0)
    @available(iOS, introduced: 26.0, obsoleted: 27.0)
    #endif
    private static func classifyLegacyGenerationError(
        _ error: any Error
    ) -> LanguageModelFailureKind {
        guard let generationError = error as? LanguageModelSession.GenerationError else {
            return .other
        }
        switch generationError {
        case .exceededContextWindowSize:
            return .contextWindowExceeded
        case .decodingFailure, .unsupportedGuide:
            return .decodingOrGuideFailure
        default:
            return .other
        }
    }
}

/// Single boundary for creating `LanguageModelSession` instances, checking
/// provider availability, routing scheduler lanes, and recording provenance.
@available(macOS 26.0, iOS 26.0, *)
public struct LanguageModelSessionFactory: Sendable {
    public enum ExecutionLane: Equatable, Sendable {
        case appleANE
        case mlxGPU
        case unscheduled
    }

    public let lane: ExecutionLane
    public let providerID: String
    public let modelID: String?
    public let cardSourceLabel: String
    public let isOnDevice: Bool

    private let availabilityCheck: @Sendable ([String]) -> String?
    private let sessionBuilder: @Sendable (LanguageModelSessionPurpose, String?) throws -> LanguageModelSession

    public init(
        lane: ExecutionLane,
        providerID: String,
        modelID: String?,
        cardSourceLabel: String,
        isOnDevice: Bool,
        availabilityCheck: @escaping @Sendable ([String]) -> String? = { _ in nil },
        sessionBuilder: @escaping @Sendable (LanguageModelSessionPurpose, String?) throws -> LanguageModelSession
    ) {
        self.lane = lane
        self.providerID = providerID
        self.modelID = modelID
        // Remote providers can never stamp UI cards as on-device.
        if !isOnDevice, Self.isOnDeviceLabel(cardSourceLabel) {
            self.cardSourceLabel = Self.isOnDeviceLabel(providerID) ? "remote" : providerID
        } else {
            self.cardSourceLabel = cardSourceLabel
        }
        self.isOnDevice = isOnDevice
        self.availabilityCheck = availabilityCheck
        self.sessionBuilder = sessionBuilder
    }

    private static func isOnDeviceLabel(_ label: String) -> Bool {
        label.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() == "on-device"
    }

    /// Default system model factory backed by `SystemLanguageModel.default`
    /// on the ANE scheduler lane.
    public static let system = LanguageModelSessionFactory(
        lane: .appleANE,
        providerID: FoundationModelSummaryProvider.providerID,
        modelID: CompanionGenerationAttempt.foundationModelID,
        cardSourceLabel: "on-device",
        isOnDevice: true,
        availabilityCheck: { arguments in
            FoundationModelSummaryProvider.unavailabilityReason(arguments: arguments)
        },
        sessionBuilder: { _, instructions in
            LanguageModelSession(instructions: instructions)
        })

    public func unavailabilityReason(
        arguments: [String] = ProcessInfo.processInfo.arguments
    ) -> String? {
        availabilityCheck(arguments)
    }

    public func makeSession(
        purpose: LanguageModelSessionPurpose,
        instructions: String? = nil
    ) throws -> LanguageModelSession {
        try sessionBuilder(purpose, instructions)
    }

    public func run<T: Sendable>(
        _ priority: IntelligenceScheduler.Priority,
        key: String? = nil,
        operation: @Sendable () async throws -> T
    ) async throws -> T {
        switch lane {
        case .appleANE:
            return try await IntelligenceScheduler.shared.run(priority, key: key, operation: operation)
        case .mlxGPU:
            return try await IntelligenceScheduler.mlx.run(priority, key: key, operation: operation)
        case .unscheduled:
            try Task.checkCancellation()
            let value = try await operation()
            try Task.checkCancellation()
            return value
        }
    }

    #if compiler(>=6.4)
    /// Builds a factory backed by any macOS 27 `LanguageModel` implementation.
    @available(macOS 27.0, iOS 27.0, *)
    public static func custom<Model: LanguageModel>(
        model: Model,
        lane: ExecutionLane,
        providerID: String,
        modelID: String? = nil,
        cardSourceLabel: String? = nil,
        isOnDevice: Bool,
        availabilityCheck: @escaping @Sendable ([String]) -> String? = { _ in nil },
        purposeValidator: (@Sendable (LanguageModelSessionPurpose) throws -> Void)? = nil
    ) -> LanguageModelSessionFactory {
        let resolvedCardSource = cardSourceLabel ?? (isOnDevice ? "on-device" : providerID)
        return LanguageModelSessionFactory(
            lane: lane,
            providerID: providerID,
            modelID: modelID,
            cardSourceLabel: resolvedCardSource,
            isOnDevice: isOnDevice,
            availabilityCheck: availabilityCheck,
            sessionBuilder: { purpose, instructions in
                try purposeValidator?(purpose)
                return LanguageModelSession(
                    model: model,
                    instructions: instructions.map { Instructions($0) })
            })
    }

    /// Builds a factory backed by an embedded MLX model on the GPU lane.
    @available(macOS 27.0, iOS 27.0, *)
    public static func mlx(
        modelDirectory: URL,
        modelID: String = MLXSummaryProvider.defaultModelID,
        runtime: any MLXSummaryRuntimeClient
    ) -> LanguageModelSessionFactory {
        let providerID = MLXSummaryProvider.providerID(modelID: modelID)
        let model = PortavozMLXLanguageModel(
            modelDirectory: modelDirectory,
            modelID: modelID,
            runtime: runtime)
        return .custom(
            model: model,
            lane: .mlxGPU,
            providerID: providerID,
            modelID: modelID,
            cardSourceLabel: "mlx",
            isOnDevice: true)
    }

    /// Builds a factory backed by an OpenAI-compatible endpoint routed through
    /// `DataEgressGateway` with fail-closed purpose binding.
    /// Summary factories bind a single `meetingID` per instance.
    @available(macOS 27.0, iOS 27.0, *)
    public static func openAICompatible(
        endpoint: URL,
        model: String,
        apiKey: String,
        gateway: any DataEgressGateway,
        egressContext: OpenAICompatibleEgressContext,
        timeoutInterval: TimeInterval = OpenAICompatibleSummaryClient.defaultRequestTimeout,
        variantCache: OpenAICompatibleRequestVariantCache = .shared
    ) -> LanguageModelSessionFactory {
        let destination = DataEgressDestination(
            url: endpoint.appendingPathComponent("chat/completions"))
        let isLocal = destination.scope == .localDevice
        let providerID = endpoint.host ?? "BYOK"
        let languageModel = PortavozOpenAICompatibleLanguageModel(
            endpoint: endpoint,
            model: model,
            apiKey: apiKey,
            gateway: gateway,
            egressContext: egressContext,
            timeoutInterval: timeoutInterval,
            variantCache: variantCache)
        return .custom(
            model: languageModel,
            lane: .unscheduled,
            providerID: providerID,
            modelID: model,
            cardSourceLabel: providerID,
            isOnDevice: isLocal,
            purposeValidator: { purpose in
                try egressContext.validate(for: purpose, destination: destination)
            })
    }
    #endif
}
#endif
