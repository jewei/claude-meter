import Foundation

/// The end times that "Keep awake" offers.
public enum AwakeTime {
    /// The latest end, counted from now. A Mac that nobody uses for a day may sleep.
    public static let longest: TimeInterval = 24 * 3_600

    /// The next `count` full hours after `now`: at 2:47 PM, 3:00 PM and later.
    public static func fullHours(after now: Date, count: Int, calendar: Calendar) -> [Date] {
        var hours: [Date] = []
        while hours.count < count {
            hours.append(next(minute: 0, from: hours.last ?? now, calendar, .forward))
        }
        return hours
    }

    /// The first full or half hour after `end`: 4:47 gives 5:00, and 5:00 gives 5:30. Nil
    /// when it is more than ``longest`` away.
    public static func later(than end: Date, now: Date, calendar: Calendar) -> Date? {
        let later = min(
            next(minute: 0, from: end, calendar, .forward),
            next(minute: 30, from: end, calendar, .forward))
        return later.timeIntervalSince(now) <= longest ? later : nil
    }

    /// The last full or half hour before `end`, or nil when it is not in the future.
    public static func earlier(than end: Date, now: Date, calendar: Calendar) -> Date? {
        let earlier = max(
            next(minute: 0, from: end, calendar, .backward),
            next(minute: 30, from: end, calendar, .backward))
        return earlier > now ? earlier : nil
    }

    private static func next(
        minute: Int, from date: Date, _ calendar: Calendar, _ direction: Calendar.SearchDirection
    ) -> Date {
        calendar.nextDate(
            after: date, matching: DateComponents(minute: minute, second: 0),
            matchingPolicy: .nextTime, direction: direction)
            // Every hour of every calendar has these minutes.
            ?? date.addingTimeInterval(direction == .forward ? 1_800 : -1_800)
    }
}
