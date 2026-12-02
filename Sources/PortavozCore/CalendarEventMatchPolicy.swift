import Foundation

/// Pure calendar-event window matcher shared across active-call nudges and
/// attendee lookup. Prevents back-to-back or adjacent meetings from leaking
/// titles or participants into the wrong call.
public enum CalendarEventMatchPolicy {
    /// Early-join grace before scheduled start (joining a few minutes early).
    public static let defaultLeadGraceSeconds: TimeInterval = 5 * 60
    /// Late-end grace after scheduled end when recording starts right at wrap-up.
    public static let defaultTrailGraceSeconds: TimeInterval = 2 * 60
    /// Events spanning at least 23 hours are treated as all-day entries.
    public static let allDayDurationFloor: TimeInterval = 23 * 3_600

    public struct Candidate<Value> {
        public let startDate: Date
        public let endDate: Date
        public let isAllDay: Bool
        public let value: Value

        public init(
            startDate: Date,
            endDate: Date,
            isAllDay: Bool = false,
            value: Value
        ) {
            self.startDate = startDate
            self.endDate = endDate
            self.isAllDay = isAllDay
            self.value = value
        }
    }

    /// Selects the non-all-day candidate(s) genuinely active at `now`:
    /// 1. Strictly overlapping events (`startDate <= now < endDate`), closest start first.
    /// 2. Otherwise, the soonest upcoming event starting within `leadGrace`.
    /// 3. Otherwise, the most recently ended event within `trailGrace`.
    public static func matchingValues<Value>(
        in candidates: [Candidate<Value>],
        at now: Date,
        leadGrace: TimeInterval = defaultLeadGraceSeconds,
        trailGrace: TimeInterval = defaultTrailGraceSeconds
    ) -> [Value] {
        let valid = candidates.filter { event in
            !event.isAllDay
                && event.endDate > event.startDate
                && event.endDate.timeIntervalSince(event.startDate) < allDayDurationFloor
        }

        let ongoing = valid
            .filter { $0.startDate <= now && now < $0.endDate }
            .sorted {
                abs($0.startDate.timeIntervalSince(now)) < abs($1.startDate.timeIntervalSince(now))
            }
        if !ongoing.isEmpty {
            return ongoing.map(\.value)
        }

        let boundedLead = max(0, leadGrace)
        if boundedLead > 0 {
            let upcoming = valid
                .filter { $0.startDate > now && $0.startDate.timeIntervalSince(now) <= boundedLead }
                .sorted { $0.startDate < $1.startDate }
            if let soonestStart = upcoming.first?.startDate {
                return upcoming.filter { $0.startDate == soonestStart }.map(\.value)
            }
        }

        let boundedTrail = max(0, trailGrace)
        if boundedTrail > 0 {
            let justEnded = valid
                .filter { $0.endDate <= now && now.timeIntervalSince($0.endDate) <= boundedTrail }
                .sorted { $0.endDate > $1.endDate }
            if let latestEnd = justEnded.first?.endDate {
                return justEnded.filter { $0.endDate == latestEnd }.map(\.value)
            }
        }

        return []
    }
}
