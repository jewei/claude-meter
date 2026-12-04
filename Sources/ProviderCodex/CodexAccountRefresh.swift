import Foundation
import MeterDomain
import MeterPlatform

/// Refreshes one Codex home.
///
/// 1. Read `auth.json` once, for the credentials and the owner together.
/// 2. Send the usage request, or start app-server recovery when the request cannot work.
/// 3. Read the owner again. A login that changed during the request discards the response.
///
/// Every observation has an owner, and every failure carries the owner status that
/// ``AccountUsage/belongs(to:)`` needs to decide whether the previous observation stays.
struct CodexAccountRefresh: Sendable {
    /// Where an observation came from, for Diagnostics.
    enum Source: String, Sendable {
        case direct = "Usage request"
        case recovery = "Codex app-server"
    }

    struct Outcome: Sendable {
        /// What the refresh ended with.
        enum Kind: Sendable {
            case observed(CodexQuota, owner: AccountOwner)
            /// `status` is the latest owner status, for retention of the previous observation.
            case failed(CodexError, status: OwnerStatus)
        }

        var kind: Kind
        var source: Source?
        /// What the auth file held before the request, for Diagnostics.
        var login: String?

        /// A home that did not finish by the fetch deadline. The text names no number of
        /// seconds, because a home that started late had less time.
        static let timedOut = Outcome(kind: .failed(.timedOut, status: .unknown))
    }

    /// What Codex itself said about the login during recovery.
    enum CodexReport: Equatable, Sendable {
        /// `account/read` named this ChatGPT account.
        case signedIn(AccountOwner)
        /// `account/read` reported no account, or an API key.
        case signedOut
        /// No Codex CLI was found, so no keyring login can exist for the app.
        case noCLI
    }

    /// The result of the usage request or of recovery, before the owner is read again.
    struct RequestResult: Sendable {
        var quota: Result<CodexQuota, CodexError>
        var source: Source
        var report: CodexReport?

        /// The retry time after HTTP 429 on the usage request or on the reset-credit details
        /// request, or nil.
        var rateLimitRetryAt: Date? {
            switch quota {
            case .failure(.rateLimited(let retryAt)): retryAt
            case .failure: nil
            case .success(let quota): quota.resetDetailsRetryAt
            }
        }
    }

    let api: CodexUsageAPI
    let recovery: any CodexRecovery
    let environment: [String: String]
    let fileReadLimit: Duration
    let now: @Sendable () -> Date
    /// Where a 429 goes as soon as Codex answers, for every home of the provider.
    let rateLimitHolds: CodexRateLimitHolds

    /// Refreshes `home`. `issued` are the holds in the issues of the previous accounts of
    /// every home. While one of them, or a hold in ``rateLimitHolds`` at this check, holds the
    /// login of this home (``RateLimitHold``), nothing is sent, not even recovery. A login
    /// that stops (``CodexLogin/Route/stop(_:status:)``) sends nothing either. HTTP 429 with a
    /// retry time goes into ``rateLimitHolds`` before the owner is read again. Throws only
    /// `CancellationError`.
    func run(
        _ home: CodexHome, issued: RateLimitHolds, prefetchedLogin: CodexLogin? = nil
    ) async throws -> Outcome {
        let before: CodexLogin
        if let prefetchedLogin {
            before = prefetchedLogin
        } else {
            before = try await CodexLogin.read(home, timeout: fileReadLimit)
        }
        let now = now()
        // Memory is read here, not at the start of the fetch, so a 429 that another home of
        // this login got since then holds this home too.
        if let owner = before.owner,
            let retryAt = rateLimitHolds.retryAt(for: owner, issued: issued, now: now)
        {
            return Outcome(
                kind: .failed(.rateLimited(retryAt: retryAt), status: .signedIn(owner)),
                login: before.summary)
        }
        let request: RequestResult
        switch before.route {
        case .stop(let error, let status):
            return Outcome(kind: .failed(error, status: status), login: before.summary)
        case .recover(let reason):
            request = try await recover(home, directError: reason)
        case .request(let credentials):
            request = try await send(credentials, home: home, now: now)
        }
        // The 429 belongs to the login that sent the request, even if the login changes now.
        // Keep it at once: a cancel during the read below, or of the whole fetch, drops the
        // outcome, and the next refresh would send before the retry time.
        if let owner = before.owner, let retryAt = request.rateLimitRetryAt {
            rateLimitHolds.record(RateLimitHold(owner: owner, retryAt: retryAt), now: now)
        }
        let after = try await CodexLogin.read(home, timeout: fileReadLimit)
        return Outcome(
            kind: Self.kind(of: request, before: before, after: after),
            source: request.source, login: before.summary)
    }

