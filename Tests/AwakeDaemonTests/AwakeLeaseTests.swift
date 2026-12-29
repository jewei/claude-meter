import Testing

@testable import AwakeDaemon

@Suite struct AwakeLeaseTests {
    private let mac = FakeSwitch()
    private let start = ContinuousClock.now

    private func at(_ seconds: Double) -> ContinuousClock.Instant { start + .seconds(seconds) }

    private func makeLease() -> AwakeLease { AwakeLease(mac: mac, now: start) }

    @Test func holdsTheSwitchUntilTheTimeIsOver() {
        let lease = makeLease()
        #expect(!lease.isRunning)
        #expect(lease.renew(seconds: 120, now: at(0)))
        // The mark comes first, so a crash never leaves a switch that nobody knows about.
        #expect(mac.takeActions() == [.mark, .turnOn])
        lease.check(now: at(119))
        #expect(lease.isRunning && mac.isOn)
        #expect(mac.takeActions() == [])
        lease.check(now: at(120))
        #expect(!lease.isRunning && !mac.isOn && !mac.isMarked)
        #expect(mac.takeActions() == [.turnOff, .removeMark])
    }

    @Test func eachRequestReplacesTheTime() {
        let lease = makeLease()
        #expect(lease.renew(seconds: 120, now: at(0)))
        #expect(lease.renew(seconds: 120, now: at(30)))
        lease.check(now: at(149))
        #expect(mac.isOn)
        // A shorter time counts too.
        #expect(lease.renew(seconds: 10, now: at(149)))
        #expect(mac.takeActions() == [.mark, .turnOn])
        lease.check(now: at(159))
        #expect(!mac.isOn)
    }

    @Test(arguments: [301, 86_400, 1e300]) func noRequestLastsLong(seconds: Double) {
        let lease = makeLease()
        #expect(lease.renew(seconds: seconds, now: at(0)))
        lease.check(now: at(299))
        #expect(mac.isOn)
        lease.check(now: at(300))
        #expect(!mac.isOn)
    }

    @Test(arguments: [0, -5]) func aRequestWithoutTimeEndsAtOnce(seconds: Double) {
        let lease = makeLease()
        #expect(lease.renew(seconds: seconds, now: at(0)))
        lease.check(now: at(0))
        #expect(!mac.isOn && !lease.isRunning)
    }

    /// While the switch was on, macOS decided to stay awake when the lid shut.
    @Test func aShutLidSleepsWhenTheLeaseEnds() {
        for ends in [{ $0.check(now: self.at(60)) }, { _ = $0.finish(now: self.at(5)) }]
            as [(AwakeLease) -> Void]
        {
            let lease = makeLease()
            _ = lease.renew(seconds: 60, now: at(0))
            mac.lidCallsForSleep = true
            _ = mac.takeActions()
            ends(lease)
            #expect(mac.takeActions() == [.turnOff, .removeMark, .sleep])
        }
    }

    /// The kernel can refuse the first request to sleep.
    @Test func asksUntilTheMacSleeps() {
        let lease = makeLease()
        _ = lease.renew(seconds: 60, now: at(0))
        mac.lidCallsForSleep = true
        #expect(lease.finish(now: at(5)))
        _ = mac.takeActions()
        lease.check(now: at(10))
        lease.check(now: at(15))
        #expect(mac.takeActions() == [.sleep, .sleep])
        #expect(lease.isRunning)
        // The Mac slept in between.
        lease.check(now: at(3_600))
        #expect(mac.takeActions() == [])
        #expect(!lease.isRunning)
    }

    @Test func stopsAskingWhenTheLidOpens() {
        let lease = makeLease()
        _ = lease.renew(seconds: 60, now: at(0))
        mac.lidCallsForSleep = true
        _ = lease.finish(now: at(5))
        mac.lidCallsForSleep = false
        _ = mac.takeActions()
        lease.check(now: at(10))
        #expect(!lease.isRunning)
        mac.lidCallsForSleep = true
        lease.check(now: at(15))
        #expect(mac.takeActions() == [])
    }

