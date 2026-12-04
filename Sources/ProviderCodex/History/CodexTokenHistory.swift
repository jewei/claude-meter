import Foundation
import MeterDomain
import MeterPlatform

/// Counts Codex tokens on this Mac from the rollout files in each account's Codex home.
///
/// Each account counts only `sessions` and `archived_sessions` under its own home.
/// Cumulative counters are reconciled, copies of a session count once, and a fork counts
/// only the history that it owns. Each event counts input plus output tokens. The scan state
/// lives in memory for the life of this value.
public final class CodexTokenHistory: TokenHistoryProvider {
    private struct TallyStamp: Equatable, Sendable {
        let revision: UInt64
        let accounts: [AccountID]
        let partialAccounts: Set<AccountID>
        let coverageStart: Date
        let timeZoneID: String
        let observedAt: Date
    }

    private static let folders = ["sessions", "archived_sessions"]

    private let roots: @Sendable () async throws -> [HistoryRoot]
    private let calendar: Calendar
    private let scanner = HistoryScanner<CodexSessionLog>(match: .fileExtension("jsonl"))
    private let lastTally = Locked<TallyStamp?>(nil)

    /// - Parameters:
    ///   - roots: Each account's Codex home, such as `~/.codex`, read at every refresh. When
    ///     the homes cannot be resolved, throw (see ``CodexProvider/resolveHomes(for:)``): the
    ///     read fails and keeps its last value, and the scan state stays. An empty list would
    ///     discard the scan state, and the next read would read every file again.
    ///   - calendar: Assigns records to local days. The default follows the system time zone.
    public init(
        roots: @escaping @Sendable () async throws -> [HistoryRoot],
        calendar: Calendar = .autoupdatingCurrent
    ) {
        self.roots = roots
        self.calendar = calendar
    }

    /// Always ``ProviderID/codex``.
    public var id: ProviderID { .codex }

    /// Token history for today and the previous six local days, labeled as this Mac.
    public func history(now: Date, previous: ProviderTokenHistory?) async throws
        -> ProviderTokenHistory
    {
        let tally = try TokenDayTally(now: now, calendar: calendar)
        let scanRoots = try await roots().flatMap { root in
            Self.folders.map { folder in
                HistoryRoot(
                    account: root.account,
                    directory: root.directory.appending(path: folder, directoryHint: .isDirectory))
            }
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
                provider: .codex, source: .thisMac,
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
            provider: .codex, tally: tally
        ) { files, tally in
            var sessions = CodexSessionSet(minimumCapacity: files.count)
            for file in files { sessions.insert(file.parser, path: file.path) }
            if sessions.forEachOwnedRecord({ tally.add($0) }) {
                tally.isPartial = true
            }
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
