import Dispatch
import Foundation

/// Runs synchronous work that can block, such as a file, SQLite, or Keychain read, without
/// blocking Swift's cooperative threads.
///
/// A read can block forever, for example on a FIFO or a stuck network volume. The caller gets
/// a ``TimeoutError`` at the limit, also when blocked work fills every worker thread, because
/// the timers run on their own serial queue, which always gets a thread. Work whose caller
/// gave up before the work started never runs: the pool marks it to skip before the caller
/// hears that the wait ended. Work that already runs is abandoned: it keeps its thread until
/// it ends.
///
/// Each pool caps its abandoned work. While ``capacity`` abandoned operations still run, new
/// work fails at once with ``BusyError``, so a stuck volume cannot pile up threads. Work in
/// progress is not capped by the pool; the system thread pool bounds it, and the timers still
/// fire when it is full. Quota reads use ``shared`` (the static ``run(timeout:_:)``); history
/// scans use ``history``, so stuck history folders cannot make quota reads fail.
public final class BlockingIO: Sendable {
    /// Too much abandoned work is still running. Try again later.
    public struct BusyError: Error, LocalizedError, Sendable {
        public var errorDescription: String? {
            "Too many earlier reads are still waiting. Try again later."
        }
    }

    /// Lets long-running work stop early after the caller gave up.
    public struct Cancellation: Sendable {
        fileprivate let flag = Locked(false)

        public var isCancelled: Bool { flag.value }

        /// A cancellation that is already set, for tests of work that checks it.
        static var cancelled: Cancellation {
            let cancellation = Cancellation()
            cancellation.flag.withLock { $0 = true }
            return cancellation
        }
    }

    /// The pool for quota reads: credentials, auth files, databases, and the reading archive.
    public static let shared = BlockingIO(label: "quota", qos: .userInitiated)
    /// The pool for local history scans.
    public static let history = BlockingIO(label: "history", qos: .utility)

    /// The most abandoned operations that may still hold threads. New work fails fast beyond
    /// this, so a stuck volume cannot exhaust the thread pool.
    public let capacity: Int

    private let queue: DispatchQueue
    private let abandoned = Locked(Abandoned())
    /// Serial queues are overcommit queues: they get a thread even when blocked work fills the
    /// pool, so a timeout always fires.
    private static let timers = DispatchQueue(
        label: "com.jewei.claudemeter.blocking-io.timers", qos: .utility)

    /// Starts the time limit of one call: `expire` runs after `limit`. `key` is the key of
    /// the call, or nil. Returns a closure that cancels the timer when the call finishes first,
    /// or nil for a test limit with nothing to cancel. A call starts its limit before its work
    /// can start.
    typealias TimeLimit =
        @Sendable (
            _ limit: Duration, _ key: String?, _ expire: @escaping @Sendable () -> Void
        ) -> (@Sendable () -> Void)?

    /// The time limit of the app: a cancellable timer on a serial queue, which gets a thread
    /// even when blocked work fills the global pool. Cancelling it when work finishes avoids
    /// keeping thousands of timers alive across a history scan.
    static let realTime: TimeLimit = { limit, _, expire in
        let timer = DispatchSource.makeTimerSource(queue: BlockingIO.timers)
        timer.schedule(deadline: .now() + limit.timeInterval)
        timer.setEventHandler {
            timer.cancel()
            expire()
        }
        timer.resume()
        return { timer.cancel() }
    }

    private let timeLimit: TimeLimit

    private struct Abandoned: Sendable {
        var count = 0
        /// Keys of work that passed its time limit and still runs, with how many operations
        /// hold each key.
        var stuckKeys: [String: Int] = [:]
    }

    /// Tests pass a serial queue to hold work back deterministically.
    /// `timeLimit` starts the time limit of each call. A test can pass one that ends a wait
    /// only when the test says, so load on the machine cannot make a call time out.
    init(
        label: String, capacity: Int = 16, qos: DispatchQoS = .utility,
        attributes: DispatchQueue.Attributes = .concurrent,
        timeLimit: @escaping TimeLimit = BlockingIO.realTime
    ) {
        self.capacity = capacity
        self.timeLimit = timeLimit
        queue = DispatchQueue(
            label: "com.jewei.claudemeter.blocking-io.\(label)", qos: qos,
            attributes: attributes)
    }

