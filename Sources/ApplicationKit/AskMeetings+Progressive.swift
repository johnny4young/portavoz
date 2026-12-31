import Foundation
import PortavozCore

struct AskProgressiveEvidenceContext {
    let trace: AskPipelineTrace
    let updates: AskProgressiveUpdateGate
    let milestone: AskFirstEvidenceMilestone
    let receiver: AskEvidenceReceiver
}

struct AskAnswerPublication {
    let deadline: AskAnswerDeadline
    let milestone: AskFirstAnswerMilestone
    let receiver: AskAnswerReceiver
}

extension AskMeetings {
    func answerProgressively(
        resolution: AskQueryResolution,
        source: AskSourceScope,
        limit: Int,
        trace: AskPipelineTrace,
        onEvidence: @escaping AskEvidenceReceiver,
        onAnswer: @escaping AskAnswerReceiver
    ) async throws -> AskMeetingAnswer {
        let question = resolution.originalQuestion
        let updates = AskProgressiveUpdateGate(limit: limit, source: source)
        let evidenceMilestone = AskFirstEvidenceMilestone()
        let answerMilestone = AskFirstAnswerMilestone(trace: trace)
        let evidenceContext = AskProgressiveEvidenceContext(
            trace: trace,
            updates: updates,
            milestone: evidenceMilestone,
            receiver: onEvidence)
        do {
            let citations = try await retrieveProgressiveCitations(
                resolution: resolution,
                source: source,
                limit: limit,
                context: evidenceContext)
            guard !citations.isEmpty else {
                await updates.close()
                return AskMeetingAnswer(
                    question: question,
                    generatedText: nil,
                    citations: [],
                    generationOutcome: .notRequested,
                    appliedDateRange: resolution.dateRange)
            }
            let deadline = AskAnswerDeadline(after: answerTimeout, clock: answerClock)
            let generation = try await generateTranscriptAnswer(
                question: question,
                citations: citations,
                deadline: deadline,
                onAnswer: { update in
                    guard !Task.isCancelled,
                          let update = await updates.admitAnswer(update, deadline: deadline),
                          !Task.isCancelled
                    else { return }
                    await answerMilestone.reachIfNeeded()
                    guard !Task.isCancelled, !deadline.isExpired else { return }
                    await onAnswer(update)
                },
                onTimeout: { await updates.stopAnswering() })
            return try await finalizeProgressiveAnswer(
                question: question,
                citations: citations,
                appliedDateRange: resolution.dateRange,
                generation: generation,
                updates: updates,
                publication: AskAnswerPublication(
                    deadline: deadline, milestone: answerMilestone, receiver: onAnswer))
        } catch {
            await updates.close()
            throw error
        }
    }

    func retrieveProgressiveCitations(
        resolution: AskQueryResolution,
        source: AskSourceScope,
        limit: Int,
        context: AskProgressiveEvidenceContext
    ) async throws -> [AskCitation] {
        let retrieved = try await retrieval.retrieve(
            question: resolution.cleanedQuery,
            source: source,
            limit: limit,
            filter: AskQueryFilter(dateRange: resolution.dateRange, intent: resolution.intent),
            trace: context.trace,
            onEvidence: { update in
                guard !Task.isCancelled,
                      let update = await context.updates.admitEvidence(update),
                      !Task.isCancelled
                else { return }
                await context.milestone.reachIfNeeded(
                    for: update.citations,
                    trace: context.trace)
                await context.receiver(update)
            })
        try Task.checkCancellation()
        try Self.validate(retrieved, for: source)
        let finalEvidence = try await context.updates.finalizeEvidence(retrieved)
        if let update = finalEvidence.update {
            try Task.checkCancellation()
            await context.milestone.reachIfNeeded(
                for: update.citations,
                trace: context.trace)
            await context.receiver(update)
        }
        await context.milestone.reachIfNeeded(
            for: finalEvidence.citations,
            trace: context.trace)
        return finalEvidence.citations
    }

    func finalizeProgressiveAnswer(
        question: String,
        citations: [AskCitation],
        appliedDateRange: AskDateRange?,
        generation: AskGenerationResult,
        updates: AskProgressiveUpdateGate,
        publication: AskAnswerPublication
    ) async throws -> AskMeetingAnswer {
        try Task.checkCancellation()
        let finalAnswer: (text: String?, update: AskAnswerUpdate?)
        do {
            finalAnswer = try await updates.finalizeAnswer(
                generation.text, deadline: publication.deadline)
            if let update = finalAnswer.update {
                await publication.milestone.reachIfNeeded()
                try publication.deadline.check()
                await publication.receiver(update)
            }
            try publication.deadline.check()
        } catch is AskTimeoutError {
            await updates.close()
            try Task.checkCancellation()
            return AskMeetingAnswer(
                question: question, generatedText: nil, citations: citations,
                generationOutcome: .timedOut,
                appliedDateRange: appliedDateRange)
        }
        try Task.checkCancellation()
        await updates.close()
        let outcome = generation.outcome == .generated && finalAnswer.text == nil
            ? AskGenerationOutcome.failed
            : generation.outcome
        return AskMeetingAnswer(
            question: question,
            generatedText: finalAnswer.text,
            citations: citations,
            generationOutcome: outcome,
            appliedDateRange: appliedDateRange)
    }

    static func validate(
        _ results: [AskSearchResult],
        for source: AskSourceScope
    ) throws {
        guard case .meeting(let meetingID) = source else { return }
        guard results.allSatisfy({ $0.meetingID == meetingID }) else {
            throw AskSourcePolicyError.sourceEvidenceMismatch
        }
    }

    static func validate(
        _ citations: [AskCitation],
        for source: AskSourceScope
    ) throws {
        guard case .meeting(let meetingID) = source else { return }
        guard citations.allSatisfy({ $0.meetingID == meetingID }) else {
            throw AskSourcePolicyError.sourceEvidenceMismatch
        }
    }
}
