import Foundation
import MeterPlatform
import MeterTestSupport

@testable import MeterApp

/// The root daemon as launchd and the user leave it.
final class FakeAwakeDaemon: AwakeControlling {
    enum Call: Equatable {
        case register, registerAgain, stayAwake, letSleep
    }

    struct NoAnswer: Error {}

    private struct State: Sendable {
        var approval = AwakeDaemonClient.Approval.approved
        /// What macOS says after the app registered the daemon.
        var approvalAfterRegistration = AwakeDaemonClient.Approval.waiting
        /// The errors of the next requests to stay awake.
        var failures: [any Error] = []
        var gate: Gate?
        var calls: [Call] = []
        /// Sleep is held off.
        var isOn = false
    }

    private let state = Locked(State())

    var calls: [Call] { state.value.calls }
    var isOn: Bool { state.value.isOn }
    func setIsOn(_ isOn: Bool) { state.withLock { $0.isOn = isOn } }

    func approve() { set(.approved) }
    func set(_ approval: AwakeDaemonClient.Approval) { state.withLock { $0.approval = approval } }
    func setApprovalAfterRegistration(_ approval: AwakeDaemonClient.Approval) {
        state.withLock { $0.approvalAfterRegistration = approval }
    }
    func fail(_ failures: any Error...) { state.withLock { $0.failures = failures } }
    /// Holds the requests to stay awake until the gate opens.
    func hold(at gate: Gate) { state.withLock { $0.gate = gate } }

    func approval() async -> AwakeDaemonClient.Approval { state.value.approval }

    func register() async throws {
        state.withLock {
            $0.calls.append(.register)
            $0.approval = $0.approvalAfterRegistration
        }
    }

    func registerAgain() async throws { state.withLock { $0.calls.append(.registerAgain) } }

    func stayAwake(for seconds: TimeInterval) async throws {
        let failure = state.withLock { state in
            state.calls.append(.stayAwake)
            return state.failures.isEmpty ? nil : state.failures.removeFirst()
        }
        await state.value.gate?.wait()
        if let failure { throw failure }
        setIsOn(true)
    }

    func letSleep() async throws {
        state.withLock {
            $0.calls.append(.letSleep)
            $0.isOn = false
        }
    }
}

/// A wait that ends when a test fires it, or when the app cancels it.
final class CancellableTimer: Sendable {
    private struct Wait: Sendable {
        let interval: TimeInterval
        let gate: Gate
    }

    private let waits = Locked<[Wait]>([])
    private let requested = Locked<[TimeInterval]>([])

    /// The length of every wait, in order.
    var intervals: [TimeInterval] { requested.value }

    var sleep: @Sendable (TimeInterval) async throws -> Void {
        { [waits, requested] interval in
            let gate = Gate()
            waits.withLock { $0.append(Wait(interval: interval, gate: gate)) }
            requested.withLock { $0.append(interval) }
            await withTaskCancellationHandler {
                await gate.wait()
            } onCancel: {
                gate.open()
            }
            try Task.checkCancellation()
        }
    }

    /// Ends the waits of `interval`, or every wait.
    func fire(_ interval: TimeInterval? = nil) {
        let fired = waits.withLock { waits in
            let fired = waits.filter { interval == nil || $0.interval == interval }
            waits.removeAll { interval == nil || $0.interval == interval }
            return fired
        }
        for wait in fired { wait.gate.open() }
    }
}
