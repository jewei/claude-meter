import Foundation
import MeterDomain
import MeterPlatform

/// Claude quota: one account per Claude Code config dir, or one manual login.
///
/// The provider keeps no usage of its own. Each refresh receives the reading that the app holds
/// and returns every configured account. See `docs/providers/claude-oauth.md` for the external
/// contracts and rules.
public final class ClaudeProvider: UsageProvider, DiagnosticsReporting {
    /// Always ``ProviderID/claude``.
    public var id: ProviderID { .claude }

    let configuration: @Sendable () async -> ClaudeConfiguration
    let home: URL
    let now: @Sendable () -> Date
    let limits: ClaudeLimits
    let gate: RateLimitGate
    let keychain: ClaudeCodeKeychain
    let vault: ManualCredentialVault
    let manualLogin: ManualLogin
    let api: UsageAPI
    let automatic: AutomaticRefresh
    let manual: ManualRefresh
    let lastRefresh = RefreshRecord()
    /// The version 3 manual item is deleted at the first fetch of each launch.
    private let hasRemovedVersion3Item = Locked(false)

    /// - Parameters:
    ///   - configuration: The user's Claude settings, read at the start of each operation.
    ///   - keychain: Reads Claude Code's items and owns the manual item.
    ///   - http: Sends usage and token requests.
    ///   - store: Keeps the HTTP 429 deadline across relaunch.
    ///   - home: The folder that holds `~/.claude*` config dirs.
    ///   - now: The clock.
    public convenience init(
        configuration: @escaping @Sendable () async -> ClaudeConfiguration,
        keychain: any Keychain = SystemKeychain(),
        http: any HTTPClient = URLSessionHTTPClient.shared,
        store: any KeyValueStore,
        home: URL = FileManager.default.homeDirectoryForCurrentUser,
        now: @escaping @Sendable () -> Date = Date.init
    ) {
        self.init(
            configuration: configuration, keychain: keychain, http: http, store: store, home: home,
            now: now, keychainUser: ClaudeCodeKeychain.currentUser, limits: ClaudeLimits())
    }

    init(
        configuration: @escaping @Sendable () async -> ClaudeConfiguration,
        keychain: any Keychain,
        http: any HTTPClient,
        store: any KeyValueStore,
        home: URL,
        now: @escaping @Sendable () -> Date,
        keychainUser: String,
        limits: ClaudeLimits,
        scan: @escaping AutomaticRefresh.Scan = ConfigDirectoryScanner.discover(
            home:configuration:),
        uptime: @escaping @Sendable () -> ContinuousClock.Instant = { .now },
        sleepUntil: @escaping @Sendable (ContinuousClock.Instant) async throws -> Void = {
            try await Task.sleep(until: $0)
        },
        keychainTimeLimit: @escaping ManualCredentialVault.TimeLimit =
            ManualCredentialVault.realTime
    ) {
        self.configuration = configuration
        self.home = home
        self.now = now
        self.limits = limits
        gate = RateLimitGate(store: store, now: now())
        self.keychain = ClaudeCodeKeychain(
            keychain: keychain, user: keychainUser, timeout: limits.localRead)
        vault = ManualCredentialVault(
            keychain: keychain, timeout: limits.localRead, writeTimeout: limits.keychainWrite,
            timeLimit: keychainTimeLimit)
        manualLogin = ManualLogin(
            vault: vault, refresher: TokenRefresher(http: http, now: now), now: now)
        api = UsageAPI(http: http, gate: gate, now: now)
        automatic = AutomaticRefresh(
            home: home, keychain: self.keychain,
            logins: LoginReader(keychain: self.keychain, fileTimeout: limits.localRead), api: api,
            now: now, limits: limits, scan: scan, uptime: uptime, sleepUntil: sleepUntil)
        manual = ManualRefresh(login: manualLogin, api: api, now: now)
    }

    /// Drops accounts that left the configuration and observations whose login changed.
    /// Uses local reads only.
    public func reconcile(_ previous: ProviderUsage?) async -> ProviderUsage? {
        guard let previous else { return nil }
        let configuration = await configuration()
        switch configuration.connection {
        case .off: return nil
        case .automatic: return await automatic.reconcile(configuration, previous: previous)
        case .manual: return await manual.reconcile(previous: previous)
        }
    }

