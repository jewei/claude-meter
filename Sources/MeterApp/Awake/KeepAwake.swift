import Foundation
import MeterDomain
import MeterPlatform
import Observation

/// Keeps the Mac awake for as long as the user asked (``KeepAwakeSettings``), also with the
/// lid shut, but only while it is plugged in.
///
/// While it is on, it checks at least every 30 s, also while the display sleeps, and renews a
/// short lease with the root daemon. A quit or a crash needs no cleanup: the lease runs out, and
/// the daemon lets the Mac sleep.
@MainActor @Observable
public final class KeepAwake {
    public enum Status: Equatable, Sendable {
        case off
        case starting
        /// The user must allow the daemon in System Settings, once.
        case needsApproval
        case awake
        /// The Mac may sleep now. It stays awake again when the reason goes away.
        case resting(AwakeRule.Reason)
        /// It turned itself off. The text says why.
        case failed(String)
    }

    /// Everything that ``KeepAwake`` takes from outside.
    struct Dependencies {
        var daemon: any AwakeControlling
        /// How many agents work now. Nil when that is unknown.
        var workingAgents: @Sendable () async -> Int? = { nil }
        /// Takes the reading before this one.
        var condition: @Sendable (MacCondition) -> MacCondition = MacCondition.current(after:)
        /// One element each time the lid or the power adapter changes.
        var lidChanges: @Sendable () -> AsyncStream<Void> = LidMonitor.changes
        var turnDisplayOff: @Sendable () async -> Void = DisplaySleep.start
        var now: @Sendable () -> Date = { Date() }
        var sleep: @Sendable (TimeInterval) async throws -> Void = {
            try await Task.sleep(for: .seconds($0))
        }
    }

    nonisolated static let checkInterval: TimeInterval = 30
    /// How often it looks for an agent that starts. People prompt an agent and then shut the
    /// lid.
    nonisolated static let agentInterval: TimeInterval = 5
    /// How often it looks for an external display that is missing.
    nonisolated static let displayInterval: TimeInterval = 5
    /// How often it looks whether the user has allowed the daemon.
    nonisolated static let approvalInterval: TimeInterval = 2
    /// How long it waits after the lid shuts. macOS ignores a request to turn the display off
    /// while it still handles the lid.
    nonisolated static let lidDelay: TimeInterval = 1
    /// What each check asks of the daemon, so three checks in a row may fail.
    nonisolated static let lease: TimeInterval = 120
    /// Nobody uses the Mac from another computer any more when there was no input for this long.
    nonisolated static let remoteIdleTime: TimeInterval = 5 * 60

    public private(set) var status = Status.off
    /// How many agents worked at the last check. Nil while the agents do not matter, and until
    /// they were counted.
    public private(set) var workingAgents: Int?

    @ObservationIgnored private let settings: SettingsStore
    @ObservationIgnored private let dependencies: Dependencies
    /// The daemon keeps the Mac awake until then, unless a check renews it.
    @ObservationIgnored private var heldUntil: Date?
    @ObservationIgnored private var lastAgentWork: Date
    /// The Mac at the last check.
    @ObservationIgnored private var condition = MacCondition()
    /// When the display was last turned off for this shut lid.
    @ObservationIgnored private var displayOffAt: Date?
    /// Without it, App Nap can delay the checks of an app that shows no window.
    @ObservationIgnored private var activity: (any NSObjectProtocol)?
    @ObservationIgnored private var lidWatch: Task<Void, Never>?
    @ObservationIgnored private var checks: Task<Void, Never>?
    @ObservationIgnored private var pause: Task<Void, Never>?
    /// The request changed since the last check began.
    @ObservationIgnored private var isStale = false

    init(settings: SettingsStore, dependencies: Dependencies) {
        self.settings = settings
        self.dependencies = dependencies
        lastAgentWork = dependencies.now()
    }

    private var request: KeepAwakeSettings { settings.settings.keepAwake }

    // MARK: - The checks

    /// Continues what was on when the app last ran.
    func start() {
        if request.isOn { checkNow() }
    }

    /// Follows a change of the user's request at once.
    func requestDidChange(from old: KeepAwakeSettings, to new: KeepAwakeSettings) {
        guard old != new else { return }
        // Agents that start a minute after the switch count too.
        if new.watchesAgents, !old.watchesAgents { lastAgentWork = dependencies.now() }
        if !new.watchesAgents { workingAgents = nil }
        if new.isOn, !old.isOn { status = .starting }
        checkNow()
    }

    private func checkNow() {
        isStale = true
        pause?.cancel()
        guard checks == nil else { return }
        checks = Task {
            while isStale || request.isOn {
                isStale = false
                await check()
                if !isStale, request.isOn { await waitForNextCheck() }
            }
            checks = nil
        }
    }

    private func waitForNextCheck() async {
        let interval =
            switch status {
            case .needsApproval: Self.approvalInterval
            case .resting(.agentsFinished): Self.agentInterval
            case .awake where condition.isDisplayMissing: Self.displayInterval
            default: Self.checkInterval
            }
        let pause = Task { [sleep = dependencies.sleep] in _ = try? await sleep(interval) }
        self.pause = pause
        await pause.value
        self.pause = nil
    }

