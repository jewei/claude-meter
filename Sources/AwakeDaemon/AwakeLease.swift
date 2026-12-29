/// Keeps the Mac awake for a short time that the app must renew.
///
/// The switch stays on after the process that turned it on is gone, and after a restart. So
/// the daemon turns it on only under a lease: when the app quits, hangs, or crashes, it stops
/// renewing, and the Mac can sleep again.
final class AwakeLease {
    typealias Instant = ContinuousClock.Instant

    /// The most seconds that one request can ask for. A daemon that starts and finds its own
    /// mark also waits this long for the app before it turns the switch off.
    static let longest: Double = 300
    /// How long it keeps asking a Mac with a shut lid to sleep.
    static let askingTime: Duration = .seconds(30)

    private enum State {
        case ended
        /// `isOurs` is false when the user or another app had turned the switch on. The lease
        /// then never turns it off.
        case running(until: Instant, isOurs: Bool)
        /// The switch is off again. The lid is shut, but the Mac did not sleep yet.
        case fallingAsleep(until: Instant)
    }

    private let mac: any SleepSwitching
    private var state: State

    /// Takes over the lease of an earlier daemon that ended without turning the switch off.
    init(mac: any SleepSwitching, now: Instant) {
        self.mac = mac
        state = mac.isMarked ? .running(until: now + .seconds(Self.longest), isOurs: true) : .ended
    }

    /// The daemon is still needed.
    var isRunning: Bool {
        if case .ended = state { false } else { true }
    }

    /// Keeps the Mac awake for `seconds` from `now`. Returns whether macOS accepted it.
    func renew(seconds: Double, now: Instant) -> Bool {
        // A number outside the limits can be too large for a duration, which ends the process.
        guard seconds.isFinite else { return false }
        let end = now + .seconds(min(max(seconds, 0), Self.longest))
        if mac.isOn {
            let isOurs = if case .running(_, let isOurs) = state { isOurs } else { false }
            state = .running(until: end, isOurs: isOurs)
            return true
        }
        // The mark comes first. A crash in between leaves a mark without a switch, which is
        // harmless; a switch without a mark would stay on for good.
        guard mac.mark() else { return false }
        let accepted = mac.turn(on: true)
        // After a failure the switch can still turn on late, so the next check turns it off.
        state = .running(until: accepted ? end : now, isOurs: true)
        return accepted
    }

    /// Ends the lease when its time is over, and then sees a Mac with a shut lid off to sleep.
    func check(now: Instant) {
        switch state {
        case .running(let end, _) where end <= now:
            _ = finish(now: now)
        case .fallingAsleep(let end):
            // This also ends after the sleep: the clock runs on while the Mac sleeps.
            if end > now, mac.lidCallsForSleep { mac.sleepNow() } else { state = .ended }
        case .running, .ended:
            break
        }
    }

    /// Lets the Mac sleep again. Returns whether macOS accepted it; if not, the next check
    /// tries again.
    ///
    /// macOS decides about sleep at the moment the lid shuts. While the switch was on it
    /// decided to stay awake, and it does not decide again. So a Mac whose lid is shut goes to
    /// sleep here, unless `sleepsWithLid` is false. The kernel can refuse the first request,
    /// because it follows the switch a moment after it shows the new value.
    func finish(sleepsWithLid: Bool = true, now: Instant) -> Bool {
        guard case .running(_, let isOurs) = state else { return true }
        state = .ended
        guard isOurs else { return true }
        guard mac.turn(on: false) else {
            state = .running(until: now, isOurs: true)
            return false
        }
        mac.removeMark()
        if sleepsWithLid, mac.lidCallsForSleep {
            mac.sleepNow()
            state = .fallingAsleep(until: now + Self.askingTime)
        }
        return true
    }
}
