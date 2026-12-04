import Foundation
import MeterDomain
import MeterPlatform

/// Automatic mode: reads the Claude Code login of every enabled config dir.
///
/// One account is read on every refresh, and first: the account of Claude Code's active login
/// (see ``Plan/alwaysReadID``). Every other account is read when it has no previous attempt,
/// or when its previous attempt (a refresh that sent its usage request) started at least
/// 290 s before this refresh started; otherwise its previous value is returned unchanged.
/// Requests go out one at a time. Each account has its own deadline inside the budget of the
/// whole refresh, so a slow account cannot discard the others. HTTP 429, or the end of the
/// budget, stops the rest of the refresh; accounts not attempted keep their previous value and
/// `attemptedAt`, so they are due again at the next refresh.
struct AutomaticRefresh: Sendable {
    static let otherAccountInterval: TimeInterval = 300
    /// Refreshes start a little later than the 300 s timer ticks, by a varying amount (local
    /// reads first). Without this margin an account would be read only at every second tick.
    static let dueMargin: TimeInterval = 10
    static let allTurnedOffMessage =
        "Every Claude config dir is turned off. Turn one on in Settings."

    struct Result: Sendable {
        let usage: ProviderUsage
        /// The account of the active login. Nil when the Keychain could not say which it is.
        let activeID: AccountID?
    }

    /// Lists the config dirs. Blocking: called through ``BlockingIO``. An error, such as a home
    /// folder that cannot be listed, fails the discovery like a timeout does.
    typealias Scan = @Sendable (_ home: URL, ClaudeConfiguration) throws -> [ClaudeAccount]

    let home: URL
    let keychain: ClaudeCodeKeychain
    let logins: LoginReader
    let api: UsageAPI
    let now: @Sendable () -> Date
    let limits: ClaudeLimits
    let scan: Scan
    /// The clock of the refresh budget. Tests move it, so that the budget ends at a known
    /// point and not after real time that a busy machine can use up.
    let uptime: @Sendable () -> ContinuousClock.Instant
    /// Returns when ``uptime`` reaches an instant: the end of the limit of one account. Tests
    /// end it when they move their clock, so load on the machine cannot end it.
    let sleepUntil: @Sendable (ContinuousClock.Instant) async throws -> Void
    let log = Log(.claude)

    init(
        home: URL, keychain: ClaudeCodeKeychain, logins: LoginReader, api: UsageAPI,
        now: @escaping @Sendable () -> Date, limits: ClaudeLimits,
        scan: @escaping Scan = ConfigDirectoryScanner.discover(home:configuration:),
        uptime: @escaping @Sendable () -> ContinuousClock.Instant = { .now },
        sleepUntil: @escaping @Sendable (ContinuousClock.Instant) async throws -> Void = {
            try await Task.sleep(until: $0)
        }
    ) {
        self.home = home
        self.keychain = keychain
        self.logins = logins
        self.api = api
        self.now = now
        self.limits = limits
        self.scan = scan
        self.uptime = uptime
        self.sleepUntil = sleepUntil
    }