    private func check() async {
        updateActivity()
        updateLidWatch()
        guard request.isOn else {
            await letSleep()
            // A failure turns the request off, and its text stays until the next request.
            if case .failed = status {} else { status = .off }
            return
        }
        if request.watchesAgents { await countAgents() }
        condition = dependencies.condition(condition)
        let decision = AwakeRule.decide(
            end: request.end, lastAgentWork: request.watchesAgents ? lastAgentWork : nil,
            isOnBattery: condition.isOnBattery, batteryCharge: condition.batteryCharge,
            isHot: condition.isHot, now: dependencies.now())
        switch decision {
        case .stayAwake:
            await stayAwake()
        case .maySleep(let reason):
            await letSleep()
            status = .resting(reason)
        case .over:
            settings.update { $0.keepAwake.isOn = false }
            await letSleep()
            status = .off
        }
    }

    private func updateActivity() {
        if request.isOn, activity == nil {
            activity = ProcessInfo.processInfo.beginActivity(
                options: .userInitiatedAllowingIdleSystemSleep, reason: "Keep awake is on")
        } else if !request.isOn, let ended = activity {
            ProcessInfo.processInfo.endActivity(ended)
            activity = nil
        }
    }

    private func updateLidWatch() {
        if request.isOn, lidWatch == nil {
            lidWatch = Task { [weak self, dependencies] in
                for await _ in dependencies.lidChanges() {
                    try? await dependencies.sleep(Self.lidDelay)
                    guard !Task.isCancelled else { return }
                    self?.checkNow()
                }
            }
        } else if !request.isOn {
            lidWatch?.cancel()
            lidWatch = nil
        }
    }

    private func countAgents() async {
        guard let count = await dependencies.workingAgents(), request.watchesAgents else { return }
        workingAgents = count
        if count > 0 { lastAgentWork = dependencies.now() }
    }

    // MARK: - The daemon

    private var isHolding: Bool {
        heldUntil.map { $0 > dependencies.now() } ?? false
    }

    private func stayAwake() async {
        // A sleeping Mac wakes for moments by itself, also when its charger is plugged in. This
        // keeps a Mac awake, but it never wakes one. A Mac whose sleep is held off is awake.
        guard !condition.isDarkWake || condition.isSleepDisabled else { return }
        let wasHolding = isHolding
        do {
            if !wasHolding, try await !isApproved() {
                status = .needsApproval
                return
            }
            try await renew(mayRegisterAgain: !wasHolding)
        } catch {
            Log(.app).error("The Mac could not be kept awake", error)
            // The next checks try again while the lease still runs.
            if !isHolding { fail(error) }
            return
        }
        status = .awake
        heldUntil = dependencies.now().addingTimeInterval(Self.lease)
        await turnDisplayOff()
    }

    /// Whether the user has allowed the daemon. The first time, this makes macOS ask.
    private func isApproved() async throws -> Bool {
        let daemon = dependencies.daemon
        if await daemon.approval() == .notRegistered { try await daemon.register() }
        switch await daemon.approval() {
        case .approved: return true
        case .waiting: return false
        case .notRegistered: throw UnavailableError()
        }
    }

    private func renew(mayRegisterAgain: Bool) async throws {
        let daemon = dependencies.daemon
        do {
            try await daemon.stayAwake(for: Self.lease)
        } catch let error as AwakeDaemonClient.RefusedError {
            throw error
        } catch  where mayRegisterAgain {
            // There was no valid answer. After an update of the app, the daemon of the old one
            // still runs, and its answers do not pass the check of its signature.
            Log(.app).warning("Registering the daemon again: \(error.localizedDescription)")
            try await daemon.registerAgain(sleep: dependencies.sleep)
            try await daemon.stayAwake(for: Self.lease)
        }
    }

    private func letSleep() async {
        displayOffAt = nil
        guard heldUntil != nil else { return }
        heldUntil = nil
        do {
            try await dependencies.daemon.letSleep()
        } catch {
            // The daemon does it by itself when the lease runs out.
            Log(.app).error("The daemon did not answer the request to let the Mac sleep", error)
        }
    }

    /// Turns the display off when the lid shuts, which also locks the screen. macOS does both as
    /// part of the sleep that is held off now.
    ///
    /// The request can fail, and another app or a message can turn the display on again. So a
    /// display that is on goes off again. Input since then means that somebody uses the Mac from
    /// another computer, and needs the display.
    private func turnDisplayOff() async {
        guard condition.hidesDisplays else {
            displayOffAt = nil
            return
        }
        let now = dependencies.now()
        if let displayOffAt {
            let hadInput = condition.idleTime < now.timeIntervalSince(displayOffAt)
            let isInUse = hadInput && condition.idleTime < Self.remoteIdleTime
            guard condition.isDisplayOn, !isInUse else { return }
        }
        displayOffAt = now
        await dependencies.turnDisplayOff()
    }

    private func fail(_ error: any Error) {
        heldUntil = nil
        status = .failed(error.localizedDescription)
        settings.update { $0.keepAwake.isOn = false }
    }

    /// macOS took the registration but still does not know the daemon.
    struct UnavailableError: Error, LocalizedError {
        var errorDescription: String? {
            "This copy of Claude Meter cannot keep the Mac awake. Move it to Applications first."
        }
    }
}
