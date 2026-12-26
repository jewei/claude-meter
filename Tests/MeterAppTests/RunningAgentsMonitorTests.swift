import Foundation
import MeterDomain
import MeterPlatform
import MeterTestSupport
import Testing

@testable import MeterApp

@MainActor
@Suite(.timeLimit(.minutes(1))) struct RunningAgentsMonitorTests {
    private let display = FakeDisplay()
    private let timer = ManualTimer()
    /// What the next reads answer, and how many reads there were.
    private let answer = Locked<Int?>(2)
    private let reads = Locked(0)

    private func makeMonitor() -> RunningAgentsMonitor {
        RunningAgentsMonitor(display: display, sleep: timer.sleep) { [answer, reads] in
            reads.withLock { $0 += 1 }
            return answer.value
        }
    }

    /// Waits until the monitor read `count` times and waits for the next read.
    private func settle(reads count: Int) async {
        #expect(await waitUntil { reads.value == count && timer.waiting == 1 })
    }

    /// Whether no more reads start. A wrong read starts at once; a loaded machine can only
    /// make this check weaker, never fail it.
    private func staysAt(reads count: Int) async -> Bool {
        !(await waitUntil(limit: .milliseconds(100)) { reads.value != count })
    }

    @Test func readsNothingUntilItIsTurnedOn() async {
        let monitor = makeMonitor()
        display.sleep()
        display.wake()
        #expect(await staysAt(reads: 0))
        #expect(monitor.count == 0)
    }

    @Test func readsAtOnceAndThenAtEachInterval() async {
        let monitor = makeMonitor()
        monitor.setOn(true)
        monitor.setOn(true)
        await settle(reads: 1)
        #expect(monitor.count == 2)
        answer.withLock { $0 = 3 }
        timer.fire()
        await settle(reads: 2)
        #expect(monitor.count == 3)
        #expect(timer.intervals == [30, 30])
    }

    @Test func anUnknownCountKeepsTheLastOne() async {
        let monitor = makeMonitor()
        monitor.setOn(true)
        await settle(reads: 1)
        answer.withLock { $0 = nil }
        timer.fire()
        await settle(reads: 2)
        #expect(monitor.count == 2)
        answer.withLock { $0 = 0 }
        timer.fire()
        await settle(reads: 3)
        #expect(monitor.count == 0)
    }

    @Test func displaySleepStopsItAndWakeReadsAtOnce() async {
        let monitor = makeMonitor()
        display.sleep()
        monitor.setOn(true)
        #expect(await staysAt(reads: 0))
        display.wake()
        await settle(reads: 1)
        display.sleep()
        // The cancelled wait ends without another read.
        timer.fire()
        #expect(await staysAt(reads: 1))
        answer.withLock { $0 = 5 }
        display.wake()
        await settle(reads: 2)
        #expect(monitor.count == 5)
    }

    /// A read that ends after the monitor was turned off must not bring the count back.
    @Test func turningItOffClearsTheCountForGood() async {
        let gate = Gate()
        let isLate = Locked(false)
        let monitor = RunningAgentsMonitor(display: display, sleep: timer.sleep) { [reads] in
            reads.withLock { $0 += 1 }
            guard reads.value == 2 else { return 4 }
            await gate.wait()
            isLate.withLock { $0 = true }
            return 4
        }
        monitor.setOn(true)
        await settle(reads: 1)
        #expect(monitor.count == 4)
        timer.fire()
        #expect(await gate.waitForArrivals())
        monitor.setOn(false)
        #expect(monitor.count == 0)
        gate.open()
        #expect(await waitUntil { isLate.value })
        // The late answer reaches the main actor in one of these turns.
        for _ in 0..<100 { await Task.yield() }
        #expect(monitor.count == 0)
        #expect(timer.waiting == 0)
    }
}
