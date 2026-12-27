import Foundation
import PortavozCore

extension OpenAICompatibleRequestVariant {
    public var usesExpandedReasoningBudget: Bool {
        expandedReasoningBudget || tokenLimitField == .maxCompletionTokens
    }

    public var withExpandedReasoningBudget: Self {
        Self(
            tokenLimitField: tokenLimitField,
            omitsTemperature: omitsTemperature,
            expandedReasoningBudget: true)
    }
}

extension CompanionBYOKClient {
    /// Default output cap for standard Apuntador knowledge answers.
    public static let standardAnswerMaxTokens = 400
    /// Expanded output cap for reasoning models whose thinking tokens share
    /// the output token limit with the visible answer.
    public static let reasoningAnswerMaxTokens = 2_000

    /// Resolves the output token budget for a `/chat/completions` dialect.
    public static func tokenBudget(
        for variant: OpenAICompatibleRequestVariant,
        standardMaxTokens: Int = standardAnswerMaxTokens,
        reasoningMaxTokens: Int = reasoningAnswerMaxTokens
    ) -> Int {
        guard variant.usesExpandedReasoningBudget else {
            return standardMaxTokens
        }
        return max(standardMaxTokens, reasoningMaxTokens)
    }

    func retryWithExpandedReasoningBudget(
        system: String,
        user: String,
        variant: OpenAICompatibleRequestVariant,
        standardMaxTokens: Int,
        metadata: DataEgressRequest
    ) async throws -> String {
        let expandedVariant = variant.withExpandedReasoningBudget
        let expandedMaxTokens = Self.tokenBudget(
            for: expandedVariant, standardMaxTokens: standardMaxTokens)
        let retryResponse = try await performCompanionRequest(
            system: system, user: user, variant: expandedVariant,
            maxTokens: expandedMaxTokens, metadata: metadata)
        if (200..<300).contains(retryResponse.statusCode) {
            variantCache.remember(expandedVariant, for: endpoint, model: model)
        }
        return try OpenAICompatibleChatCodec.answerContent(
            data: retryResponse.data,
            statusCode: retryResponse.statusCode,
            isReasoningVariant: true)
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
