import ApplicationKit
import Foundation

enum AskAnswerPresentation {
    static func text(for result: AskMeetingAnswer) -> String {
        guard !result.citations.isEmpty else {
            if let range = result.appliedDateRange {
                return L10n.format(
                    "Nothing related found in %@.",
                    AskDateRangePresentation.label(for: range))
            }
            return L10n.text("Nothing related in your meetings yet.")
        }
        return result.generatedText
            ?? L10n.text("Closest passages from your meetings:")
    }

    static func statusText(
        for outcome: AskGenerationOutcome,
        hasCitations: Bool
    ) -> String? {
        guard hasCitations else { return nil }
        switch outcome {
        case .notRequested, .generated:
            return nil
        case .insufficientEvidence:
            return L10n.text(
                "The sources do not support an answer. Exact matches are still shown.")
        case .unavailable:
            return L10n.text(
                "Your selected local answer engine is unavailable. Exact passages are still shown.")
        case .failed:
            return L10n.text(
                "Your selected local answer engine could not finish. Exact passages are still shown.")
        case .timedOut:
            return L10n.text(
                "Your selected local answer engine took too long. Exact passages are still shown.")
        }
    }

    static func text(for result: AskWebAnswer) -> String {
        guard !result.citations.isEmpty else {
            return L10n.text("Nothing readable was found at that page.")
        }
        return result.generatedText
            ?? L10n.text("Closest passages from the selected web source:")
    }

    static func text(for result: AskNoteAnswer) -> String {
        guard !result.citations.isEmpty else {
            if let range = result.appliedDateRange {
                return L10n.format(
                    "No related notes found in %@.",
                    AskDateRangePresentation.label(for: range))
            }
            return L10n.text("Nothing related in your notes yet.")
        }
        return result.generatedText
            ?? L10n.text("Closest raw notes:")
    }
}