    func fetch(
        _ configuration: ClaudeConfiguration, previous: ProviderUsage?,
        onReconciled: (@Sendable (ProviderUsage?) async -> Void)? = nil
    ) async throws -> Result {
        // Each attempted account records this time, so the due check of the next refresh
        // compares the starts of two refreshes, not the end of a slow request.
        let startedAt = now()
        let deadline = uptime() + limits.refresh
        let plan = try await plan(configuration)
        var prefetchedLogins: [AccountID: LoginRead] = [:]
        let effectivePrevious: ProviderUsage?
        if let previous, let onReconciled {
            let (reconciled, reads) = await reconcileWithPlan(plan, previous: previous)
            prefetchedLogins = reads
            effectivePrevious = reconciled
            if reconciled != previous { await onReconciled(reconciled) }
            try Task.checkCancellation()
        } else {
            effectivePrevious = previous
        }
        if let until = api.gate.blockedUntil(now: now()) {
            throw ProviderError(AccountFailure.rateLimited(until: until).issue(for: .activeLogin))
        }
        // While the Keychain cannot say which login is active, the account of that login has
        // no slot. Its reading stays, marked stale.
        let carried = (effectivePrevious?.accounts ?? []).filter { account in
            !plan.slots.contains { $0.id == account.id } && plan.mayHoldActiveLogin(account.id)
        }.map { account in
            AccountFailure.credentialsUnavailable.account(
                id: account.id, name: account.name, prior: account, status: .unknown,
                audience: .activeLogin, now: now())
        }
        guard !plan.slots.isEmpty || !carried.isEmpty else {
            if plan.activeLogin == .unknown {
                throw ProviderError(
                    AccountFailure.credentialsUnavailable.issue(for: .activeLogin))
            }
            if !plan.directoryIDs.isEmpty {
                // Config dirs exist, but the user turned every one off.
                throw ProviderError(
                    Self.allTurnedOffMessage, needsAction: true, keepsLastReading: false)
            }
            throw ProviderError(
                AccountFailure.credentialsMissing.issue(for: .activeLogin),
                keepsLastReading: false)
        }

        var fetched: [AccountID: AccountUsage] = [:]
        var identities: [AccountID: LocalIdentity] = [:]
        var stop: AccountFailure?
        // A login read during reconcile is reused only until a request goes out. A request can
        // take seconds, and Claude Code may renew a token meanwhile, so later accounts read
        // their login again just before their own request.
        var hasRequested = false
        for slot in plan.requestOrder {
            let prior = effectivePrevious?.account(slot.id)
            if let issue = slot.issue {
                fetched[slot.id] = .unavailable(id: slot.id, name: slot.name, issue: issue)
                continue
            }
            let isActive = slot.id == plan.activeID
            guard stop == nil, slot.id == plan.alwaysReadID || isDue(prior, at: startedAt)
            else { continue }
            let remaining = deadline - uptime()
            guard remaining > .zero else {
                log.warning("Claude refresh ran out of time before \(slot.id)")
                stop = .timedOut
                continue
            }
            try Task.checkCancellation()
            let outcome = try await fetchAccount(
                slot, prior: prior, isActive: isActive, limit: min(limits.account, remaining),
                existingServices: plan.existingServices,
                prefetchedLogin: hasRequested ? nil : prefetchedLogins[slot.id])
            hasRequested = hasRequested || outcome.isRequested
            var usage = outcome.usage
            // Only a request counts as an attempt: an account whose credential could not be
            // used is read again at the next refresh, so a fix by the user shows at once. So is
            // an account that a gate closed by another request stopped before it sent anything.
            usage.attemptedAt = outcome.isRequested ? startedAt : prior?.attemptedAt
            fetched[slot.id] = usage
            identities[slot.id] = outcome.identity
            if case .rateLimited = outcome.failure { stop = outcome.failure }
        }
        let missingIdentitySlots = plan.slots.filter { identities[$0.id] == nil && $0.issue == nil }
        if !missingIdentitySlots.isEmpty {
            let remaining = deadline - uptime()
            if remaining > .zero {
                let timeout = min(limits.localRead, remaining)
                let logins = self.logins
                // Reuse any identity already parsed during reconcile before reading from disk.
                var toRead: [LoginSlot] = []
                for slot in missingIdentitySlots {
                    if case .signedIn(_, _, let id?) = prefetchedLogins[slot.id] {
                        identities[slot.id] = id
                    } else {
                        toRead.append(slot)
                    }
                }
                if !toRead.isEmpty {
                    let readIdentities = try await withThrowingTaskGroup(
                        of: (AccountID, LocalIdentity?).self
                    ) { group in
                        for slot in toRead {
                            group.addTask {
                                let read = try await logins.identity(
                                    slot.identityFile, timeout: timeout)
                                if case .found(let identity) = read {
                                    return (slot.id, identity)
                                }
                                return (slot.id, nil)
                            }
                        }
                        var found: [AccountID: LocalIdentity] = [:]
                        for try await (id, identity) in group {
                            if let identity { found[id] = identity }
                        }
                        return found
                    }
                    identities.merge(readIdentities) { current, _ in current }
                }
            }
        }

        let shared = Self.sharedLogins(identities)
        // An account without a previous value is always due, so only a stop can skip it.
        let skipped =
            stop?.issue(for: .activeLogin) ?? UsageIssue("Claude usage is unavailable.")
        let accounts = plan.slots.map { slot in
            var account =
                fetched[slot.id] ?? effectivePrevious?.account(slot.id)
                ?? .unavailable(id: slot.id, name: slot.name, issue: skipped)
            account.name = slot.name
            account.sharesLogin = shared.contains(slot.id)
            return account
        }
        return Result(
            usage: ProviderUsage(provider: .claude, accounts: carried + accounts),
            activeID: plan.activeLogin == .unknown ? nil : plan.activeID)
    }

