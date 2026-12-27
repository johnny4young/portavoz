import Foundation

extension CompanionBYOKClient {
    /// Default output cap for standard Apuntador knowledge answers.
    public static let standardAnswerMaxTokens = 400
    /// Expanded output cap for reasoning-compatible models whose hidden thinking
    /// shares `max_completion_tokens` with the visible answer.
    public static let reasoningAnswerMaxTokens = 2_000

    /// Resolves the output token budget for a `/chat/completions` dialect.
    public static func tokenBudget(
        for variant: OpenAICompatibleRequestVariant,
        standardMaxTokens: Int = standardAnswerMaxTokens,
        reasoningMaxTokens: Int = reasoningAnswerMaxTokens
    ) -> Int {
        switch variant.tokenLimitField {
        case .maxTokens:
            return standardMaxTokens
        case .maxCompletionTokens:
            return max(standardMaxTokens, reasoningMaxTokens)
        }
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
