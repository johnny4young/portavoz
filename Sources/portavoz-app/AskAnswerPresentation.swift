import ApplicationKit
import Foundation
import PortavozCore

enum AskAnswerPresentation {
    static func text(for result: AskMeetingAnswer) -> String {
        guard !result.citations.isEmpty else {
            return result.dateRange.map(nothingFound) ?? L10n.text("Nothing related in your meetings yet.")
        }
        return otherMoments(result.showsOtherMoments, in: result.dateRange)
            + (result.generatedText ?? L10n.text("Closest passages from your meetings:"))
    }

    private static func nothingFound(in range: AskDateRange) -> String {
        L10n.format("Nothing related found for %@.", dates(of: range))
    }

    private static func otherMoments(_ isShown: Bool, in range: AskDateRange?) -> String {
        guard isShown, let range else { return "" }
        return L10n.format("No match for your words. Other moments from %@:", dates(of: range)) + "\n\n"
    }

    /// "Dec 28 – Jan 3"; the year shows unless the whole range is in the current one.
    static func dates(
        of range: AskDateRange,
        now: Date = Date(),
        calendar: Calendar = .current,
        locale: Locale = AppLanguage.current.locale
    ) -> String {
        let lastInstant = range.end.addingTimeInterval(-1)
        let isCurrentYear = [range.start, lastInstant].allSatisfy {
            calendar.isDate($0, equalTo: now, toGranularity: .year)
        }
        let formatter = DateIntervalFormatter()
        formatter.calendar = calendar
        formatter.timeZone = calendar.timeZone
        formatter.locale = locale
        formatter.dateTemplate = isCurrentYear ? "MMMd" : "yMMMd"
        return formatter.string(from: range.start, to: lastInstant)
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
            return result.dateRange.map(nothingFound) ?? L10n.text("Nothing related in your notes yet.")
        }
        return otherMoments(result.showsOtherMoments, in: result.dateRange)
            + (result.generatedText ?? L10n.text("Closest raw notes:"))
    }
}
