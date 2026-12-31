import ApplicationKit
import Foundation
import PortavozCore

/// Narrow, storage-independent contract shared by the full Ask surface and
/// the process-scoped command palette.
@MainActor
protocol AskModelClient: AnyObject {
    func searchAskMeetings(
        _ query: String,
        source: AskSourceScope,
        limit: Int
    ) async throws -> [AskSearchResult]
    func answerAskMeetings(
        _ question: String,
        source: AskSourceScope,
        limit: Int
    ) async throws -> AskMeetingAnswer
    func answerAskMeetings(
        _ question: String,
        source: AskSourceScope,
        limit: Int,
        onEvidence: @escaping AskEvidenceReceiver
    ) async throws -> AskMeetingAnswer
    func answerAskMeetings(
        _ question: String,
        source: AskSourceScope,
        limit: Int,
        onEvidence: @escaping AskEvidenceReceiver,
        onAnswer: @escaping AskAnswerReceiver
    ) async throws -> AskMeetingAnswer
    func answerAskMeetings(
        _ question: String,
        source: AskSourceScope,
        limit: Int,
        dateScope: AskDateScope,
        onEvidence: @escaping AskEvidenceReceiver,
        onAnswer: @escaping AskAnswerReceiver
    ) async throws -> AskMeetingAnswer
    func loadAskSourceMeetings(limit: Int) async throws -> [AskSourceMeetingOption]
    func answerAskNotes(
        _ question: String,
        limit: Int,
        onEvidence: @escaping AskNoteEvidenceReceiver
    ) async throws -> AskNoteAnswer
    func answerAskNotes(
        _ question: String,
        limit: Int,
        dateScope: AskDateScope,
        onEvidence: @escaping AskNoteEvidenceReceiver
    ) async throws -> AskNoteAnswer
    func answerAskWeb(
        _ request: AskWebRequest,
        onEvidence: @escaping AskWebEvidenceReceiver,
        onAnswer: @escaping AskAnswerReceiver
    ) async throws -> AskWebAnswer
    func loadAskEvidence(
        _ citations: [AskCitation],
        answer: String?
    ) async throws -> AskEvidence
    func suggestAskFollowUps(
        question: String,
        answer: String,
        citations: [AskCitation]
    ) async throws -> [String]
}

extension AskModelClient {
    func loadAskEvidence(
        _: [AskCitation],
        answer _: String?
    ) async throws -> AskEvidence {
        .empty
    }

    func suggestAskFollowUps(
        question _: String,
        answer _: String,
        citations _: [AskCitation]
    ) async throws -> [String] {
        []
    }

    func answerAskNotes(
        _ question: String,
        limit _: Int,
        onEvidence _: @escaping AskNoteEvidenceReceiver
    ) async throws -> AskNoteAnswer {
        AskNoteAnswer(
            question: question,
            generatedText: nil,
            citations: [],
            generationOutcome: .unavailable)
    }

    func answerAskNotes(
        _ question: String,
        limit: Int,
        dateScope: AskDateScope,
        onEvidence: @escaping AskNoteEvidenceReceiver
    ) async throws -> AskNoteAnswer {
        if case .range = dateScope {
            throw AskDateFilterPolicyError.dateRangeUnavailable
        }
        return try await answerAskNotes(question, limit: limit, onEvidence: onEvidence)
    }

    func loadAskSourceMeetings(limit _: Int) async throws -> [AskSourceMeetingOption] {
        []
    }

    func answerAskWeb(
        _ request: AskWebRequest,
        onEvidence _: @escaping AskWebEvidenceReceiver,
        onAnswer _: @escaping AskAnswerReceiver
    ) async throws -> AskWebAnswer {
        throw AskSourcePolicyError.webUnavailable
    }

    func answerAskMeetings(
        _ question: String,
        source: AskSourceScope,
        limit: Int,
        onEvidence: @escaping AskEvidenceReceiver
    ) async throws -> AskMeetingAnswer {
        let answer = try await answerAskMeetings(
            question,
            source: source,
            limit: limit)
        await onEvidence(AskEvidenceUpdate(
            phase: .fused,
            citations: answer.citations))
        return answer
    }

    func answerAskMeetings(
        _ question: String,
        source: AskSourceScope,
        limit: Int,
        onEvidence: @escaping AskEvidenceReceiver,
        onAnswer: @escaping AskAnswerReceiver
    ) async throws -> AskMeetingAnswer {
        let answer = try await answerAskMeetings(
            question,
            source: source,
            limit: limit,
            onEvidence: onEvidence)
        if let text = answer.generatedText {
            await onAnswer(AskAnswerUpdate(text: text))
        }
        return answer
    }

    func answerAskMeetings(
        _ question: String,
        source: AskSourceScope,
        limit: Int,
        dateScope: AskDateScope,
        onEvidence: @escaping AskEvidenceReceiver,
        onAnswer: @escaping AskAnswerReceiver
    ) async throws -> AskMeetingAnswer {
        if case .range = dateScope {
            throw AskDateFilterPolicyError.dateRangeUnavailable
        }
        return try await answerAskMeetings(
            question,
            source: source,
            limit: limit,
            onEvidence: onEvidence,
            onAnswer: onAnswer)
    }
}

struct AskSourceMeetingOption: Identifiable, Equatable, Sendable {
    let id: MeetingID
    let title: String
    let startedAt: Date
}
