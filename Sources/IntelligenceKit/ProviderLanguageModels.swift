import Foundation
import PortavozCore

#if canImport(FoundationModels) && compiler(>=6.4)
import FoundationModels

/// Explicit egress metadata required by `PortavozOpenAICompatibleLanguageModel`.
/// No field carries a default so callers must bind purpose, classification, and
/// consent explicitly before any session is constructed.
@available(macOS 27.0, iOS 27.0, *)
public struct OpenAICompatibleEgressContext: Equatable, Sendable {
    public let operation: DataEgressOperation
    public let dataClassification: DataEgressClassification
    public let consentSource: DataEgressConsentSource
    public let meetingID: MeetingID?
    public let providerDisclosure: DataEgressProviderDisclosure

    public init(
        operation: DataEgressOperation,
        dataClassification: DataEgressClassification,
        consentSource: DataEgressConsentSource,
        meetingID: MeetingID?,
        providerDisclosure: DataEgressProviderDisclosure
    ) {
        self.operation = operation
        self.dataClassification = dataClassification
        self.consentSource = consentSource
        self.meetingID = meetingID
        self.providerDisclosure = providerDisclosure
    }

    /// Fails closed unless the requested session purpose matches the declared
    /// egress operation, data classification, consent source, and destination scope.
    public func validate(
        for purpose: LanguageModelSessionPurpose,
        destination: DataEgressDestination? = nil
    ) throws {
        switch purpose {
        case .summaryGeneration:
            guard operation == .summaryGeneration,
                  dataClassification == .meetingSummaryMaterial,
                  meetingID != nil,
                  consentSource == .summaryEngineSettings
                    || consentSource == .explicitSummaryProvider
            else {
                throw DataEgressGatewayError.invalidMetadata(
                    "Summary sessions require summaryGeneration egress, "
                    + "meetingSummaryMaterial, meetingID, and summary consent")
            }
        case .companionKnowledgeAnswer:
            guard operation == .companionKnowledgeAnswer,
                  dataClassification == .meetingQuestionOnly,
                  consentSource == .companionBYOKSettings
                    || consentSource == .explicitCompanionClient,
                  consentSource != .companionBYOKSettings || meetingID != nil
            else {
                throw DataEgressGatewayError.invalidMetadata(
                    "Companion knowledge sessions require companionKnowledgeAnswer egress, "
                    + "meetingQuestionOnly, and Companion consent")
            }
        case .askAnswerGeneration:
            guard operation == .askAnswerGeneration,
                  dataClassification == .meetingAnswerMaterial,
                  consentSource == .summaryEngineSettings,
                  destination?.scope != .remote
            else {
                throw DataEgressGatewayError.invalidMetadata(
                    "Ask sessions require loopback askAnswerGeneration egress, "
                    + "meetingAnswerMaterial, and local-engine consent")
            }
        case .askWebAnswerGeneration:
            guard operation == .askAnswerGeneration,
                  dataClassification == .publicWebAnswerMaterial,
                  consentSource == .summaryEngineSettings,
                  destination?.scope != .remote
            else {
                throw DataEgressGatewayError.invalidMetadata(
                    "Web Ask sessions require loopback askAnswerGeneration egress, "
                    + "publicWebAnswerMaterial, and local-engine consent")
            }
        case .companionClassification,
             .titleSuggestion,
             .chapterTitling,
             .briefSynthesis,
             .meetingTypeDetection,
             .objectiveCheck,
             .speakerNaming:
            throw DataEgressGatewayError.invalidMetadata(
                "Purpose \(purpose.rawValue) is not admitted for OpenAI-compatible egress")
        }
    }
}

/// Shared transcript extraction and response preparation for custom
/// `LanguageModelExecutor` adapters.
@available(macOS 27.0, iOS 27.0, *)
enum TranscriptPromptCodec {
    struct ExtractedPrompt: Sendable {
        let system: String
        let user: String
    }