    /// Drops accounts that left the configuration and observations whose login changed.
    /// Local reads only. Keeps `previous` when the config folders cannot be read now.
    func reconcile(_ configuration: ClaudeConfiguration, previous: ProviderUsage) async
        -> ProviderUsage?
    {
        guard let plan = try? await plan(configuration) else { return previous }
        return await reconcileWithPlan(plan, previous: previous).usage
    }

    private func reconcileWithPlan(
        _ plan: Plan, previous: ProviderUsage
    ) async -> (usage: ProviderUsage?, reads: [AccountID: LoginRead]) {
        let slotsByID = Dictionary(uniqueKeysWithValues: plan.slots.map { ($0.id, $0) })
        let toRead = previous.accounts.compactMap { account -> LoginSlot? in
            guard account.hasObservation, let slot = slotsByID[account.id], slot.issue == nil
            else { return nil }
            return slot
        }
        let logins = self.logins
        let existingServices = plan.existingServices
        let reads: [AccountID: LoginRead] = await withTaskGroup(of: (AccountID, LoginRead?).self) {
            group in
            for slot in toRead {
                group.addTask {
                    (slot.id, try? await logins.read(slot, existingServices: existingServices))
                }
            }
            var map: [AccountID: LoginRead] = Dictionary(minimumCapacity: toRead.count)
            for await (id, read) in group {
                if let read { map[id] = read }
            }
            return map
        }
        var kept: [AccountUsage] = []
        for account in previous.accounts {
            guard let slot = slotsByID[account.id] else {
                if plan.mayHoldActiveLogin(account.id) { kept.append(account) }
                continue
            }
            if account.hasObservation, slot.issue == nil {
                let status = reads[account.id]?.status ?? .unknown
                guard account.belongs(to: status) else {
                    log.notice("Claude login changed for \(account.id); dropped its reading")
                    continue
                }
            }
            kept.append(account)
        }
        return (kept.isEmpty ? nil : ProviderUsage(provider: .claude, accounts: kept), reads)
    }

    /// Accounts whose `.claude.json` names the same Claude account in the same organization
    /// as another account. One person in two organizations has two quotas, so two logins.
    static func sharedLogins(_ identities: [AccountID: LocalIdentity]) -> Set<AccountID> {
        var accountsByOwner: [AccountOwner: [AccountID]] = [:]
        for (id, identity) in identities {
            guard let owner = identity.owner else { continue }
            accountsByOwner[owner, default: []].append(id)
        }
        return Set(accountsByOwner.values.filter { $0.count > 1 }.joined())
    }

    /// An account is due when it was never attempted, or its last attempt, successful or not,
    /// started at least 290 s before `startedAt`, the start of this refresh: the 300 s
    /// interval less ``dueMargin``. Only a refresh that sent the usage request attempted the
    /// account. A clock that moved back makes it due.
    private func isDue(_ prior: AccountUsage?, at startedAt: Date) -> Bool {
        guard let attemptedAt = prior?.attemptedAt else { return true }
        let age = startedAt.timeIntervalSince(attemptedAt)
        return age < 0 || age >= Self.otherAccountInterval - Self.dueMargin
    }
}
