import Foundation
import MeterPlatform
import MeterTestSupport

@testable import MeterApp

/// The root daemon as launchd and the user leave it.
final class FakeAwakeDaemon: AwakeControlling {
    enum Call: Equatable {
        case register, unregister, stayAwake, letSleep
    }

    struct NoAnswer: Error {}
    /// macOS still knows the daemon that the app registers.
    struct NotPermitted: Error {}

    private struct State: Sendable {
        var approval = AwakeDaemonClient.Approval.approved
        /// What macOS says after the app registered the daemon.
        var approvalAfterRegistration = AwakeDaemonClient.Approval.waiting
        /// macOS says that it has unregistered the daemon before it has.
        var unregistersLate = false
        /// The errors of the next requests to stay awake.
        var failures: [any Error] = []
        var gate: Gate?
        var calls: [Call] = []
    }

    private let state = Locked(State())

    var calls: [Call] { state.value.calls }

    func approve() { set(.approved) }
    func set(_ approval: AwakeDaemonClient.Approval) { state.withLock { $0.approval = approval } }
    func setApprovalAfterRegistration(_ approval: AwakeDaemonClient.Approval) {
        state.withLock { $0.approvalAfterRegistration = approval }
    }
    /// The daemon stays known after it was unregistered, until the test changes the approval.
    func unregisterLate() { state.withLock { $0.unregistersLate = true } }
    func fail(_ failures: any Error...) { state.withLock { $0.failures = failures } }
    /// Holds the requests to stay awake until the gate opens.
    func hold(at gate: Gate) { state.withLock { $0.gate = gate } }

    func approval() async -> AwakeDaemonClient.Approval { state.value.approval }

    func register() async throws {
        let isAccepted = state.withLock { state in
            state.calls.append(.register)
            guard state.approval == .notRegistered else { return false }
            state.approval = state.approvalAfterRegistration
            return true
        }
        guard isAccepted else { throw NotPermitted() }
    }

    func unregister() async throws {
        state.withLock {
            $0.calls.append(.unregister)
            if !$0.unregistersLate { $0.approval = .notRegistered }
        }
    }

    func stayAwake(for seconds: TimeInterval) async throws {
        let failure = state.withLock { state in
            state.calls.append(.stayAwake)
            return state.failures.isEmpty ? nil : state.failures.removeFirst()
        }
        await state.value.gate?.wait()
        if let failure { throw failure }
    }

    func letSleep() async throws { state.withLock { $0.calls.append(.letSleep) } }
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
