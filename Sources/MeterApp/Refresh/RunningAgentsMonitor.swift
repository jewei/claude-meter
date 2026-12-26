import Foundation
import Observation

/// Counts the agents that work on this Mac now, for the menu bar.
///
/// It reads at once when it is turned on and when the display wakes, then every 30 s. Display
/// sleep stops it, as it stops every refresh. While the count is unknown, the last one stays.
@MainActor @Observable
public final class RunningAgentsMonitor {
    public nonisolated static let interval: TimeInterval = 30
    /// How late a read may start, so the system can group its wake-ups.
    public nonisolated static let tolerance: TimeInterval = 5

    /// Zero while the monitor is off.
    public private(set) var count = 0

    @ObservationIgnored private let display: (any DisplayStateMonitoring)?
    @ObservationIgnored private let read: @Sendable () async -> Int?
    @ObservationIgnored private let sleep: @Sendable (TimeInterval) async throws -> Void
    @ObservationIgnored private var isOn = false
    @ObservationIgnored private var polling: Task<Void, Never>?

    /// - Parameter read: Counts the agents now. Nil when the count is unknown.
    public init(
        display: (any DisplayStateMonitoring)?,
        sleep: @escaping @Sendable (TimeInterval) async throws -> Void = {
            try await Task.sleep(for: .seconds($0), tolerance: .seconds(tolerance))
        },
        read: @escaping @Sendable () async -> Int?
    ) {
        self.display = display
        self.sleep = sleep
        self.read = read
        display?.onSleep = { [weak self] in self?.stop() }
        display?.onWake = { [weak self] in self?.start() }
    }

    /// Starts counting, or stops and clears the count.
    public func setOn(_ isOn: Bool) {
        self.isOn = isOn
        if isOn {
            start()
        } else {
            stop()
            show(0)
        }
    }

    private func start() {
        guard isOn, polling == nil, display?.isDisplayAsleep != true else { return }
        polling = Task { [weak self, read, sleep] in
            while !Task.isCancelled {
                let count = await read()
                // A late answer must not come back after the monitor was turned off.
                guard !Task.isCancelled, self != nil else { return }
                if let count { self?.show(count) }
                do { try await sleep(Self.interval) } catch { return }
            }
        }
    }

    private func stop() {
        polling?.cancel()
        polling = nil
    }

    /// Changes ``count`` only when it differs, so an unchanged count never redraws the label.
    private func show(_ count: Int) {
        if count != self.count { self.count = count }
    }
}
