import Foundation

/// Typed summary-generation failures, so telemetry classifies by case instead
/// of by message text. Descriptions stay content-free: never model output.
public enum SummaryGenerationError: Error, Equatable, Sendable, LocalizedError {
    /// The model kept repeating the same phrase and generation was aborted.
    case repetitionLoop
    /// Generation stopped at the output-token cap, so the answer is incomplete.
    case truncated
    /// The answer was not the expected JSON summary shape.
    case invalidJSONShape(characterCount: Int, unterminated: Bool, decoderReason: String)
    /// A reasoning block never closed, so there was no visible answer.
    case reasoningUnfinished
    /// The material still exceeded the model's context after condensing.
    case contextOverflow

    public var errorDescription: String? {
        let reason = switch self {
        case .repetitionLoop:
            "repetition loop detected during generation"
        case .truncated:
            "the model reached its output limit before finishing the summary"
        case .invalidJSONShape(let count, let unterminated, let decoderReason):
            "model did not return the expected JSON shape "
                + "(\(count) characters\(unterminated ? ", unterminated" : ""), decoder: \(decoderReason))"
        case .reasoningUnfinished:
            "the model's reasoning never finished, so it returned no summary"
        case .contextOverflow:
            "the transcript is still too long for the model's context after condensing"
        }
        return "summary provider failed: \(reason)"
    }
}
