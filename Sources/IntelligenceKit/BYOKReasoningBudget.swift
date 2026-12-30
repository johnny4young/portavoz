import Foundation
import PortavozCore

extension OpenAICompatibleRequestVariant {
    /// True for the retry dialect with any cap, which has no further dialect to try.
    var isReasoningCompatible: Bool {
        tokenLimitField == .maxCompletionTokens && omitsTemperature
    }
}

/// One Apuntador question, with the time limit all of its requests share.
struct CompanionBYOKQuestion: Sendable {
    let system: String
    let user: String
    let maxTokens: Int
    let deadline: ContinuousClock.Instant
    let metadata: DataEgressRequest
}

extension CompanionBYOKClient {
    /// Output cap for Apuntador knowledge answers.
    public static let standardAnswerMaxTokens = 400
    /// Output cap for reasoning models, whose thinking shares it with the visible answer.
    public static let reasoningAnswerMaxTokens = 2_000

    /// The one change worth a second request: the dialect the server asked for, the standard cap
    /// after it refused the larger one, or the larger cap after the standard one ran out.
    func nextVariant(
        after response: DataEgressResponse,
        to question: CompanionBYOKQuestion,
        variant: OpenAICompatibleRequestVariant,
        paused: Bool
    ) -> OpenAICompatibleRequestVariant? {
        var next = variant
        if let dialect = OpenAICompatibleChatCodec.unsupportedParameterRetryVariant(
            statusCode: response.statusCode,
            data: response.data,
            current: variant) {
            next = dialect
            next.usesLargerCap = !paused
            return next
        }
        next.usesLargerCap.toggle()
        if variant.usesLargerCap {
            // Invalid (400, 422), not affordable (402) or too large (413): a smaller cap may pass.
            return [400, 402, 413, 422].contains(response.statusCode) ? next : nil
        }
        // With less than half the limit left, the larger request would mostly time out.
        guard !paused, question.deadline - .now >= .seconds(requestTimeout / 2) else { return nil }
        do {
            _ = try OpenAICompatibleChatCodec.answerContent(
                data: response.data,
                statusCode: response.statusCode)
            return nil
        } catch {
            return error as? IntelligenceError == .reasoningBudgetExhausted ? next : nil
        }
    }

    /// True only when the error names the cap and calls its value too large. Naming it as an
    /// unsupported parameter proves nothing about the dialect.
    static func saysCapIsTooLarge(_ response: DataEgressResponse) -> Bool {
        guard [400, 413, 422].contains(response.statusCode),
              let object = try? JSONSerialization.jsonObject(with: response.data) as? [String: Any]
        else { return false }
        let error = object["error"] as? [String: Any]
        let message = ((error?["message"] as? String) ?? (object["error"] as? String) ?? "").lowercased()
        let param = (error?["param"] as? String)?.lowercased() ?? ""
        func mentions(_ phrases: [String]) -> Bool { phrases.contains { message.contains($0) } }
        return (param + message).contains("max_completion_tokens")
            && mentions(["too large", "at most", "less than or equal", "maximum", "exceed"])
            && !mentions(["unsupported", "not supported", "does not support", "unrecognized", "unknown"])
    }
}

extension BYOKSettings {
    /// One-time BYOK Settings notice state (`"pending"` or `"dismissed"`).
    public static let reasoningBudgetNoticeKey = "byokReasoningBudgetNotice"

    private static let reasoningBudgetNoticePending = "pending"
    private static let reasoningBudgetNoticeDismissed = "dismissed"

    /// Marks the notice pending unless the user already dismissed it for the current configuration.
    public static func recordReasoningBudgetExhausted(in defaults: UserDefaults = .standard) {
        guard defaults.string(forKey: reasoningBudgetNoticeKey) != reasoningBudgetNoticeDismissed else {
            return
        }
        defaults.set(reasoningBudgetNoticePending, forKey: reasoningBudgetNoticeKey)
    }

    public static func shouldShowReasoningBudgetNotice(in defaults: UserDefaults = .standard) -> Bool {
        defaults.string(forKey: reasoningBudgetNoticeKey) == reasoningBudgetNoticePending
    }

    public static func dismissReasoningBudgetNotice(in defaults: UserDefaults = .standard) {
        defaults.set(reasoningBudgetNoticeDismissed, forKey: reasoningBudgetNoticeKey)
    }

    /// Clears dismissed/pending state when the user switches BYOK endpoint or model.
    public static func resetReasoningBudgetNotice(in defaults: UserDefaults = .standard) {
        defaults.removeObject(forKey: reasoningBudgetNoticeKey)
    }
}
