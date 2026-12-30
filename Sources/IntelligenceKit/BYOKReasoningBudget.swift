import Foundation
import PortavozCore

extension OpenAICompatibleRequestVariant {
    var usesReasoningBudget: Bool {
        hasExpandedBudget || tokenLimitField == .maxCompletionTokens
    }
}

extension CompanionBYOKClient {
    /// Output cap for Apuntador knowledge answers.
    public static let standardAnswerMaxTokens = 400
    /// Output cap for reasoning models, whose thinking shares it with the visible answer.
    public static let reasoningAnswerMaxTokens = 2_000

    /// One retry with the reasoning budget. Nil when it also yields no answer,
    /// so the caller still reports that reasoning used up the first one.
    func answerWithExpandedBudget(
        system: String,
        user: String,
        variant: OpenAICompatibleRequestVariant,
        standardMaxTokens: Int,
        metadata: DataEgressRequest
    ) async throws -> String? {
        var expanded = variant
        expanded.hasExpandedBudget = true
        do {
            let response = try await performCompanionRequest(
                system: system, user: user, variant: expanded,
                standardMaxTokens: standardMaxTokens, metadata: metadata)
            if (200..<300).contains(response.statusCode) {
                variantCache.remember(expanded, for: endpoint, model: model)
            }
            return try OpenAICompatibleChatCodec.answerContent(
                data: response.data,
                statusCode: response.statusCode)
        } catch is CancellationError {
            throw CancellationError()
        } catch {
            try Task.checkCancellation()
            return nil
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