    static func extract(
        from request: LanguageModelExecutorGenerationRequest
    ) throws -> ExtractedPrompt {
        var systemParts: [String] = []
        var userParts: [String] = []

        for entry in request.transcript {
            switch entry {
            case .instructions(let instructions):
                let rendered = try renderSegments(instructions.segments, in: entry)
                if !rendered.isEmpty { systemParts.append(rendered) }
            case .prompt(let prompt):
                let rendered = try renderSegments(prompt.segments, in: entry)
                if !rendered.isEmpty { userParts.append(rendered) }
            case .response(let response):
                let rendered = try renderSegments(response.segments, in: entry)
                if !rendered.isEmpty { userParts.append("Assistant: \(rendered)") }
            case .toolCalls, .toolOutput, .reasoning:
                throw LanguageModelError.unsupportedTranscriptContent(
                    .init(
                        unsupportedContent: [entry],
                        debugDescription: "Transcript entry is not supported by this provider"))
            @unknown default:
                throw LanguageModelError.unsupportedTranscriptContent(
                    .init(
                        unsupportedContent: [entry],
                        debugDescription: "Unknown transcript entry is not supported by this provider"))
            }
        }

        if let schema = request.schema {
            if request.contextOptions.includeSchemaInPrompt != false,
               let data = try? JSONEncoder().encode(schema),
               let schemaJSON = String(data: data, encoding: .utf8) {
                systemParts.append(
                    "Respond with ONLY a single valid JSON object conforming to this JSON Schema. "
                    + "No markdown fences, no commentary.\nSchema:\n\(schemaJSON)")
            } else {
                systemParts.append(
                    "Respond with ONLY a single valid JSON object matching the required schema. "
                    + "No markdown fences, no commentary.")
            }
        }

        return ExtractedPrompt(
            system: systemParts.joined(separator: "\n\n"),
            user: userParts.joined(separator: "\n\n"))
    }

    static func prepareResponse(_ raw: String, expectsSchema: Bool) throws -> String {
        guard let visible = ReasoningEnvelope.visibleText(raw) else {
            throw SummaryGenerationError.reasoningUnfinished
        }
        guard expectsSchema else { return visible }
        let cleaned = stripCodeFences(visible)
        guard let data = cleaned.data(using: .utf8),
              (try? JSONSerialization.jsonObject(with: data)) != nil
        else {
            throw SummaryGenerationError.invalidJSONShape(
                characterCount: cleaned.count,
                unterminated: !cleaned.hasSuffix("}"),
                decoderReason: "invalidJSON")
        }
        return cleaned
    }

    static func estimatedTokenCount(_ text: String) -> Int {
        guard !text.isEmpty else { return 0 }
        return max(1, text.utf8.count / 4)
    }

    private static func renderSegments(
        _ segments: [Transcript.Segment],
        in entry: Transcript.Entry
    ) throws -> String {
        var parts: [String] = []
        for segment in segments {
            switch segment {
            case .text(let text):
                parts.append(text.content)
            case .structure(let structured):
                parts.append(structured.content.jsonString)
            case .attachment:
                throw LanguageModelError.unsupportedTranscriptContent(
                    .init(
                        unsupportedContent: [entry],
                        debugDescription: "Attachment segments are not supported by this provider"))
            @unknown default:
                throw LanguageModelError.unsupportedTranscriptContent(
                    .init(
                        unsupportedContent: [entry],
                        debugDescription: "Unknown transcript segment is not supported by this provider"))
            }
        }
        return parts.joined(separator: "\n")
    }

    private static func stripCodeFences(_ text: String) -> String {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmed.hasPrefix("```") else { return trimmed }
        let withoutOpeningFence: Substring
        if let newline = trimmed.firstIndex(of: "\n") {
            withoutOpeningFence = trimmed[trimmed.index(after: newline)...]
        } else {
            withoutOpeningFence = trimmed.dropFirst(3)
        }
        var body = String(withoutOpeningFence)
            .trimmingCharacters(in: .whitespacesAndNewlines)
        if body.hasSuffix("```") {
            body.removeLast(3)
            body = body.trimmingCharacters(in: .whitespacesAndNewlines)
        }
        return body
    }
}

/// Embedded MLX `LanguageModel` adapter backed solely by `MLXSummaryRuntimeClient`
/// so `mlx-swift-lm` stays at `traits: []`.
@available(macOS 27.0, iOS 27.0, *)
public struct PortavozMLXLanguageModel: LanguageModel {
    public typealias Executor = PortavozMLXLanguageModelExecutor

    public let modelDirectory: URL
    public let modelID: String
    public let runtime: any MLXSummaryRuntimeClient

    public init(
        modelDirectory: URL,
        modelID: String = MLXSummaryProvider.defaultModelID,
        runtime: any MLXSummaryRuntimeClient
    ) {
        self.modelDirectory = modelDirectory
        self.modelID = modelID
        self.runtime = runtime
    }

