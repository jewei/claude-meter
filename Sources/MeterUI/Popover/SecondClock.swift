import Foundation
import MeterApp
import SwiftUI

/// A timeline that ticks on every whole second while running, and once when paused.
struct SecondClock: TimelineSchedule {
    let isPaused: Bool

    func entries(from startDate: Date, mode: TimelineScheduleMode) -> AnyIterator<Date> {
        if isPaused || mode == .lowFrequency {
            return AnyIterator(CollectionOfOne(startDate).makeIterator())
        }
        var next = startDate
        return AnyIterator {
            defer { next = (next.timeIntervalSinceReferenceDate + 1).rounded(.down).date }
            return next
        }
    }
}

/// A timeline that ticks on aligned `interval`-second boundaries while running, and once when
/// paused. Used by the popover body so minute-resolution countdowns and pace marks stay current
/// without rebuilding the full view tree every second.
struct PopoverClock: TimelineSchedule {
    let interval: TimeInterval
    let isPaused: Bool

    func entries(from startDate: Date, mode: TimelineScheduleMode) -> AnyIterator<Date> {
        if isPaused || mode == .lowFrequency || interval <= 0 {
            return AnyIterator(CollectionOfOne(startDate).makeIterator())
        }
        var next = startDate
        let step = interval
        return AnyIterator {
            defer {
                let bucket = (next.timeIntervalSinceReferenceDate / step).rounded(.down) + 1
                next = (bucket * step).date
            }
            return next
        }
    }
}

/// A timeline that ticks only when the header's relative update age changes ("Just now" ->
/// "5s ago" -> ... -> "1m ago" -> "2m ago" -> ...).
struct AgeClock: TimelineSchedule {
    let since: Date?

    func entries(from startDate: Date, mode: TimelineScheduleMode) -> AnyIterator<Date> {
        guard let since, mode != .lowFrequency else {
            return AnyIterator(CollectionOfOne(startDate).makeIterator())
        }
        var next: Date? = startDate
        return AnyIterator {
            guard let current = next else { return nil }
            next = PopoverModel.nextUpdatedChange(since: since, after: current)
            return current
        }
    }
}

extension Double {
    fileprivate var date: Date { Date(timeIntervalSinceReferenceDate: self) }
}