    /// Reads every configured account. Throws ``ProviderError`` when Claude is not connected,
    /// while the HTTP 429 gate is closed, or when the whole refresh fails.
    public func fetch(previous: ProviderUsage?) async throws -> ProviderUsage {
        try await fetchInternal(previous: previous, onReconciled: nil)
    }

    public func fetch(
        previous: ProviderUsage?,
        onReconciled: @escaping @Sendable (ProviderUsage?) async -> Void
    ) async throws -> ProviderUsage {
        try await fetchInternal(previous: previous, onReconciled: onReconciled)
    }

    private func fetchInternal(
        previous: ProviderUsage?,
        onReconciled: (@Sendable (ProviderUsage?) async -> Void)?
    ) async throws -> ProviderUsage {
        let isFirstFetch = hasRemovedVersion3Item.withLock { done in
            defer { done = true }
            return !done
        }
        if isFirstFetch { try await vault.removeVersion3Item() }
        let configuration = await configuration()
        let automatic = automatic
        let manual = manual
        do {
            switch configuration.connection {
            case .off:
                if previous != nil, let onReconciled {
                    await onReconciled(nil)
                }
                throw ProviderError(
                    AccountFailure.notConnectedMessage, needsAction: true, keepsLastReading: false)
            case .automatic:
                // Each account has its own deadline inside the refresh budget; this is only a
                // safety net.
                let result = try await withDeadline(limits.safetyNet) {
                    try await automatic.fetch(
                        configuration, previous: previous, onReconciled: onReconciled)
                }
                lastRefresh.record(result.usage, activeID: result.activeID, at: now())
                return result.usage
            case .manual:
                let effectivePrevious: ProviderUsage?
                if let previous, let onReconciled {
                    let reconciled = await manual.reconcile(previous: previous)
                    effectivePrevious = reconciled
                    if reconciled != previous { await onReconciled(reconciled) }
                } else {
                    effectivePrevious = previous
                }
                let usage = try await withDeadline(limits.refresh) {
                    try await manual.fetch(previous: effectivePrevious)
                }
                lastRefresh.record(usage, activeID: ManualRefresh.accountID, at: now())
                return usage
            }
        } catch let error as TimeoutError {
            let failure = ProviderError(
                "Could not refresh Claude usage. \(error.localizedDescription)")
            lastRefresh.record(failure: failure, at: now())
            throw failure
        } catch let failure as ProviderError {
            lastRefresh.record(failure: failure, at: now())
            throw failure
        }
    }

    /// Sources, the 429 gate, and the outcome of the last refresh. Values are redacted.
    public func diagnostics() async -> [DiagnosticFact] {
        let configuration = await configuration()
        var facts = [DiagnosticFact("Connection", configuration.connection.rawValue)]
        do {
            let accounts = try await accounts(for: configuration)
            facts.append(
                DiagnosticFact(
                    "Config dirs",
                    "\(accounts.count) found, \(accounts.filter { !$0.isEnabled }.count) disabled"))
            for account in accounts {
                if let issue = account.issue {
                    facts.append(DiagnosticFact("Config dir \(account.id)", issue.message))
                }
            }
        } catch {
            facts.append(
                DiagnosticFact("Config dirs", ProviderError(wrapping: error).issue.message))
        }
        facts.append(DiagnosticFact("Claude Code login", Self.text(await automaticSignInStatus())))
        facts.append(DiagnosticFact("Manual login", Self.text(await manualSignInStatus())))
        facts.append(
            DiagnosticFact(
                "Rate limited until",
                gate.blockedUntil(now: now()).map { $0.formatted(.iso8601) } ?? "Not limited"))
        return facts + lastRefresh.facts()
    }

    private static func text(_ status: SignInStatus) -> String {
        switch status {
        case .signedIn: "Signed in"
        case .signedOut: "Signed out"
        case .unknown(let reason): "Unknown: \(reason)"
        }
    }
}
