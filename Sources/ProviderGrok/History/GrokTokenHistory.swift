import Foundation
import MeterDomain
import MeterPlatform

/// Counts Grok Build tokens on this Mac from the session updates in the Grok home.
///
/// The history reads completed turns in `sessions/**/updates.jsonl`. Event timestamps, not
/// file dates, set the day. Each turn counts input plus output tokens once per model. The
/// scan state lives in memory for the life of this value.
public final class GrokTokenHistory: TokenHistoryProvider {
    private struct TallyStamp: Equatable, Sendable {
        let revision: UInt64
        let accounts: [AccountID]
        let partialAccounts: Set<AccountID>
        let coverageStart: Date
        let timeZoneID: String
        let observedAt: Date
    }

    private let roots: @Sendable () async -> [HistoryRoot]
    private let calendar: Calendar
    private let scanner = HistoryScanner<GrokHistoryParser>(match: .fileName("updates.jsonl"))
    private let lastTally = Locked<TallyStamp?>(nil)

    /// - Parameters:
    ///   - roots: The Grok home, such as `~/.grok` or `$GROK_HOME`, for the default account.
    ///   - calendar: Assigns records to local days. The default follows the system time zone.
    public init(
        roots: @escaping @Sendable () async -> [HistoryRoot],
        calendar: Calendar = .autoupdatingCurrent
    ) {
        self.roots = roots
        self.calendar = calendar
    }

    /// Always ``ProviderID/grok``.
    public var id: ProviderID { .grok }

    /// Token history for today and the previous six local days, labeled as this Mac.
    ///
    /// Throws `CancellationError`, or ``HistoryError`` for a clock outside the accepted dates.
    /// A blocking read that times out or finds no free thread does not throw: the scanner
    /// makes the history partial (`docs/token-history.md`).
    public func history(now: Date, previous: ProviderTokenHistory?) async throws
        -> ProviderTokenHistory
    {
        let tally = try TokenDayTally(now: now, calendar: calendar)
        let scanRoots = await roots().map { root in
            HistoryRoot(
                account: root.account,
                directory: root.directory.appending(path: "sessions", directoryHint: .isDirectory))
        }
        let scan = try await scanner.catchUp(scanRoots, since: tally.start)
        let timeZoneID = tally.calendar.timeZone.identifier
        if let previous,
            let stamp = lastTally.value,
            stamp.revision == scan.revision,
            stamp.accounts == scan.accounts,
            stamp.partialAccounts == scan.partialAccounts,
            stamp.coverageStart == tally.start,
            stamp.timeZoneID == timeZoneID,
            previous.coverageStart == tally.start,
            previous.timeZoneID == timeZoneID,
            previous.observedAt == stamp.observedAt
        {
            let restamped = ProviderTokenHistory(
                provider: .grok, source: .thisMac,
                accounts: previous.accounts.mapValues {
                    TokenHistory(
                        dailyTokens: $0.dailyTokens, coverageStart: $0.coverageStart,
                        observedAt: now, timeZoneID: $0.timeZoneID, hasRecords: $0.hasRecords,
                        isPartial: $0.isPartial, dailyCost: $0.dailyCost,
                        dailyUnpricedTokens: $0.dailyUnpricedTokens,
                        unpricedModels: $0.unpricedModels)
                },
                coverageStart: tally.start, observedAt: now, timeZoneID: timeZoneID)
            lastTally.withLock {
                $0 = TallyStamp(
                    revision: scan.revision, accounts: scan.accounts,
                    partialAccounts: scan.partialAccounts, coverageStart: tally.start,
                    timeZoneID: timeZoneID, observedAt: now)
            }
            return restamped
        }

        let (result, hasFuture) = scan.tokenHistoryWithFutureFlag(
            provider: .grok, tally: tally
        ) { files, tally in
            var records = TokenRecordSet()
            for file in files { records.formUnion(file.parser.records) }
            records.forEachRecord { tally.add($0) }
        }
        lastTally.withLock {
            $0 =
                hasFuture
                ? nil
                : TallyStamp(
                    revision: scan.revision, accounts: scan.accounts,
                    partialAccounts: scan.partialAccounts, coverageStart: tally.start,
                    timeZoneID: timeZoneID, observedAt: now)
        }
        return result
    }
}