    public var capabilities: LanguageModelCapabilities {
        LanguageModelCapabilities([.guidedGeneration])
    }

    public var executorConfiguration: PortavozMLXLanguageModelExecutor.Configuration {
        .init(modelID: modelID, modelDirectoryPath: modelDirectory.path)
    }
}

@available(macOS 27.0, iOS 27.0, *)
public struct PortavozMLXLanguageModelExecutor: LanguageModelExecutor {
    public typealias Model = PortavozMLXLanguageModel

    public struct Configuration: Hashable, Sendable {
        public let modelID: String
        public let modelDirectoryPath: String

        public init(modelID: String, modelDirectoryPath: String) {
            self.modelID = modelID
            self.modelDirectoryPath = modelDirectoryPath
        }
    }

    public let configuration: Configuration

    public init(configuration: Configuration) throws {
        self.configuration = configuration
    }

    public func prewarm(model: PortavozMLXLanguageModel, transcript: Transcript) {}

    public func respond(
        to request: LanguageModelExecutorGenerationRequest,
        model: PortavozMLXLanguageModel,
        streamingInto channel: LanguageModelExecutorGenerationChannel
    ) async throws {
        let prompt = try TranscriptPromptCodec.extract(from: request)
        let tuning = request.generationOptions.maximumResponseTokens.map {
            MLXGenerationTuning.freeText(maxTokens: $0)
        } ?? .general
        let raw = try await model.runtime.respond(
            system: prompt.system,
            user: prompt.user,
            directory: model.modelDirectory,
            tuning: tuning)
        try Task.checkCancellation()
        let output = try TranscriptPromptCodec.prepareResponse(
            raw,
            expectsSchema: request.schema != nil)
        await channel.send(
            .response(
                action: .appendText(
                    output,
                    tokenCount: TranscriptPromptCodec.estimatedTokenCount(output))))
    }
}

/// OpenAI-compatible `LanguageModel` adapter that routes every request through
/// `DataEgressGateway` with non-secret executor configuration.
@available(macOS 27.0, iOS 27.0, *)
public struct PortavozOpenAICompatibleLanguageModel: LanguageModel {
    public typealias Executor = OpenAICompatibleLanguageModelExecutor

    public let endpoint: URL
    public let model: String
    fileprivate let apiKey: String
    public let gateway: any DataEgressGateway
    public let egressContext: OpenAICompatibleEgressContext
    public let timeoutInterval: TimeInterval
    public let variantCache: OpenAICompatibleRequestVariantCache

    init(
        endpoint: URL,
        model: String,
        apiKey: String,
        gateway: any DataEgressGateway,
        egressContext: OpenAICompatibleEgressContext,
        timeoutInterval: TimeInterval = OpenAICompatibleSummaryClient.defaultRequestTimeout,
        variantCache: OpenAICompatibleRequestVariantCache = .shared
    ) {
        self.endpoint = endpoint
        self.model = model
        self.apiKey = apiKey
        self.gateway = gateway
        self.egressContext = egressContext
        self.timeoutInterval = max(5, timeoutInterval)
        self.variantCache = variantCache
    }

    public var capabilities: LanguageModelCapabilities {
        LanguageModelCapabilities([.guidedGeneration])
    }

    public var executorConfiguration: OpenAICompatibleLanguageModelExecutor.Configuration {
        .init(
            endpointHost: endpoint.host?.lowercased() ?? "",
            model: model)
    }
}

@available(macOS 27.0, iOS 27.0, *)
public struct OpenAICompatibleLanguageModelExecutor: LanguageModelExecutor {
    public typealias Model = PortavozOpenAICompatibleLanguageModel

    public struct Configuration: Hashable, Sendable {
        public let endpointHost: String
        public let model: String

        public init(endpointHost: String, model: String) {
            self.endpointHost = endpointHost
            self.model = model
        }
    }

    public let configuration: Configuration

    public init(configuration: Configuration) throws {
        self.configuration = configuration
    }

    public func prewarm(model: PortavozOpenAICompatibleLanguageModel, transcript: Transcript) {}

