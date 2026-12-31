import Foundation
import PortavozCore

enum AskDateRangePresentation {
    /// Localized label + short date interval (e.g. `"This week · Dec 28 – Jan 3"`).
    static func label(
        for range: AskDateRange,
        calendar: Calendar = .current,
        locale: Locale = AppLanguage.current.locale
    ) -> String {
        let short = interval(for: range, calendar: calendar, locale: locale)
        guard let name = kindName(for: range.kind, calendar: calendar, locale: locale) else {
            return short
        }
        return "\(name) · \(short)"
    }

    static func interval(
        for range: AskDateRange,
        calendar: Calendar = .current,
        locale: Locale = AppLanguage.current.locale
    ) -> String {
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = calendar.timeZone
        let inclusiveEnd = range.endExclusive.addingTimeInterval(-1)
        let startDay = cal.startOfDay(for: range.startInclusive)
        let endDay = cal.startOfDay(for: inclusiveEnd)
        let formatter = DateFormatter()
        formatter.calendar = cal
        formatter.timeZone = cal.timeZone
        formatter.locale = locale
        if startDay == endDay {
            formatter.setLocalizedDateFormatFromTemplate("MMM d")
            return formatter.string(from: startDay)
        }
        let sameYear = cal.component(.year, from: startDay) == cal.component(.year, from: endDay)
        formatter.setLocalizedDateFormatFromTemplate(sameYear ? "MMM d" : "MMM d, yyyy")
        return "\(formatter.string(from: startDay)) – \(formatter.string(from: endDay))"
    }

    private static func kindName(
        for kind: AskDateRangeKind,
        calendar: Calendar,
        locale: Locale
    ) -> String? {
        if let relative = relativeKindName(for: kind) {
            return relative
        }
        return countedOrNamedKind(for: kind, calendar: calendar, locale: locale)
    }

    private static func relativeKindName(for kind: AskDateRangeKind) -> String? {
        switch kind {
        case .today: return L10n.text("Today")
        case .yesterday: return L10n.text("Yesterday")
        case .thisWeek: return L10n.text("This week")
        case .lastWeek: return L10n.text("Last week")
        case .pastWeek: return L10n.text("Past 7 days")
        case .thisMonth: return L10n.text("This month")
        case .lastMonth: return L10n.text("Last month")
        case .pastMonth: return L10n.text("Past month")
        case .thisYear: return L10n.text("This year")
        case .lastYear: return L10n.text("Last year")
        default: return nil
        }
    }

    private static func countedOrNamedKind(
        for kind: AskDateRangeKind,
        calendar: Calendar,
        locale: Locale
    ) -> String? {
        switch kind {
        case .lastDays(let count):
            return L10n.format("Past %d days", count)
        case .lastWeeks(let count):
            return L10n.format("Past %d weeks", count)
        case .lastMonths(let count):
            return L10n.format("Past %d months", count)
        case .month(let year, let month):
            var cal = Calendar(identifier: .gregorian)
            cal.timeZone = calendar.timeZone
            guard let date = cal.date(from: DateComponents(year: year, month: month, day: 1)) else {
                return nil
            }
            let formatter = DateFormatter()
            formatter.calendar = cal
            formatter.timeZone = cal.timeZone
            formatter.locale = locale
            formatter.setLocalizedDateFormatFromTemplate("MMMM yyyy")
            return formatter.string(from: date)
        case .since:
            return L10n.text("Since")
        default:
            return nil
        }
    }
}
