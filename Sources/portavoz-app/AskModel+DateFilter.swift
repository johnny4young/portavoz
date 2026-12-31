import ApplicationKit
import Foundation
import PortavozCore

extension AskModel {
    /// Re-runs one exchange with `.allTime` in place without charging Pro or mutating `state.draft`.
    func removeDateFilter(for exchangeID: UUID) {
        guard !state.rerunningExchangeIDs.contains(exchangeID),
              let exchange = state.exchanges.first(where: { $0.id == exchangeID }),
              exchange.appliedDateRange != nil,
              let scope = Self.dateFilterScope(for: exchange.source)
        else { return }

        rerunTasks[exchangeID]?.cancel()
        let nextGeneration = (rerunGenerations[exchangeID] ?? 0) + 1
        rerunGenerations[exchangeID] = nextGeneration
        setDateFilterRerunning(true, for: exchangeID)
        setDateFilterError(nil, for: exchangeID)
        let askClient = client
        let asked = Asked()
        rerunTasks[exchangeID] = Task { [weak self, askClient] in
            let outcome = await Self.fetchAllTimeReplacement(
                for: exchange,
                scope: scope,
                asked: asked,
                client: askClient)
            guard let self else { return }
            guard !Task.isCancelled, self.rerunGenerations[exchangeID] == nextGeneration else {
                return
            }
            self.rerunTasks[exchangeID] = nil
            self.setDateFilterRerunning(false, for: exchangeID)
            switch outcome {
            case .success(let replacement):
                self.setDateFilterError(nil, for: exchangeID)
                self.replaceExchange(replacement.exchange, generatedText: replacement.generatedText)
            case .failure(let error):
                self.setDateFilterError(
                    L10n.format("Search failed: %@", error.localizedDescription),
                    for: exchangeID)
            case nil:
                break
            }
        }
    }

    private static func dateFilterScope(for source: ExchangeSource) -> AskSourceScope? {
        switch source {
        case .library: .library
        case .meeting(let id, _): .meeting(id)
        case .notes: .notes
        case .web: nil
        }
    }

    private static func fetchAllTimeReplacement(
        for exchange: Exchange,
        scope: AskSourceScope,
        asked: Asked,
        client: any AskModelClient
    ) async -> Result<(exchange: Exchange, generatedText: String?), Error>? {
        do {
            switch scope {
            case .notes:
                let result = try await client.answerAskNotes(
                    exchange.question,
                    limit: 6,
                    dateScope: .allTime,
                    onEvidence: { _ in })
                guard !Task.isCancelled else { return nil }
                return .success((
                    Exchange(
                        id: exchange.id,
                        question: exchange.question,
                        answer: AskAnswerPresentation.text(for: result),
                        citations: [],
                        noteCitations: result.citations,
                        generationOutcome: result.generationOutcome,
                        source: .notes,
                        askedAt: exchange.askedAt,
                        answeredIn: asked.elapsed,
                        appliedDateRange: result.appliedDateRange),
                    nil))
            case .library, .meeting:
                let result = try await client.answerAskMeetings(
                    exchange.question,
                    source: scope,
                    limit: 6,
                    dateScope: .allTime,
                    onEvidence: { _ in },
                    onAnswer: { _ in })
                guard !Task.isCancelled else { return nil }
                return .success((
                    Exchange(
                        id: exchange.id,
                        question: exchange.question,
                        answer: AskAnswerPresentation.text(for: result),
                        citations: result.citations,
                        generationOutcome: result.generationOutcome,
                        source: exchange.source,
                        askedAt: exchange.askedAt,
                        answeredIn: asked.elapsed,
                        appliedDateRange: result.appliedDateRange),
                    result.generatedText))
            case .web:
                return nil
            }
        } catch is CancellationError {
            return nil
        } catch {
            guard !Task.isCancelled else { return nil }
            return .failure(error)
        }
    }

    func replaceExchange(_ replacement: Exchange, generatedText: String?) {
        guard let index = state.exchanges.firstIndex(where: { $0.id == replacement.id }) else {
            return
        }
        evidenceTasks[replacement.id]?.cancel()
        evidenceTasks[replacement.id] = nil
        evidenceGenerations[replacement.id, default: 0] += 1
        var updated = replacement
        updated.followUps = []
        setExchange(updated, at: index)
        if !updated.citations.isEmpty {
            loadEvidence(
                for: updated,
                answer: updated.generationOutcome == .generated ? generatedText : nil)
        }
    }
}
