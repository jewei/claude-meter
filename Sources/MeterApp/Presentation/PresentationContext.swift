import Foundation
import MeterDomain

/// Everything a presentation builder may read, captured at one instant.
///
/// Builders are pure: the same context always gives the same model. Views build a context
/// on each render with the current time, so countdowns and staleness stay live.
public struct PresentationContext: Sendable {
    /// Clock skew allowed before a future observation counts as invalid.
    public static let futureTolerance: TimeInterval = 300

    public var settings: Settings
    public var readings: [ProviderID: Reading<ProviderUsage>]
    public var histories: [ProviderID: Reading<ProviderTokenHistory>]
    public var refreshing: Set<ProviderID>
    public var refreshingHistory: Set<ProviderID>
    /// Providers whose reading is still the one saved by an earlier launch
    /// (``UsageStore/restored``). It can lack accounts that are still configured.
    public var restored: Set<ProviderID>
    public var now: Date
    public var calendar: Calendar
    public var isUpdateAvailable: Bool
    /// An observation older than this is stale, even when the last refresh succeeded. The
    /// scheduler sets it from the cadence (``RefreshScheduler/staleAfter(at:)``): 900 s
    /// normally, longer under strain.
    public var staleAfter: TimeInterval
    /// How many agents work on this Mac now (``RunningAgentsMonitor``).
    public var runningAgents: Int

    public init(
        settings: Settings,
        readings: [ProviderID: Reading<ProviderUsage>] = [:],
        histories: [ProviderID: Reading<ProviderTokenHistory>] = [:],
        refreshing: Set<ProviderID> = [],
        refreshingHistory: Set<ProviderID> = [],
        restored: Set<ProviderID> = [],
        now: Date,
        calendar: Calendar = .current,
        isUpdateAvailable: Bool = false,
        staleAfter: TimeInterval = RefreshScheduler.staleAfter,
        runningAgents: Int = 0
    ) {
        self.settings = settings
        self.readings = readings
        self.histories = histories
        self.refreshing = refreshing
        self.refreshingHistory = refreshingHistory
        self.restored = restored
        self.now = now
        self.calendar = calendar
        self.isUpdateAvailable = isUpdateAvailable
        self.staleAfter = staleAfter
        self.runningAgents = runningAgents
    }

    public var thresholds: Thresholds { settings.appearance.thresholds }
    public var showsUsed: Bool { settings.appearance.meterMode == .used }

    /// The provider that owns the menu bar, the hero, and the first card.
    ///
    /// The chosen provider (Claude by default) owns them while it is in use. When it is off or
    /// Claude is not connected, and the other provider that can own the menu bar is in use,
    /// that one owns them, so a Codex-only user never faces an unavailable Claude meter. A
    /// chosen provider that is in use never yields, even while it fails or has no reading.
    public var mainProvider: ProviderID {
        let chosen = settings.menuBar.provider.canOwnMenuBar ? settings.menuBar.provider : .claude
        guard !isEnabled(chosen) else { return chosen }
        return ProviderID.allCases.first { $0 != chosen && $0.canOwnMenuBar && isEnabled($0) }
            ?? chosen
    }

    public func isEnabled(_ provider: ProviderID) -> Bool {
        settings.isInUse(provider)
    }

    /// The first reading of `provider` is on its way: a refresh is in flight and nothing was
    /// read yet. A retry after a failure is not loading, so the failure stays on screen.
    public func isLoadingFirstReading(_ provider: ProviderID) -> Bool {
        refreshing.contains(provider) && readings[provider] == nil
    }

    /// The accounts of an enabled provider as they apply now: display names and plan
    /// overrides applied, staleness combined, and windows resolved.
    public func accounts(for provider: ProviderID) -> [AccountUsage] {
        namedAccounts(for: provider).map { $0.resolved(at: now, isStale: $0.isStale) }
    }

    /// The accounts of an enabled provider as observed, for alerts: display names, plan
    /// overrides, and staleness as in ``accounts(for:)``, but windows as stored, never
    /// resolved. After a reset, resolution shows a synthetic 0%, which is not evidence of a
    /// refill. Untracked accounts are left out: ``accounts(for:)`` keeps them on their card
    /// only until the next refresh drops them.
    public func observedAccounts(for provider: ProviderID) -> [AccountUsage] {
        namedAccounts(for: provider).filter { !settings.isUntracked($0.id, of: provider) }
    }

    /// The shared path of ``accounts(for:)`` and ``observedAccounts(for:)``. Each account
    /// carries the result of ``isStale(_:reading:)`` in `isStale`.
    private func namedAccounts(for provider: ProviderID) -> [AccountUsage] {
        guard isEnabled(provider), let reading = readings[provider], let value = reading.value
        else { return [] }
        return value.accounts.map { account in
            var account = account
            // Claude labels come from folder keys (`work`), so they read better capitalized.
            // Codex folder names are shown as Settings lists them.
            account.name =
                settings.displayName(for: provider, account: account.id)
                ?? (provider == .claude ? Self.friendlyName(account.name) : account.name)
            // The user's pick wins: Claude Code reports the plan of the last sign-in, and
            // Antigravity's CLI reports no plan.
            if provider == .claude, let picked = settings.claude.planOverrides[account.id] {
                account.plan = picked
            } else if provider == .antigravity, let picked = settings.antigravity.planOverride {
                account.plan = picked
            }
            account.isStale = isStale(account, reading: reading)
            return account
        }
    }

    /// Whether the app shows the account as stale: the source marked it
    /// (`AccountUsage.isStale`), the last refresh failed (`Reading.isStale`), or the observation
    /// is more than ``staleAfter`` old or beyond ``futureTolerance`` in the future. The
    /// accounts that ``accounts(for:)`` returns carry the result in `isStale`.
    func isStale(_ account: AccountUsage, reading: Reading<ProviderUsage>) -> Bool {
        if account.isStale || reading.isStale { return true }
        guard let observedAt = account.observedAt else { return false }
        let age = now.timeIntervalSince(observedAt)
        return !age.isFinite || age < -Self.futureTolerance || age > staleAfter
    }

    /// `team-tools` → `Team Tools`, `default` → `Default`.
    static func friendlyName(_ label: String) -> String {
        label.replacingOccurrences(of: "-", with: " ").replacingOccurrences(of: "_", with: " ")
            .split(separator: " ")
            .map { $0.prefix(1).uppercased() + $0.dropFirst() }
            .joined(separator: " ")
    }
}
