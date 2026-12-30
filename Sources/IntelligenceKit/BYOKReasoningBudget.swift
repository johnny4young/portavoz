import Foundation
import PortavozCore

extension OpenAICompatibleRequestVariant {
    var usesReasoningBudget: Bool {
        largerCapHelps == true || tokenLimitField == .maxCompletionTokens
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

    /// Asks again with the reasoning budget. The first try decides for the rest of the process:
    /// an answer keeps the larger cap, while running out of tokens or time, or a server that
    /// refuses the cap, goes back to the standard one. Any other failure decides nothing.
    func answerWithLargerCap(
        _ question: CompanionBYOKQuestion,
        variant: OpenAICompatibleRequestVariant
    ) async throws -> String {
        var learned = variant
        learned.largerCapHelps = true
        do {
            let response = try await send(question, variant: learned)
            // Only the cap changed since the accepted request, so a 400 is about the cap.
            if response.statusCode == 400 { throw IntelligenceError.reasoningBudgetExhausted }
            let answer = try OpenAICompatibleChatCodec.answerContent(
                data: response.data,
                statusCode: response.statusCode)
            variantCache.remember(learned, for: endpoint, model: model)
            return answer
        } catch {
            if (error as? IntelligenceError) == .reasoningBudgetExhausted
                || (error as? URLError)?.code == .timedOut {
                learned.largerCapHelps = false
                variantCache.remember(learned, for: endpoint, model: model)
            }
            throw error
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
