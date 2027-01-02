import Foundation
import PortavozCore

extension MeetingGeneratedDocumentValues {
    func dueLabel(for item: ActionItem) -> String? {
        let raw = item.deadlineText?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        if let date = item.suggestedDueDate {
            let formatted = presentation.shortDate(date)
            guard !raw.isEmpty, let meetingDate else { return formatted }
            var calendar = Calendar(identifier: .gregorian)
            calendar.timeZone = presentation.timeZone
            guard RelativeDeadlineParser.hasAmbiguousWeekdayModifier(
                raw,
                relativeTo: meetingDate,
                calendar: calendar)
            else { return formatted }
            return "\(formatted) · \(raw)"
        }
        return raw.isEmpty ? nil : raw
    }
}
