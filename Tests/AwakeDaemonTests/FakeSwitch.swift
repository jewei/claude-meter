@testable import AwakeDaemon

/// The sleep switch of a pretend Mac. It records what the daemon does, in order.
///
/// `@unchecked Sendable`: the daemon uses it on its own queue only, and a test reads it while
/// no request runs.
final class FakeSwitch: SleepSwitching, @unchecked Sendable {
    enum Action: Equatable {
        case mark, turnOn, turnOff, removeMark, sleep
    }

    var isOn = false
    var isMarked = false
    var lidCallsForSleep = false
    var actions: [Action] = []

    var canMark = true
    /// macOS does what it is told. When false, the switch keeps its value.
    var obeys = true

    func turn(on: Bool) -> Bool {
        actions.append(on ? .turnOn : .turnOff)
        if obeys { isOn = on }
        return isOn == on
    }

    func mark() -> Bool {
        actions.append(.mark)
        isMarked = isMarked || canMark
        return canMark
    }

    func removeMark() {
        actions.append(.removeMark)
        isMarked = false
    }

    func sleepNow() { actions.append(.sleep) }

    /// The actions since the last call.
    func takeActions() -> [Action] {
        defer { actions = [] }
        return actions
    }
}
