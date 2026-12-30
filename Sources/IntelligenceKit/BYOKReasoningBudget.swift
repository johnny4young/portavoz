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

    /// Invalid (400, 422), not affordable (402) or too large (413): a smaller cap may pass.
    static func refusesCap(_ statusCode: Int) -> Bool {
        [400, 402, 413, 422].contains(statusCode)
    }
}

extension BYOKSettings {
    /// Binds a newly saved key to its host, or clears the binding when the key is gone. Limits
    /// learned with another key, such as missing credit or model access, no longer apply.
    public static func storedKeyChanged(
        host: String?,
        in defaults: UserDefaults = .standard,
        cache: OpenAICompatibleRequestVariantCache = .shared
    ) {
        defaults.set(host, forKey: apiKeyEndpointHostKey)
        cache.reset()
    }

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
