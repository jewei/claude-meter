import Foundation

/// A calendar period for token totals.
public enum TokenPeriod: CaseIterable, Sendable {
    case today
    case yesterday
    /// Today and the previous six local calendar days.
    case lastSevenDays

    /// Precomputed day boundaries for all three periods at one instant, avoiding repeated
    /// `Calendar.startOfDay` and `Calendar.date(byAdding:)` calls per card.
    public struct DayBounds: Sendable {
        public let today: Date
        public let tomorrow: Date
        public let yesterday: Date
        public let sevenDaysAgo: Date

        public func interval(for period: TokenPeriod) -> DateInterval {
            switch period {
            case .today: DateInterval(start: today, end: tomorrow)
            case .yesterday: DateInterval(start: yesterday, end: today)
            case .lastSevenDays: DateInterval(start: sevenDaysAgo, end: tomorrow)
            }
        }
    }

    public var title: String {
        switch self {
        case .today: "Today"
        case .yesterday: "Yesterday"
        case .lastSevenDays: "Last 7 days"
        }
    }

    /// Computes all four day boundaries once for `now` and `calendar`.
    public static func dayBounds(at now: Date, calendar: Calendar) -> DayBounds? {
        guard DateBounds.contains(now) else { return nil }
        let today = calendar.startOfDay(for: now)
        guard DateBounds.contains(today),
            let tomorrow = calendar.date(byAdding: .day, value: 1, to: today),
            let yesterday = calendar.date(byAdding: .day, value: -1, to: today),
            let sevenDaysAgo = calendar.date(byAdding: .day, value: -6, to: today),
            DateBounds.contains(tomorrow), DateBounds.contains(yesterday),
            DateBounds.contains(sevenDaysAgo)
        else { return nil }
        return DayBounds(
            today: today, tomorrow: tomorrow, yesterday: yesterday, sevenDaysAgo: sevenDaysAgo)
    }

    /// The local-day interval that contains the period at `now`.
    public func interval(at now: Date, calendar: Calendar) -> DateInterval? {
        guard DateBounds.contains(now) else { return nil }
        let today = calendar.startOfDay(for: now)
        let start: Date
        let end: Date
        switch self {
        case .today:
            start = today
            guard let next = calendar.date(byAdding: .day, value: 1, to: today) else { return nil }
            end = next
        case .yesterday:
            guard let prev = calendar.date(byAdding: .day, value: -1, to: today) else { return nil }
            start = prev
            end = today
        case .lastSevenDays:
            guard let first = calendar.date(byAdding: .day, value: -6, to: today),
                let next = calendar.date(byAdding: .day, value: 1, to: today)
            else { return nil }
            start = first
            end = next
        }
        guard DateBounds.contains(start), DateBounds.contains(end) else { return nil }
        return DateInterval(start: start, end: end)
    }
}