    /// Runs `work` in the ``shared`` pool. See ``run(timeout:key:_:)``.
    public static func run<Value: Sendable>(
        timeout: Duration,
        _ work: @escaping @Sendable (Cancellation) throws -> Value
    ) async throws -> Value {
        try await shared.run(timeout: timeout, work)
    }

    /// Abandoned operations that still hold threads.
    public var abandonedCount: Int { abandoned.value.count }

    /// Whether work that was started with `key` passed its time limit and still runs. A caller
    /// can skip that resource instead of abandoning one more thread on it.
    public func isStuck(_ key: String) -> Bool {
        abandoned.value.stuckKeys[key] != nil
    }

    /// How a call waits when the pool is full, because a slow volume can still free a thread.
    struct BusyWait: Sendable {
        /// Tries after the first one.
        let retries: Int
        /// Waits between two tries. It throws `CancellationError` when the task is cancelled,
        /// which ends the wait.
        let pause: @Sendable () async throws -> Void

        /// `retries` more tries, `delay` apart.
        static func retries(_ retries: Int, every delay: Duration) -> BusyWait {
            BusyWait(retries: retries) { try await Task.sleep(for: delay) }
        }
    }

    /// Runs `work` like ``run(timeout:key:_:)``, but a full pool is tried again as `busyWait`
    /// says. Cancellation ends the wait.
    func run<Value: Sendable>(
        timeout: Duration, key: String, busyWait: BusyWait,
        _ work: @escaping @Sendable (Cancellation) throws -> Value
    ) async throws -> Value {
        var attempts = 0
        while true {
            do {
                return try await run(timeout: timeout, key: key, work)
            } catch is BusyError where attempts < busyWait.retries {
                attempts += 1
                try await busyWait.pause()
            }
        }
    }