    @Test func aNewRequestStopsTheAsking() {
        let lease = makeLease()
        _ = lease.renew(seconds: 60, now: at(0))
        mac.lidCallsForSleep = true
        _ = lease.finish(now: at(5))
        _ = mac.takeActions()
        #expect(lease.renew(seconds: 60, now: at(6)))
        lease.check(now: at(10))
        #expect(mac.takeActions() == [.mark, .turnOn])
        #expect(mac.isOn)
    }

    @Test func theMacDoesNotSleepWhileItShutsDown() {
        let lease = makeLease()
        _ = lease.renew(seconds: 60, now: at(0))
        mac.lidCallsForSleep = true
        _ = mac.takeActions()
        #expect(lease.finish(sleepsWithLid: false, now: at(5)))
        #expect(mac.takeActions() == [.turnOff, .removeMark])
    }

    @Test func endingWithoutALeaseChangesNothing() {
        mac.isOn = true
        mac.lidCallsForSleep = true
        let lease = makeLease()
        #expect(lease.finish(now: at(0)))
        lease.check(now: at(1_000))
        #expect(mac.takeActions() == [])
        #expect(mac.isOn)
    }

    // MARK: - The switch of somebody else

    @Test func aSwitchThatTheUserTurnedOnStaysOn() {
        mac.isOn = true
        mac.lidCallsForSleep = true
        let lease = makeLease()
        #expect(lease.renew(seconds: 60, now: at(0)))
        #expect(lease.renew(seconds: 60, now: at(30)))
        #expect(lease.isRunning)
        #expect(lease.finish(now: at(40)))
        #expect(mac.isOn && !lease.isRunning)
        #expect(mac.takeActions() == [])
    }

    @Test func theLeaseTakesOverWhenTheUserTurnsTheSwitchOff() {
        mac.isOn = true
        let lease = makeLease()
        _ = lease.renew(seconds: 60, now: at(0))
        mac.isOn = false
        #expect(lease.renew(seconds: 60, now: at(30)))
        #expect(mac.takeActions() == [.mark, .turnOn])
        lease.check(now: at(90))
        #expect(!mac.isOn && !mac.isMarked)
    }

    // MARK: - Failures

    @Test func withoutAMarkTheSwitchStaysOff() {
        mac.canMark = false
        let lease = makeLease()
        #expect(!lease.renew(seconds: 60, now: at(0)))
        #expect(mac.takeActions() == [.mark])
        #expect(!lease.isRunning)
    }

    /// The switch can still turn on after `pmset` seemed to fail.
    @Test func aRefusedRequestIsUndone() {
        mac.obeys = false
        let lease = makeLease()
        #expect(!lease.renew(seconds: 60, now: at(0)))
        mac.isOn = true
        mac.obeys = true
        lease.check(now: at(5))
        #expect(!mac.isOn && !mac.isMarked && !lease.isRunning)
    }

    @Test func aSwitchThatDoesNotTurnOffIsTriedAgain() {
        let lease = makeLease()
        _ = lease.renew(seconds: 60, now: at(0))
        mac.lidCallsForSleep = true
        mac.obeys = false
        _ = mac.takeActions()
        #expect(!lease.finish(now: at(10)))
        #expect(mac.isMarked && lease.isRunning)
        lease.check(now: at(15))
        #expect(mac.takeActions() == [.turnOff, .turnOff])
        mac.obeys = true
        lease.check(now: at(20))
        #expect(mac.takeActions() == [.turnOff, .removeMark, .sleep])
    }

    // MARK: - After a crash or a restart

    @Test func aNewDaemonTurnsALeftoverSwitchOff() {
        mac.isOn = true
        mac.isMarked = true
        mac.lidCallsForSleep = true
        let lease = makeLease()
        #expect(lease.isRunning)
        lease.check(now: at(299))
        #expect(mac.takeActions() == [])
        lease.check(now: at(300))
        #expect(mac.takeActions() == [.turnOff, .removeMark, .sleep])
    }

    @Test func theAppCanContinueALeftoverLease() {
        mac.isOn = true
        mac.isMarked = true
        let lease = makeLease()
        #expect(lease.renew(seconds: 120, now: at(290)))
        lease.check(now: at(400))
        #expect(mac.isOn)
        lease.check(now: at(410))
        #expect(!mac.isOn && !mac.isMarked)
    }
}
