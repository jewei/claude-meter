import Foundation
import MeterDomain

/// The account that owns the menu bar, the hero, and the first card.
public struct MainMeter: Equatable, Sendable {
    /// The account that the meter shows, or why it shows none.
    public enum Selection: Equatable, Sendable {
        case account(AccountUsage)
        /// No account: the meter is unavailable for this reason.
        case unavailable(UsageIssue)
    }

    public let provider: ProviderID
    /// Presentation accounts of the provider, in provider order.
    public let accounts: [AccountUsage]
    public let selection: Selection
    /// Why nothing is selected, or the selected account's own issue.
    public let issue: UsageIssue?
    /// The issue is a failure: a failed refresh, an account's own issue, or a missing pinned
    /// account. False when nothing was read yet (also with a pin, and with a pin that only the
    /// reading saved by an earlier launch lacks), when the pinned account is one that the user
    /// does not track, or when no main-capable provider is in use, which are not errors.
    public let hasFailure: Bool
    /// The highest severity of the pinned account, or of every account without a pin.
    public let severity: Severity
    /// A refresh of the provider is in flight.
    public let isRefreshing: Bool
    /// The first reading is on its way
    /// (``PresentationContext/isLoadingFirstReading(_:)``), also the first reading of a pinned
    /// account that the reading saved by an earlier launch lacks.
    public let isLoadingFirstReading: Bool

    /// The account that the meter shows; nil when it is unavailable.
    public var selected: AccountUsage? {
        guard case .account(let account) = selection else { return nil }
        return account
    }

    /// The selected account shows as stale (see ``PresentationContext/isStale(_:reading:)``).
    public var isStale: Bool { selected?.isStale ?? false }

    /// Builds the main meter. An exact pin never falls back to another account, and a missing
    /// selection never falls back to another provider.
    public init(_ context: PresentationContext) {
        let provider = context.mainProvider
        self.provider = provider
        let isRefreshing = context.refreshing.contains(provider)
        self.isRefreshing = isRefreshing
        guard context.isEnabled(provider) else {
            let reason =
                provider == .claude && context.settings.claude.needsConnection
                ? Self.connectClaudeIssue
                : Self.providerOffIssue(provider)
            accounts = []
            selection = .unavailable(reason)
            issue = reason
            hasFailure = false
            severity = .unknown
            isLoadingFirstReading = context.isLoadingFirstReading(provider)
            return
        }
        let accounts = context.accounts(for: provider)
        let pin = context.settings.menuBar.pinnedAccounts[provider]
        let reading = context.readings[provider]
        self.accounts = accounts
        // The archive saves only accounts with an identity owner, so a saved reading that
        // lacks the pinned account cannot show that it is gone. The pin waits for the first
        // refresh, as before any reading. A pin on an account that the user turned off never
        // gets a slot, so nothing waits for it. Turning an account off clears its pin, but
        // stored settings can still hold one.
        let missingPin = pin.flatMap { pin in accounts.contains { $0.id == pin } ? nil : pin }
        let isUntracked =
            missingPin.map { context.settings.isUntracked($0, of: provider) } ?? false
        let awaitsPin = missingPin != nil && !isUntracked && context.restored.contains(provider)
        isLoadingFirstReading =
            context.isLoadingFirstReading(provider) || (awaitsPin && isRefreshing)

        var maxSeverity = Severity.unknown
        for account in accounts where account.hasObservation {
            if let pin, account.id != pin { continue }
            let s = account.severity(context.thresholds)
            if s > maxSeverity { maxSeverity = s }
        }
        severity = maxSeverity

        // A pin selects only its own account, so a selected account is the pinned one.
        if let selected = AccountSelection.primary(in: accounts, pinned: pin) {
            selection = .account(selected)
            issue = selected.issue ?? reading?.issue
            hasFailure = issue != nil
        } else {
            let (reason, isFailure) = Self.reason(
                provider: provider, accounts: accounts, pin: pin, reading: reading,
                awaitsPin: awaitsPin, isUntracked: isUntracked)
            selection = .unavailable(reason)
            issue = reason
            hasFailure = isFailure
        }
    }

    private static let connectClaudeIssue = UsageIssue(
        "Connect Claude in Settings > Data.", needsAction: true)

    private static let offIssues: [ProviderID: UsageIssue] = Dictionary(
        uniqueKeysWithValues: ProviderID.allCases.map {
            (
                $0,
                UsageIssue(
                    "\($0.displayName) is off. Turn it on in Settings > Data.", needsAction: true)
            )
        })

    private static let noReadingIssues: [ProviderID: UsageIssue] = Dictionary(
        uniqueKeysWithValues: ProviderID.allCases.map {
            ($0, UsageIssue("\($0.displayName) has no usage reading yet."))
        })

    private static let untrackedIssues: [ProviderID: UsageIssue] = Dictionary(
        uniqueKeysWithValues: ProviderID.allCases.map {
            (
                $0,
                UsageIssue(
                    "The selected \($0.displayName) account is not tracked. Turn it on in Settings > Data.",
                    needsAction: true)
            )
        })

    private static let missingPinIssues: [ProviderID: UsageIssue] = Dictionary(
        uniqueKeysWithValues: ProviderID.allCases.map {
            ($0, UsageIssue("The selected \($0.displayName) account is no longer configured."))
        })

    private static let pinNoReadingIssues: [ProviderID: UsageIssue] = Dictionary(
        uniqueKeysWithValues: ProviderID.allCases.map {
            ($0, UsageIssue("The selected \($0.displayName) account has no usage reading."))
        })

    private static func providerOffIssue(_ provider: ProviderID) -> UsageIssue {
        offIssues[provider]
            ?? UsageIssue(
                "\(provider.displayName) is off. Turn it on in Settings > Data.", needsAction: true)
    }

    /// Why no account is selected, and whether that is a failure.
    private static func reason(
        provider: ProviderID, accounts: [AccountUsage], pin: AccountID?,
        reading: Reading<ProviderUsage>?, awaitsPin: Bool, isUntracked: Bool
    ) -> (UsageIssue, Bool) {
        let noReading =
            noReadingIssues[provider]
            ?? UsageIssue("\(provider.displayName) has no usage reading yet.")
        // Before the first reading (a launch without a saved one, a source switched on, or a
        // reconnect), a pin cannot be missing yet: nothing was read to look for it in. A
        // reading saved by an earlier launch that lacks the pin cannot show it either.
        guard let reading, !awaitsPin else { return (noReading, false) }
        // The user's choice, not a failure. A failed refresh still shows as a notice.
        if isUntracked {
            let untracked =
                untrackedIssues[provider]
                ?? UsageIssue(
                    "The selected \(provider.displayName) account is not tracked. Turn it on in Settings > Data.",
                    needsAction: true)
            return (untracked, false)
        }
        if let pin {
            guard let pinned = accounts.first(where: { $0.id == pin }) else {
                let missing =
                    missingPinIssues[provider]
                    ?? UsageIssue(
                        "The selected \(provider.displayName) account is no longer configured.")
                return (reading.issue ?? missing, true)
            }
            if let issue = pinned.issue ?? reading.issue { return (issue, true) }
            let pinNoReading =
                pinNoReadingIssues[provider]
                ?? UsageIssue("The selected \(provider.displayName) account has no usage reading.")
            return (pinNoReading, false)
        }
        if let issue = reading.issue ?? accounts.lazy.compactMap(\.issue).first {
            return (issue, true)
        }
        return (noReading, false)
    }

    /// The card that the main meter owns.
    public var cardID: CardID? {
        selected.map { .account(provider, $0.id) }
    }
}
