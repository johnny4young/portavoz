import Foundation
import PortavozCore

extension OpenAICompatibleRequestVariant {
    var usesReasoningBudget: Bool {
        largerCapHelps ?? (tokenLimitField == .maxCompletionTokens)
    }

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

    /// Statuses that refuse a cap: invalid (400, 422), too large (413) or not affordable (402).
    /// Key errors, 408, 429 and 5xx say nothing about it.
    static func refusesCap(_ statusCode: Int) -> Bool {
        [400, 402, 413, 422].contains(statusCode)
    }

    /// Asks again with the reasoning budget. An answer keeps that cap until the app quits; a
    /// refusal, a timeout or another blank answer drops it. Any other failure decides nothing.
    func answerWithLargerCap(
        _ question: CompanionBYOKQuestion,
        variant: OpenAICompatibleRequestVariant
    ) async throws -> String {
        func remember(helps: Bool) {
            var learned = variant
            learned.largerCapHelps = helps
            variantCache.remember(learned, for: endpoint, model: model)
        }
        var larger = variant
        larger.largerCapHelps = true
        do {
            let response = try await send(question, variant: larger)
            if Self.refusesCap(response.statusCode) {
                // A 402 is about credit, so it stays a provider error and not the model's fault.
                if response.statusCode != 402 { throw IntelligenceError.reasoningBudgetExhausted }
                remember(helps: false)
            }
            let answer = try OpenAICompatibleChatCodec.answerContent(
                data: response.data,
                statusCode: response.statusCode)
            remember(helps: true)
            return answer
        } catch IntelligenceError.reasoningBudgetExhausted {
            remember(helps: false)
            throw IntelligenceError.reasoningBudgetExhausted
        } catch let error as URLError where error.code == .timedOut {
            remember(helps: false)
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
