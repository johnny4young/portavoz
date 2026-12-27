import Foundation
import IntelligenceKit
import PortavozCore

/// Content-free diagnostic category recorded on failed or cancelled summary
/// runs so support logs and run history identify why generation failed without
/// ever storing transcript or model output text. Raw values are persisted.
public enum SummaryGenerationFailureCategory: String, Equatable, Sendable {
    case cancelled
    /// Host pressure or a recording refused the model.
    case resourcesUnavailable = "resources_unavailable"
    case notPrepared = "not_prepared"
    case modelUnavailable = "model_unavailable"
    case providerUnavailable = "provider_unavailable"
    case timeout
    case repetitionLoop = "repetition_loop"
    case truncated
    case reasoningUnfinished = "reasoning_unfinished"
    case contextOverflow = "context_overflow"
    case unterminated
    case invalidJSONShape = "json_decode"
    case providerFailed = "provider_failed"
    /// The model runs on the provider's servers, so nothing was sent.
    case cloudModelRefused = "cloud_model_refused"
    case unknown

    /// A stopped or refused run is not a failure on any path, in history or logs.
    public var outcome: GenerationRunOutcome {
        switch self {
        case .cancelled, .resourcesUnavailable: .cancelled
        default: .failed
        }
    }

    /// The one mapping every summary path uses; it reads typed errors only.
    public static func classify(_ error: any Error) -> SummaryGenerationFailureCategory {
        switch error {
        case is CancellationError:
            return .cancelled
        case is any PostCaptureDeferrableError:
            return .resourcesUnavailable
        case let error as SummaryGenerationError:
            return classify(error)
        case let error as URLError:
            return classify(error)
        case DataEgressGatewayError.cloudModel:
            return .cloudModelRefused
        case DataEgressGatewayError.unverifiedLocalModel:
            return .providerFailed
        case is MLXSummaryRuntimeError:
            return .notPrepared
        case let error as IntelligenceError:
            if case .modelUnavailable = error { return .modelUnavailable }
            return .providerFailed
        default:
            return .unknown
        }
    }

    private static func classify(_ error: SummaryGenerationError) -> SummaryGenerationFailureCategory {
        switch error {
        case .repetitionLoop: .repetitionLoop
        case .truncated: .truncated
        case .invalidJSONShape(_, let unterminated, _): unterminated ? .unterminated : .invalidJSONShape
        case .reasoningUnfinished: .reasoningUnfinished
        case .contextOverflow: .contextOverflow
        }
    }

    private static func classify(_ error: URLError) -> SummaryGenerationFailureCategory {
        switch error.code {
        case .cancelled:
            .cancelled
        case .timedOut:
            .timeout
        case .cannotConnectToHost, .cannotFindHost, .notConnectedToInternet,
             .networkConnectionLost, .dnsLookupFailed:
            .providerUnavailable
        default:
            .providerFailed
        }
    }
}

/// Content-free failure observation emitted to the app's structured logger.
public struct SummaryGenerationFailureEvent: Equatable, Sendable {
    public let providerID: String
    public let modelID: String
    public let detail: SummaryDetail
    public let durationMilliseconds: Int
    public let category: SummaryGenerationFailureCategory

    public init(
        providerID: String,
        modelID: String,
        detail: SummaryDetail,
        durationMilliseconds: Int,
        category: SummaryGenerationFailureCategory
    ) {
        self.providerID = providerID
        self.modelID = modelID
        self.detail = detail
        self.durationMilliseconds = durationMilliseconds
        self.category = category
    }

    public init(
        providerID: String,
        modelID: String,
        detail: SummaryDetail,
        startedAt: Date,
        finishedAt: Date,
        category: SummaryGenerationFailureCategory
    ) {
        self.init(
            providerID: providerID,
            modelID: modelID,
            detail: detail,
            durationMilliseconds: max(0, Int((finishedAt.timeIntervalSince(startedAt) * 1_000).rounded())),
            category: category)
    }
}
