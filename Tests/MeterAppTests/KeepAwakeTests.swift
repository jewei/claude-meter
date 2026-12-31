import Foundation
import MeterDomain
import MeterPlatform
import MeterTestSupport
import Testing

@testable import MeterApp

@MainActor
@Suite(.timeLimit(.minutes(1))) struct KeepAwakeTests {
    private let daemon = FakeAwakeDaemon()
    private let timer = CancellableTimer()
    private let clock = TestClock()
    private let mac = Locked(MacCondition())
    /// The reading before each reading.
    private let last = Locked<[MacCondition]>([])
    private let agents = Locked<Int?>(0)
    private let displayOffs = Locked(0)
    private let lid = AsyncStream.makeStream(of: Void.self)
    private let settings = SettingsStore(store: MemoryStore())

    private func makeKeepAwake() -> KeepAwake {
        let awake = KeepAwake(
            settings: settings,
            dependencies: KeepAwake.Dependencies(
                daemon: daemon, workingAgents: { [agents] in agents.value },
                condition: { [mac, last] before in
                    last.withLock { $0.append(before) }
                    return mac.value
                },
                lidChanges: { [lid] in lid.stream },
                turnDisplayOff: { [displayOffs] in displayOffs.withLock { $0 += 1 } },
                now: { [clock] in clock.now }, sleep: timer.sleep))
        settings.onChange = { old, new in
            awake.requestDidChange(from: old.keepAwake, to: new.keepAwake)
        }
        return awake
    }

    /// Turns it on, and waits for the first check.
    private func turnOn(
        _ awake: KeepAwake, for hours: Double? = 1, sleepsWithAgents: Bool = false
    ) async {
        await waits(1) {
            settings.update {
                $0.keepAwake.end = hours.map { clock.now.addingTimeInterval(.hours($0)) }
                $0.keepAwake.sleepsWithAgents = sleepsWithAgents
                $0.keepAwake.isOn = true
            }
        }
    }

    /// Runs `action`, and waits until `count` more checks have ended in a wait.
    private func waits(_ count: Int, after action: () -> Void) async {
        let expected = timer.intervals.count + count
        action()
        #expect(await waitUntil { timer.intervals.count >= expected })
        #expect(timer.intervals.count == expected)
    }

    /// Lets `seconds` pass and runs one check.
    private func check(after seconds: TimeInterval = 30) async {
        await waits(1) {
            clock.advance(seconds)
            timer.fire()
        }
    }

    private func turnsOff(_ awake: KeepAwake) async -> Bool {
        await waitUntil { awake.status == .off && !settings.settings.keepAwake.isOn }
    }

    // MARK: - The end time

    @Test func renewsUntilTheEndTime() async {
        let awake = makeKeepAwake()
        #expect(awake.status == .off)
        await turnOn(awake)
        #expect(awake.status == .awake)
        await check()
        await check()
        #expect(daemon.calls == [.stayAwake, .stayAwake, .stayAwake])
        #expect(timer.intervals == [30, 30, 30])
        clock.advance(3_540)
        timer.fire()
        #expect(await turnsOff(awake))
        #expect(daemon.calls.suffix(1) == [.letSleep])
        #expect(daemon.calls.count(where: { $0 == .letSleep }) == 1)
    }

    /// Nobody fires the timer here: a click does not wait for the next check.
    @Test func followsTheUserAtOnce() async {
        let awake = makeKeepAwake()
        await turnOn(awake)
        await waits(1) { settings.update { $0.keepAwake.end = clock.now.addingTimeInterval(60) } }
        #expect(daemon.calls == [.stayAwake, .stayAwake])
        settings.update { $0.keepAwake.isOn = false }
        #expect(await turnsOff(awake))
        #expect(await waitUntil { daemon.calls == [.stayAwake, .stayAwake, .letSleep] })
    }

    @Test func aStopDuringARequestIsNotLost() async {
        let awake = makeKeepAwake()
        let gate = Gate()
        daemon.hold(at: gate)
        settings.update {
            $0.keepAwake.end = clock.now.addingTimeInterval(.hours(1))
            $0.keepAwake.isOn = true
        }
        #expect(await gate.waitForArrivals())
        #expect(awake.status == .starting)
        settings.update { $0.keepAwake.isOn = false }
        gate.open()
        #expect(await waitUntil { daemon.calls == [.stayAwake, .letSleep] })
        #expect(await turnsOff(awake))
        #expect(timer.intervals == [])
    }

    @Test func goesOnAfterARelaunch() async {
        settings.update {
            $0.keepAwake.end = .reference(.hours(1))
            $0.keepAwake.isOn = true
        }
        let awake = makeKeepAwake()
        await waits(1) { awake.start() }
        #expect(awake.status == .awake)
    }

    @Test func anEndThatPassedBeforeTheRelaunchChangesNothing() async {
        settings.update {
            $0.keepAwake.end = .reference(-1)
            $0.keepAwake.isOn = true
        }
        let awake = makeKeepAwake()
        awake.start()
        #expect(await turnsOff(awake))
        #expect(daemon.calls == [])
    }

    // MARK: - The daemon

    @Test func asksTheUserOnceAndThenStarts() async {
        daemon.set(.notRegistered)
        let awake = makeKeepAwake()
        await turnOn(awake)
        #expect(awake.status == .needsApproval)
        await check(after: 2)
        #expect(daemon.calls == [.register])
        daemon.approve()
        await check(after: 2)
        #expect(awake.status == .awake)
        #expect(daemon.calls == [.register, .stayAwake])
        #expect(timer.intervals == [2, 2, 30])
    }

    @Test func startsAtOnceWhenMacOSNeedsNoAnswer() async {
        daemon.set(.notRegistered)
        daemon.setApprovalAfterRegistration(.approved)
        let awake = makeKeepAwake()
        await turnOn(awake)
        #expect(awake.status == .awake)
        #expect(daemon.calls == [.register, .stayAwake])
    }

    /// The daemon of the old app still runs, and gives no valid answer. macOS says that it has
    /// forgotten it, but still refuses the new one for a moment.
    @Test func goesOnAfterAnUpdateOfTheApp() async {
        daemon.fail(FakeAwakeDaemon.NoAnswer())
        daemon.refuseRegistration(times: 2)
        let awake = makeKeepAwake()
        await turnOn(awake)
        await waits(1) { timer.fire() }
        #expect(awake.status == .starting)
        await waits(1) { timer.fire() }
        #expect(awake.status == .awake)
        #expect(
            daemon.calls == [
                .stayAwake, .unregister, .register, .register, .register, .stayAwake,
            ])
        #expect(timer.intervals == [0.25, 0.25, 30])
    }

    @Test func doesNotTryForeverToRegisterTheDaemonAgain() async {
        daemon.fail(FakeAwakeDaemon.NoAnswer())
        daemon.refuseRegistration(times: .max)
        let awake = makeKeepAwake()
        await turnOn(awake)
        let reason = FakeAwakeDaemon.NotPermitted().localizedDescription
        let stops = await waitUntil {
            timer.fire()
            return awake.status == .failed(reason)
        }
        #expect(stops)
        #expect(daemon.calls.count { $0 == .register } == 41)
        #expect(!settings.settings.keepAwake.isOn)
    }

    @Test func turnsOffWithAReasonWhenItCannotStart() async throws {
        let awake = makeKeepAwake()
        func fails(with error: any Error) async -> Bool {
            settings.update {
                $0.keepAwake.end = clock.now.addingTimeInterval(60)
                $0.keepAwake.isOn = true
            }
            return await waitUntil { awake.status == .failed(error.localizedDescription) }
        }
        let refused = AwakeDaemonClient.RefusedError()
        daemon.fail(refused)
        #expect(await fails(with: refused))
        #expect(!settings.settings.keepAwake.isOn)
        // Registering again cannot help: the daemon did answer.
        #expect(daemon.calls == [.stayAwake])

        daemon.fail(FakeAwakeDaemon.NoAnswer(), FakeAwakeDaemon.NoAnswer())
        #expect(await fails(with: FakeAwakeDaemon.NoAnswer()))
        daemon.set(.notRegistered)
        daemon.setApprovalAfterRegistration(.notRegistered)
        #expect(await fails(with: KeepAwake.UnavailableError()))
        #expect(!settings.settings.keepAwake.isOn)
    }

    @Test func aMissedRenewalDoesNotEndIt() async {
        let awake = makeKeepAwake()
        await turnOn(awake)
        daemon.fail(FakeAwakeDaemon.NoAnswer(), FakeAwakeDaemon.NoAnswer())
        await check()
        await check()
        #expect(awake.status == .awake)
        await check()
        #expect(awake.status == .awake)
        #expect(!daemon.calls.contains(.unregister))
        #expect(!daemon.calls.contains(.letSleep))
    }

    // MARK: - Without power

    /// Nobody waits for the next check here: a Mac that goes into a bag must sleep at once.
    @Test func anUnpluggedMacSleepsAtOnce() async {
        let awake = makeKeepAwake()
        await turnOn(awake)
        mac.withLock { $0.isOnBattery = true }
        await waits(1) { lid.continuation.yield() }
        await waits(1) { timer.fire(1) }
        #expect(awake.status == .resting(.unplugged))
        #expect(daemon.calls == [.stayAwake, .letSleep])
        // The request stays, and goes on with the power.
        #expect(settings.settings.keepAwake.isOn)
        await check()
        #expect(daemon.calls == [.stayAwake, .letSleep])
        mac.withLock { $0.isOnBattery = false }
        await waits(1) { lid.continuation.yield() }
        await waits(1) { timer.fire(1) }
        #expect(awake.status == .awake)
        #expect(daemon.calls == [.stayAwake, .letSleep, .stayAwake])
    }

    @Test func asksForNothingWithoutPower() async {
        daemon.set(.notRegistered)
        mac.withLock { $0.isOnBattery = true }
        let awake = makeKeepAwake()
        await turnOn(awake)
        #expect(awake.status == .resting(.unplugged))
        #expect(daemon.calls == [])
        clock.advance(3_600)
        timer.fire()
        #expect(await turnsOff(awake))
    }

    // MARK: - A weak charger, heat, and the lid

    @Test func aLowBatteryLetsTheMacSleepUntilItCharges() async {
        let awake = makeKeepAwake()
        await turnOn(awake)
        mac.withLock { $0.batteryCharge = 20 }
        await check()
        #expect(awake.status == .resting(.lowBattery))
        await check()
        #expect(daemon.calls == [.stayAwake, .letSleep])
        mac.withLock { $0.batteryCharge = nil }
        await check()
        #expect(awake.status == .awake)
        #expect(daemon.calls == [.stayAwake, .letSleep, .stayAwake])
    }

    /// A sleeping Mac is up for moments by itself, also when its charger is plugged in.
    @Test func neverWakesASleepingMac() async {
        let awake = makeKeepAwake()
        await turnOn(awake)
        mac.withLock { $0.isOnBattery = true }
        await check()
        mac.withLock { $0 = MacCondition(isDarkWake: true, hidesDisplays: true) }
        await check()
        await check()
        #expect(awake.status == .resting(.unplugged))
        #expect(daemon.calls == [.stayAwake, .letSleep])
        #expect(displayOffs.value == 0)
        mac.withLock { $0 = MacCondition() }
        await check()
        #expect(daemon.calls == [.stayAwake, .letSleep, .stayAwake])
        #expect(awake.status == .awake)
    }

    /// The lid is shut and the display is off, so the Mac can look as if it sleeps.
    @Test func neverLetsGoOfAMacThatItHolds() async {
        let awake = makeKeepAwake()
        await turnOn(awake)
        mac.withLock { $0 = MacCondition(isDarkWake: true, isSleepDisabled: true) }
        await check()
        await check()
        #expect(awake.status == .awake)
        #expect(daemon.calls == [.stayAwake, .stayAwake, .stayAwake])
    }

    /// Only two readings together show that a display went away.
    @Test func eachReadingFollowsTheOneBefore() async {
        let awake = makeKeepAwake()
        mac.withLock { $0.idleTime = 1 }
        await turnOn(awake)
        mac.withLock { $0.idleTime = 2 }
        await check()
        await check()
        #expect(last.value.map(\.idleTime) == [0, 1, 2])
    }

    /// An update can install itself while the lid is shut.
    @Test func goesOnWithAShutLidAfterARelaunch() async {
        settings.update { $0.keepAwake.isOn = true }
        setLid(shut: true)
        let awake = makeKeepAwake()
        await waits(1) { awake.start() }
        #expect(awake.status == .awake)
        #expect(daemon.calls == [.stayAwake])
    }

    /// Shuts the lid of a Mac without another display, or opens it.
    private func setLid(shut: Bool) { mac.withLock { $0.hidesDisplays = shut } }

    @Test func aShutLidOnlyTurnsTheDisplayOff() async {
        let awake = makeKeepAwake()
        await turnOn(awake)
        #expect(displayOffs.value == 0)
        setLid(shut: true)
        await check()
        mac.withLock {
            $0.isDisplayOn = false
            $0.idleTime = 3_600
        }
        await check()
        #expect(awake.status == .awake)
        #expect(displayOffs.value == 1)
        setLid(shut: false)
        await check()
        setLid(shut: true)
        await check()
        #expect(displayOffs.value == 2)
        #expect(!daemon.calls.contains(.letSleep))
    }

    /// The screen locks with the display, so nobody can wait for the next check.
    @Test func aShutLidTurnsTheDisplayOffAtOnce() async {
        let awake = makeKeepAwake()
        await turnOn(awake)
        setLid(shut: true)
        await waits(1) { lid.continuation.yield() }
        #expect(timer.intervals.last == 1)
        #expect(displayOffs.value == 0)
        await waits(1) { timer.fire(1) }
        #expect(timer.intervals.last == 30)
        #expect(displayOffs.value == 1)
    }

    /// Other apps can keep the display on, and a message can wake it.
    @Test func aDisplayThatIsOnUnderAShutLidGoesOffAgain() async {
        let awake = makeKeepAwake()
        await turnOn(awake)
        setLid(shut: true)
        // The last input was 5 s before the lid shut.
        mac.withLock { $0.idleTime = 5 }
        await check()
        mac.withLock { $0.idleTime = 35 }
        await check()
        mac.withLock { $0.idleTime = 65 }
        await check()
        #expect(displayOffs.value == 3)
    }

    /// Somebody works on it from another computer, and reads for a while.
    @Test func aDisplayInUseStaysOnUnderAShutLid() async {
        let awake = makeKeepAwake()
        await turnOn(awake)
        setLid(shut: true)
        await check()
        await check(after: 900)
        mac.withLock { $0.idleTime = 299 }
        await check(after: 900)
        #expect(displayOffs.value == 1)
        mac.withLock { $0.idleTime = 300 }
        await check()
        #expect(displayOffs.value == 2)
    }

    /// It can be back in a moment, or gone for good. Then the screen should lock soon.
    @Test func looksAgainSoonForADisplayThatIsMissing() async {
        let awake = makeKeepAwake()
        await turnOn(awake)
        mac.withLock { $0.isDisplayMissing = true }
        await check()
        #expect(timer.intervals.last == 5)
        #expect(displayOffs.value == 0)
        mac.withLock { $0.isDisplayMissing = false }
        await check(after: 5)
        #expect(timer.intervals.last == 30)
        #expect(awake.status == .awake)
    }

    @Test func anExternalDisplayStaysOn() async {
        let awake = makeKeepAwake()
        await turnOn(awake)
        mac.withLock { $0.idleTime = 3_600 }
        await check()
        #expect(awake.status == .awake)
        #expect(displayOffs.value == 0)
    }

    @Test func nothingFollowsTheLidWhileItIsOff() async {
        let hasEnded = Locked(false)
        lid.continuation.onTermination = { _ in hasEnded.withLock { $0 = true } }
        let awake = makeKeepAwake()
        await turnOn(awake)
        await check()
        #expect(!hasEnded.value)
        settings.update { $0.keepAwake.isOn = false }
        #expect(await turnsOff(awake))
        #expect(await waitUntil { hasEnded.value })
    }

    // MARK: - Agents

    @Test(arguments: [nil, 8]) func sleepsAfterTheLastAgent(hours: Double?) async {
        let awake = makeKeepAwake()
        agents.withLock { $0 = 2 }
        await turnOn(awake, for: hours, sleepsWithAgents: hours != nil)
        #expect(awake.workingAgents == 2)
        await check(after: 3_600)
        agents.withLock { $0 = 0 }
        await check(after: 599)
        #expect(awake.workingAgents == 0)
        #expect(awake.status == .awake)
        await check(after: 1)
        #expect(awake.status == .resting(.agentsFinished))
        #expect(daemon.calls.last == .letSleep)
        // It is still on, and looks more often for an agent that starts again.
        #expect(timer.intervals.last == 5)
        agents.withLock { $0 = 1 }
        await check(after: 5)
        #expect(awake.status == .awake)
        #expect(timer.intervals.last == 30)
    }

    @Test func anUnknownNumberOfAgentsIsNoWork() async {
        let awake = makeKeepAwake()
        agents.withLock { $0 = 1 }
        await turnOn(awake, for: nil)
        agents.withLock { $0 = nil }
        await check(after: 599)
        #expect(awake.status == .awake)
        #expect(awake.workingAgents == 1)
        await check(after: 1)
        #expect(awake.status == .resting(.agentsFinished))
    }

    @Test func withoutTheCheckboxAgentsDoNotMatter() async {
        let awake = makeKeepAwake()
        await turnOn(awake, for: 8)
        await check(after: 3_600)
        #expect(awake.status == .awake)
        #expect(awake.workingAgents == nil)
        // The ten minutes start with the checkbox, not an hour ago.
        await waits(1) { settings.update { $0.keepAwake.sleepsWithAgents = true } }
        #expect(awake.status == .awake)
        #expect(awake.workingAgents == 0)
        await check(after: 600)
        #expect(awake.status == .resting(.agentsFinished))
        await waits(1) { settings.update { $0.keepAwake.sleepsWithAgents = false } }
        #expect(awake.status == .awake)
        #expect(awake.workingAgents == nil)
    }
}