    /// Runs `work` on a pool thread and returns its result, or throws ``TimeoutError`` after
    /// `timeout`, `CancellationError` when the task is cancelled, or ``BusyError`` at once when
    /// the pool is full.
    ///
    /// `key` names the resource that the work touches, such as a file path, for
    /// ``isStuck(_:)``.
    public func run<Value: Sendable>(
        timeout: Duration, key: String? = nil,
        _ work: @escaping @Sendable (Cancellation) throws -> Value
    ) async throws -> Value {
        try Task.checkCancellation()
        guard abandoned.value.count < capacity else { throw BusyError() }

        let cancellation = Cancellation()
        let outcome = Outcome<Value>()
        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                // A caller cancelled before this point already has its error. Nothing runs.
                guard outcome.install(continuation) else { return }
                // The limit starts before the work can start, so the work never runs without
                // it. A limit that ends before the work starts abandons the work, which then
                // skips and releases itself.
                let cancelTimer = timeLimit(timeout, key) { [self] in
                    giveUp(outcome, cancellation, stuckKey: key, TimeoutError(limit: timeout))
                }
                if let cancelTimer { outcome.setCancelTimer(cancelTimer) }
                queue.async { [self] in
                    // The flag is set before the caller hears that it gave up, so work that
                    // reads it unset starts before that, and work that reads it set is skipped.
                    let result: Result<Value, any Error> =
                        cancellation.isCancelled
                        ? .failure(CancellationError()) : Result { try work(cancellation) }
                    outcome.end(with: result, release: release)
                }
            }
        } onCancel: {
            giveUp(outcome, cancellation, stuckKey: nil, CancellationError())
        }
    }

    private func giveUp<Value>(
        _ outcome: Outcome<Value>, _ cancellation: Cancellation, stuckKey: String?,
        _ error: any Error
    ) {
        outcome.giveUp(
            with: error, stuckKey: stuckKey, cancellation: cancellation, abandon: abandon)
    }

    private func abandon(_ stuckKey: String?) {
        abandoned.withLock { state in
            state.count += 1
            if let stuckKey { state.stuckKeys[stuckKey, default: 0] += 1 }
        }
    }

    private func release(_ stuckKey: String?) {
        abandoned.withLock { state in
            state.count -= 1
            guard let stuckKey, let count = state.stuckKeys[stuckKey] else { return }
            state.stuckKeys[stuckKey] = count > 1 ? count - 1 : nil
        }
    }

    /// Resumes a continuation once, whichever of result, timeout, or cancellation comes first,
    /// and tracks whether the work is abandoned.
    ///
    /// The pool's counts change under this lock, so the release of abandoned work always
    /// follows its abandonment.
    private final class Outcome<Value: Sendable>: Sendable {
        private struct State: Sendable {
            var continuation: CheckedContinuation<Value, any Error>?
            var early: Result<Value, any Error>?
            var isFinished = false
            /// Set while the work runs after its caller gave up, with its stuck key.
            var abandonment: Abandonment?
            /// Cancels the call's timeout timer as soon as the wait ends.
            var cancelTimer: (@Sendable () -> Void)?
        }

        private struct Abandonment: Sendable {
            let stuckKey: String?
        }

        private let state = Locked<State>(State())

        /// Stores `cancel`, or runs it immediately when the wait already ended.
        func setCancelTimer(_ cancel: @escaping @Sendable () -> Void) {
            let shouldCancelNow = state.withLock { state -> Bool in
                if state.isFinished { return true }
                state.cancelTimer = cancel
                return false
            }
            if shouldCancelNow { cancel() }
        }

        /// Returns false when the caller gave up before it started to wait. The continuation
        /// is then resumed at once, and the work must not start.
        func install(_ continuation: CheckedContinuation<Value, any Error>) -> Bool {
            let early = state.withLock { state -> Result<Value, any Error>? in
                guard let early = state.early else {
                    state.continuation = continuation
                    return nil
                }
                return early
            }
            guard let early else { return true }
            continuation.resume(with: early)
            return false
        }

        /// Ends the wait with `error`, unless the work ended first. When the work was handed
        /// to the queue, it is abandoned: `abandon` runs with `stuckKey`.
        ///
        /// Sets `cancellation` in the same locked step, before the caller hears of `error`.
        /// So work that reads it unset started before the caller gave up, and work that reads
        /// it set finds its abandonment in ``end(with:release:)``. The flag's lock is taken
        /// inside this lock, never the other way around.
        func giveUp(
            with error: any Error, stuckKey: String?, cancellation: Cancellation,
            abandon: @Sendable (String?) -> Void
        ) {
            let (continuation, cancelTimer) = state.withLock {
                state -> (CheckedContinuation<Value, any Error>?, (@Sendable () -> Void)?) in
                guard !state.isFinished else { return (nil, nil) }
                state.isFinished = true
                let cancel = state.cancelTimer
                state.cancelTimer = nil
                cancellation.flag.withLock { $0 = true }
                guard let continuation = state.continuation else {
                    state.early = .failure(error)
                    return (nil, cancel)
                }
                state.continuation = nil
                state.abandonment = Abandonment(stuckKey: stuckKey)
                abandon(stuckKey)
                return (continuation, cancel)
            }
            cancelTimer?()
            continuation?.resume(throwing: error)
        }

        /// Delivers the result of the work, or releases the work when its caller gave up.
        func end(with result: Result<Value, any Error>, release: @Sendable (String?) -> Void) {
            let (continuation, cancelTimer) = state.withLock {
                state -> (CheckedContinuation<Value, any Error>?, (@Sendable () -> Void)?) in
                if let abandonment = state.abandonment {
                    state.abandonment = nil
                    release(abandonment.stuckKey)
                    return (nil, nil)
                }
                guard !state.isFinished else { return (nil, nil) }
                state.isFinished = true
                let cancel = state.cancelTimer
                state.cancelTimer = nil
                defer { state.continuation = nil }
                return (state.continuation, cancel)
            }
            cancelTimer?()
            continuation?.resume(with: result)
        }
    }
}

extension Duration {
    /// The duration in seconds.
    public var timeInterval: TimeInterval {
        let (seconds, attoseconds) = components
        return TimeInterval(seconds) + TimeInterval(attoseconds) / 1e18
    }
}