    /// The outcome of `request` once the owner was read again.
    ///
    /// A failure belongs to the login that sent the request. When another login is signed in
    /// after it, the failure is a sign-in change, so a 429 of the old login never holds the new
    /// one. Recovery from a login without an identity is the exception, the same as in
    /// ``verifiedOwner(before:after:source:report:)``: Codex can rewrite the file while it
    /// renews the tokens, so its failure stays. A login that cannot be read after the request
    /// proves nothing: the failure stays.
    static func kind(
        of request: RequestResult, before: CodexLogin, after: CodexLogin
    ) -> Outcome.Kind {
        switch request.quota {
        case .failure(let error):
            let status = status(after: after, error: error, request.report)
            if let owner = before.owner, case .signedIn(let current) = status, current != owner,
                !renewsOwner(owner, source: request.source)
            {
                return .failed(.signInChanged, status: status)
            }
            return .failed(error, status: status)
        case .success(let quota):
            if let owner = verifiedOwner(
                before: before, after: after, source: request.source, report: request.report)
            {
                return .observed(quota, owner: owner)
            }
            let error: CodexError =
                switch after {
                case .unreadable: .authFileUnreadable
                case .unusable: .authFileUnusable
                case .notReadInTime: .authFileTimedOut
                default: .signInChanged
                }
            return .failed(error, status: status(after: after, error: error, request.report))
        }
    }

    /// The owner status after a failure.
    ///
    /// API-key auth, and a Codex that reports no account, are signed out whatever the file
    /// says. Without an auth file, Codex's own report decides; without one it is unknown.
    /// Otherwise the file decides.
    static func status(after: CodexLogin, error: CodexError, _ report: CodexReport?) -> OwnerStatus
    {
        if error == .apiKeyOnly || report == .signedOut { return .signedOut }
        guard after == .missing else { return after.ownerStatus }
        switch report {
        case .signedIn(let owner): return .signedIn(owner)
        case .noCLI: return .signedOut
        case .signedOut, nil: return .unknown
        }
    }

    /// The owner of a new observation, or nil when the owner changed or cannot be named.
    ///
    /// A ChatGPT identity must stay the same, and a direct request must keep its exact owner.
    /// Recovery from a login without an identity takes the owner that the file names after it,
    /// because Codex can rewrite the file while it renews the tokens. Recovery without an auth
    /// file before and after takes the account that Codex reported. A file that cannot be read
    /// or parsed after the request names no owner, so the response is discarded.
    static func verifiedOwner(
        before: CodexLogin, after: CodexLogin, source: Source, report: CodexReport?
    ) -> AccountOwner? {
        let unchanged = after.owner == before.owner ? after.owner : nil
        if case .identity = before.owner { return unchanged }
        switch (source, after) {
        case (.direct, _):
            return unchanged
        case (.recovery, .chatGPT), (.recovery, .noTokens):
            return after.owner
        case (.recovery, .missing):
            guard before == .missing, case .signedIn(let owner) = report else { return nil }
            return owner
        case (.recovery, .apiKey), (.recovery, .noHome), (.recovery, .invalid),
            (.recovery, .unreadable), (.recovery, .unusable), (.recovery, .notReadInTime):
            return nil
        }
    }

    /// Whether a request from `source` can leave another owner in the file without a sign-in
    /// change: only recovery from a login without an identity, whose owner is its credential.
    private static func renewsOwner(_ owner: AccountOwner, source: Source) -> Bool {
        if case .identity = owner { return false }
        return source == .recovery
    }

    // MARK: - Work

    /// Sends the usage request, or starts recovery when the token expires within a minute or
    /// the request returns HTTP 401 or 403. `now` is the time of the hold check in ``run``:
    /// a retry time from the same time always passes the one-hour rule when it is kept.
    private func send(_ credentials: CodexCredentials, home: CodexHome, now: Date) async throws
        -> RequestResult
    {
        if credentials.needsRenewal(at: now) {
            return try await recover(home, directError: .accessTokenExpired)
        }
        do {
            return RequestResult(
                quota: .success(try await api.quota(with: credentials, now: now)),
                source: .direct)
        } catch let error as CodexError where error.startsRecovery {
            return try await recover(home, directError: error)
        } catch let error as CodexError {
            return RequestResult(quota: .failure(error), source: .direct)
        }
    }

    private func recover(_ home: CodexHome, directError: CodexError) async throws -> RequestResult {
        let reply: CodexRecoveryReply
        do {
            reply = try await recovery.recover(
                home, environment: CodexEnvironment.scoped(environment, home: home))
        } catch is CancellationError {
            throw CancellationError()
        } catch CodexError.apiKeyOnly {
            return RequestResult(
                quota: .failure(.apiKeyOnly), source: .recovery, report: .signedOut)
        } catch {
            let report: CodexReport? = error as? CodexError == .cliNotFound ? .noCLI : nil
            return RequestResult(
                quota: .failure(.combining(error, direct: directError)), source: .recovery,
                report: report)
        }
        if CodexAppServerResult.authMode(account: reply.account) == .apiKey {
            return RequestResult(
                quota: .failure(.apiKeyOnly), source: .recovery, report: .signedOut)
        }
        if CodexAppServerResult.reportsNoAccount(reply.account) {
            return RequestResult(
                quota: .failure(.notSignedIn), source: .recovery, report: .signedOut)
        }
        let report = CodexAppServerResult.owner(account: reply.account).map(CodexReport.signedIn)
        do {
            let quota = try CodexAppServerResult.quota(
                account: reply.account, rateLimits: reply.rateLimits, now: now())
            return RequestResult(quota: .success(quota), source: .recovery, report: report)
        } catch {
            return RequestResult(
                quota: .failure(.combining(error, direct: directError)), source: .recovery,
                report: report)
        }
    }
}