    public func respond(
        to request: LanguageModelExecutorGenerationRequest,
        model: PortavozOpenAICompatibleLanguageModel,
        streamingInto channel: LanguageModelExecutorGenerationChannel
    ) async throws {
        let prompt = try TranscriptPromptCodec.extract(from: request)
        let response = try await performChatCompletion(
            prompt: prompt,
            model: model,
            maxTokens: request.generationOptions.maximumResponseTokens,
            requestedTemperature: request.generationOptions.temperature)
        if !(200..<300).contains(response.statusCode),
           OpenAICompatibleChatCodec.exceedsContext(response.data) {
            throw SummaryGenerationError.contextOverflow
        }
        if request.schema != nil,
           OpenAICompatibleChatCodec.stoppedAtTokenLimit(response.data) {
            throw SummaryGenerationError.truncated
        }
        let raw = try OpenAICompatibleChatCodec.responseContent(
            data: response.data,
            statusCode: response.statusCode)
        try Task.checkCancellation()
        let output = try TranscriptPromptCodec.prepareResponse(
            raw,
            expectsSchema: request.schema != nil)
        await channel.send(
            .response(
                action: .appendText(
                    output,
                    tokenCount: TranscriptPromptCodec.estimatedTokenCount(output))))
    }

    private func verifiedMetadata(
        for model: PortavozOpenAICompatibleLanguageModel
    ) throws -> DataEgressRequest {
        let destination = DataEgressDestination(
            url: model.endpoint.appendingPathComponent("chat/completions"))
        let expectedProviderID = model.endpoint.host ?? "BYOK"
        let declaredProviderID = model.egressContext.providerDisclosure.providerID
            .trimmingCharacters(in: .whitespacesAndNewlines)
        let declaredModelID = model.egressContext.providerDisclosure.modelID?
            .trimmingCharacters(in: .whitespacesAndNewlines)
        let trimmedModel = model.model.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !declaredProviderID.isEmpty,
              declaredProviderID.caseInsensitiveCompare(expectedProviderID) == .orderedSame,
              let declaredModelID,
              !declaredModelID.isEmpty,
              declaredModelID == trimmedModel
        else {
            throw DataEgressGatewayError.invalidMetadata(
                "provider disclosure does not match the request endpoint and model")
        }
        return DataEgressRequest(
            operation: model.egressContext.operation,
            destination: destination,
            dataClassification: model.egressContext.dataClassification,
            meetingID: model.egressContext.meetingID,
            consentSource: model.egressContext.consentSource,
            providerDisclosure: DataEgressProviderDisclosure(
                providerID: expectedProviderID,
                modelID: model.model))
    }

    private func performChatCompletion(
        prompt: TranscriptPromptCodec.ExtractedPrompt,
        model: PortavozOpenAICompatibleLanguageModel,
        maxTokens: Int?,
        requestedTemperature: Double?
    ) async throws -> DataEgressResponse {
        let metadata = try verifiedMetadata(for: model)
        let initialVariant = model.variantCache.variant(
            for: model.endpoint,
            model: model.model)
        let initialRequest = try OpenAICompatibleChatCodec.urlRequest(
            endpoint: model.endpoint,
            model: model.model,
            apiKey: model.apiKey,
            system: prompt.system,
            user: prompt.user,
            temperature: initialVariant.omitsTemperature ? nil : (requestedTemperature ?? 0.0),
            maxTokens: maxTokens,
            tokenLimitField: initialVariant.tokenLimitField,
            timeoutInterval: model.timeoutInterval)
        let response = try await model.gateway.perform(initialRequest, metadata: metadata)
        guard let retryVariant = OpenAICompatibleChatCodec.unsupportedParameterRetryVariant(
            statusCode: response.statusCode,
            data: response.data,
            current: initialVariant
        ) else {
            return response
        }
        let retryRequest = try OpenAICompatibleChatCodec.urlRequest(
            endpoint: model.endpoint,
            model: model.model,
            apiKey: model.apiKey,
            system: prompt.system,
            user: prompt.user,
            temperature: retryVariant.omitsTemperature ? nil : (requestedTemperature ?? 0.0),
            maxTokens: maxTokens,
            tokenLimitField: retryVariant.tokenLimitField,
            timeoutInterval: model.timeoutInterval)
        let retryResponse = try await model.gateway.perform(retryRequest, metadata: metadata)
        if OpenAICompatibleChatCodec.isCompletion(retryResponse) {
            let known = model.variantCache.variant(for: model.endpoint, model: model.model)
            let proven = OpenAICompatibleRequestVariant(
                tokenLimitField: maxTokens == nil
                    ? known.tokenLimitField
                    : retryVariant.tokenLimitField,
                omitsTemperature: retryVariant.omitsTemperature)
            model.variantCache.remember(proven, for: model.endpoint, model: model.model)
        }
        return retryResponse
    }
}
#endif
