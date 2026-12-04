import Foundation
import MeterDomain

/// Reads append-only JSONL history files incrementally, in memory only, within
/// ``HistoryLimits``.
///
/// One scanner serves one provider for the life of the app. Between scans it keeps a
/// discovery cursor, the inventory of found files, and one cursor per file, so unchanged
/// files cost a batched `lstat`, and a grown file costs only its new lines. A scan checks
/// for cancellation between directory pages, inside a folder listing, and between files, and
/// keeps the progress that it made before the cancellation.
///
/// Blocking reads run in the ``BlockingIO/history`` pool, so stuck history folders never make
/// quota reads fail. A blocking read that times out ends that phase of the scan, and the
/// result is partial: a stuck root check makes every account partial and returns the files of
/// the last scan only while the roots and the first day allow it (rule 60 of
/// `docs/token-history.md`), a stuck directory page ends discovery and makes the sweep skip
/// the folder that it waited for, and a stuck file ends reading. A root check, discovery, or
/// file whose earlier read is still stuck is skipped until that read ends, so repeated scans
/// do not abandon one more thread each.
public actor HistoryScanner<Parser: HistoryFileParser> {
    private typealias Cursor = FileCursor<Parser>

    private struct StepSummary {
        let accounts: [AccountID]
        let partialAccounts: Set<AccountID>
        let work: HistoryScan<Parser>.Work
        let isUnresolved: Bool
        let keepSavedFiles: Bool
    }

    private let match: HistoryFileMatch
    private let limits: HistoryLimits
    private let pool: BlockingIO
    private let listing: DirectoryListing.Function
    private let busyWait: BlockingIO.BusyWait
    private let maxConcurrentReads: Int
    private let queue = ScanQueue()
    /// Pool keys of this scanner's root checks, discovery pages, and batched stat probes.
    private let rootsKey: String
    private let discoveryKey: String
    private let probeKey: String

    /// The roots as configured for the saved state.
    private var configured: [HistoryRoot] = []
    private var roots: [RootIdentity] = []
    private var start: Date?
    private var inventory = HistoryInventory()
    private var cursors: [String: Cursor] = [:]
    private var revision: UInt64 = 1

    public init(match: HistoryFileMatch, limits: HistoryLimits = HistoryLimits()) {
        let workers = min(4, max(1, ProcessInfo.processInfo.activeProcessorCount / 2))
        self.init(match: match, limits: limits, pool: .history, maxConcurrentReads: workers)
    }

    /// Tests pass their own pool, so stuck test reads never reach the shared pools, and can
    /// pass a listing that blocks and a shorter wait for a full pool.
    init(
        match: HistoryFileMatch, limits: HistoryLimits, pool: BlockingIO,
        listing: @escaping DirectoryListing.Function = DirectoryListing.standard,
        busyWait: BlockingIO.BusyWait = HistoryLimits.busyWait,
        maxConcurrentReads: Int = 1
    ) {
        self.match = match
        self.limits = limits
        self.pool = pool
        self.listing = listing
        self.busyWait = busyWait
        self.maxConcurrentReads = max(1, maxConcurrentReads)
        let id = UUID().uuidString
        rootsKey = "history-scanner/\(id)/roots"
        discoveryKey = "history-scanner/\(id)/discovery"
        probeKey = "history-scanner/\(id)/probe"
    }

    /// Scans `roots` for files modified at or after `start`.
    ///
    /// A change of the roots or of a root folder on disk, or an earlier `start`, discards all
    /// saved state first. A later `start`, as at each local midnight, keeps the saved state,
    /// files modified before it included: a saved date can be older than the file, which a
    /// resumed session can have changed since. Their records before `start` do not count, and
    /// the next complete sweep leaves them out, except a file in a folder that changed during
    /// the sweep and that a read found. Scans run one at a time.
    public func scan(_ roots: [HistoryRoot], since start: Date) async throws -> HistoryScan<Parser>
    {
        try await queue.enter()
        do {
            let summary = try await scanStep(roots, since: start, skipDiscovery: false)
            let result = finish(summary)
            await queue.leave()
            return result
        } catch {
            await queue.leave()
            throw error
        }
    }

    /// Scans `roots` like ``scan(_:since:)``, then again while the last scan stopped at a
    /// budget and another scan still fits in ``HistoryLimits/catchUpTime``. After a launch,
    /// which starts with no saved state, one read then counts all history, not one scan's share
    /// for each refresh. Each scan keeps its own budgets. Discovery is followed only until a
    /// sweep completes, so a tree too large for one scan's entry budget does not scan until the
    /// time runs out on every read. Returns the last scan.
    public func catchUp(_ roots: [HistoryRoot], since start: Date) async throws
        -> HistoryScan<Parser>
    {
        let clock = ContinuousClock()
        let started = clock.now
        var completedSweep = false
        while true {
            let scanStarted = clock.now
            try await queue.enter()
            let summary: StepSummary
            do {
                summary = try await scanStep(roots, since: start, skipDiscovery: completedSweep)
            } catch {
                await queue.leave()
                throw error
            }
            let lastScan = scanStarted.duration(to: clock.now)
            completedSweep = completedSweep || summary.work.completedSweep
            let canContinue =
                summary.work.readStoppedAtBudget
                || (summary.work.discoveryStoppedAtBudget && !completedSweep)
            // A scan can take as long as the one before it, so start one only when it fits.
            let shouldContinue =
                canContinue && started.duration(to: clock.now) + lastScan < limits.catchUpTime
            if !shouldContinue {
                var finalSummary = summary
                if completedSweep && !finalSummary.work.completedSweep {
                    var work = finalSummary.work
                    work.completedSweep = true
                    finalSummary = StepSummary(
                        accounts: finalSummary.accounts,
                        partialAccounts: finalSummary.partialAccounts, work: work,
                        isUnresolved: finalSummary.isUnresolved,
                        keepSavedFiles: finalSummary.keepSavedFiles)
                }
                let result = finish(finalSummary)
                await queue.leave()
                return result
            }
            await queue.leave()
            try Task.checkCancellation()
        }
    }

    private func finish(_ summary: StepSummary) -> HistoryScan<Parser> {
        let files =
            if summary.isUnresolved {
                summary.keepSavedFiles ? countedFiles() : []
            } else {
                countedFiles()
            }
        return HistoryScan(
            accounts: summary.accounts, files: files, partialAccounts: summary.partialAccounts,
            work: summary.work, revision: revision)
    }

    private func scanStep(
        _ configured: [HistoryRoot], since start: Date, skipDiscovery: Bool
    ) async throws -> StepSummary {
        guard let identities = try await resolve(configured) else {
            let isSaved =
                configured == self.configured && (self.start.map { start >= $0 } ?? false)
            return StepSummary(
                accounts: configured.map(\.account),
                partialAccounts: Set(configured.map(\.account)),
                work: HistoryScan<Parser>.Work(), isUnresolved: true, keepSavedFiles: isSaved)
        }
        var resetState = false
        if identities != roots || !(self.start.map { start >= $0 } ?? false) {
            // An earlier start needs files that discovery skipped as too old.
            roots = identities
            inventory = HistoryInventory()
            cursors = [:]
            revision &+= 1
            resetState = true
        }
        // A later start only narrows the range, so every file keeps its cursor.
        self.start = start
        self.configured = configured
        var work = HistoryScan<Parser>.Work()
        let partialDiscoveryRoots: Set<Int>
        let exceededFileLimit: Bool
        if skipDiscovery && !resetState {
            work.completedSweep = true
            partialDiscoveryRoots = inventory.failedRootsOfLastSweep(roots: roots.indices)
            exceededFileLimit = false
        } else {
            let discovery = try await discover(since: start, work: &work)
            partialDiscoveryRoots = inventory.undiscoveredRoots(discovery, roots: roots.indices)
            exceededFileLimit = discovery.exceededFileLimit
        }
        let unreadRoots = try await readFiles(work: &work)

        var partialRoots = unreadRoots.union(partialDiscoveryRoots)
        if exceededFileLimit || inventory.overflowed {
            partialRoots.formUnion(roots.indices)
        }
        work.cachedFiles = cursors.count
        work.cachedRecords = cursors.values.reduce(0) { $0 + $1.parser.recordCount }
        return StepSummary(
            accounts: roots.map(\.account),
            partialAccounts: Set(partialRoots.map { roots[$0].account }),
            work: work, isUnresolved: false, keepSavedFiles: true)
    }

    /// The roots as they are on disk now, or nil when the check timed out, found the pool
    /// full, or an earlier check is still stuck.
    private func resolve(_ configured: [HistoryRoot]) async throws -> [RootIdentity]? {
        guard !pool.isStuck(rootsKey) else { return nil }
        do {
            return try await blocking(key: rootsKey) { _ in RootIdentity.resolve(configured) }
        } catch is TimeoutError, is BlockingIO.BusyError {
            return nil
        }
    }

    /// Advances discovery within this scan's entry and file budgets, one blocking call per
    /// page. Returns the sweep as it was at the end, for the partial rules.
    private func discover(
        since start: Date, work: inout HistoryScan<Parser>.Work
    ) async throws -> DiscoverySweep {
        var current = inventory.sweep ?? DiscoverySweep(roots: roots.map(\.path))
        inventory.sweep = current
        let countBefore = inventory.files.count
        while !current.isComplete, work.directoryEntries < limits.directoryEntries,
            work.discoveredFiles < limits.files
        {
            try Task.checkCancellation()
            // An earlier page is still stuck. The sweep stays incomplete until it ends.
            if pool.isStuck(discoveryKey) { break }
            let maxEntries = min(
                HistoryLimits.entriesPerCall, limits.directoryEntries - work.directoryEntries)
            let maxFiles = limits.files - work.discoveredFiles
            let (match, listing, before) = (self.match, self.listing, current)
            let activity = Locked<DiscoveryCursor.Location?>(nil)
            let result: (DiscoverySweep, DiscoverySweep.Page)
            do {
                result = try await blocking(key: discoveryKey) { cancellation in
                    var next = before
                    let page = next.advance(
                        maxEntries: maxEntries, maxFiles: maxFiles, since: start, match: match,
                        listing: listing, activity: activity, cancellation: cancellation)
                    return (next, page)
                }
            } catch is TimeoutError {
                // The page is lost, but the files of earlier pages still count. The sweep skips
                // the folder that the page waited for and marks its root failed, so the next
                // page goes on past it instead of waiting for the same folder again.
                if let stuck = activity.value {
                    current.skip(stuck)
                    inventory.sweep = current
                }
                break
            } catch is BlockingIO.BusyError {
                break
            }
            let (after, page) = result
            // Release the stored reference before mutating `current` so CoW does not copy
            // `current.files` on every discovery page.
            inventory.sweep = nil
            current = after
            current.record(page.files, limit: limits.files)
            inventory.add(page.files, limit: limits.files)
            inventory.sweep = current
            work.directoryEntries += page.entries
            work.discoveredFiles += page.files.count
        }
        if current.isComplete {
            let cursors = self.cursors
            let oldCount = inventory.files.count
            inventory.complete(current, limit: limits.files) { cursors[$0] != nil }
            work.completedSweep = true
            if inventory.files.count != oldCount { revision &+= 1 }
        } else if work.directoryEntries >= limits.directoryEntries
            || work.discoveredFiles >= limits.files
        {
            work.discoveryStoppedAtBudget = true
        }
        // Only prune cursors when a completed sweep or overflow could have removed entries.
        if current.isComplete || inventory.overflowed || inventory.files.count != countBefore {
            var removedAny = false
            for key in cursors.keys where inventory.files[key] == nil {
                cursors.removeValue(forKey: key)
                removedAny = true
            }
            if removedAny { revision &+= 1 }
        }
        return current
    }

    private struct ProbeItem: Sendable {
        let path: String
        let stamp: FileStamp
        let offset: Int64
    }

    private enum ProbeOutcome: Sendable {
        case unchanged
        case changed
    }

    /// Reads the inventory, newest files first, so recent files get the byte budget first.
    /// Returns the roots of files that this scan could not count completely.
    private func readFiles(work: inout HistoryScan<Parser>.Work) async throws -> Set<Int> {
        let ordered = DiscoveredFile.newestFirst(inventory.files)
        var unreadRoots = Set<Int>()
        var records = 0
        var isReadingStopped = false

        // Fast-path batched `lstat` for files that already have a saved cursor and are not stuck,
        // avoiding a per-file BlockingIO dispatch + timer + open/fstat/close on warm refreshes.
        var unchangedPaths = Set<String>()
        if !cursors.isEmpty && !pool.isStuck(probeKey) {
            var toProbe: [ProbeItem] = []
            toProbe.reserveCapacity(min(ordered.count, cursors.count))
            for (path, _) in ordered {
                if let cursor = cursors[path], !pool.isStuck(path) {
                    toProbe.append(
                        ProbeItem(path: path, stamp: cursor.stamp, offset: cursor.offset))
                }
            }
            if toProbe.count >= 4 {
                let batchSize = 256
                var offset = 0
                while offset < toProbe.count {
                    try Task.checkCancellation()
                    let end = min(offset + batchSize, toProbe.count)
                    let slice = Array(toProbe[offset..<end])
                    do {
                        let unchanged: [String] = try await blocking(key: probeKey) {
                            cancellation in
                            var hits: [String] = []
                            hits.reserveCapacity(slice.count)
                            for (idx, item) in slice.enumerated() {
                                if idx & 31 == 0, cancellation.isCancelled {
                                    throw CancellationError()
                                }
                                if let stamp = FileStamp(lstatPath: item.path),
                                    stamp == item.stamp, item.offset == stamp.size
                                {
                                    hits.append(item.path)
                                }
                            }
                            return hits
                        }
                        unchangedPaths.formUnion(unchanged)
                    } catch is TimeoutError, is BlockingIO.BusyError {
                        // Fall back to individual reads so per-path stuck tracking takes over.
                        break
                    }
                    offset = end
                }
            }
        }

        var index = 0
        while index < ordered.count {
            try Task.checkCancellation()
            let (path, file) = ordered[index]
            if records > limits.records {
                // The record limit keeps the newest files. Older files are not read at all.
                if cursors.removeValue(forKey: path) != nil { revision &+= 1 }
                unreadRoots.insert(file.root)
                index += 1
                continue
            }
            if isReadingStopped {
                unreadRoots.insert(file.root)
                if let cursor = cursors[path] {
                    records += cursor.parser.recordCount
                    if records > limits.records {
                        cursors[path] = nil
                        revision &+= 1
                    }
                }
                index += 1
                continue
            }
            if unchangedPaths.contains(path), let cursor = cursors[path] {
                work.cacheHits += 1
                records += cursor.parser.recordCount
                if records > limits.records {
                    cursors[path] = nil
                    revision &+= 1
                    unreadRoots.insert(file.root)
                }
                index += 1
                continue
            }

            // If concurrency > 1 and enough byte budget remains for multiple full file allowances,
            // read a small batch of changed/new files concurrently and commit in newest-first order.
            if maxConcurrentReads > 1 {
                let remainingBudget = limits.scanBytes - work.bytesRead
                let maxBatch = min(
                    maxConcurrentReads,
                    remainingBudget / max(1, limits.fileBytes + HistoryLimits.reserveBytes))
                if maxBatch >= 2 {
                    var batchIndices: [Int] = []
                    batchIndices.reserveCapacity(maxBatch)
                    var probe = index
                    while probe < ordered.count && batchIndices.count < maxBatch {
                        let candidatePath = ordered[probe].key
                        if unchangedPaths.contains(candidatePath) || pool.isStuck(candidatePath) {
                            break
                        }
                        batchIndices.append(probe)
                        probe += 1
                    }
                    if batchIndices.count >= 2 {
                        let perFileBudget = limits.fileBytes + HistoryLimits.reserveBytes
                        let batchResults = try await readBatch(
                            batchIndices.map { ordered[$0].key }, availableEach: perFileBudget)
                        for (offsetInBatch, i) in batchIndices.enumerated() {
                            let (bPath, bFile) = ordered[i]
                            if records > limits.records {
                                if cursors.removeValue(forKey: bPath) != nil { revision &+= 1 }
                                unreadRoots.insert(bFile.root)
                                continue
                            }
                            if isReadingStopped {
                                unreadRoots.insert(bFile.root)
                            } else {
                                let res = apply(
                                    batchResults[offsetInBatch], for: bPath, work: &work)
                                switch res {
                                case .read: break
                                case .notRead: unreadRoots.insert(bFile.root)
                                case .stopReading:
                                    unreadRoots.insert(bFile.root)
                                    isReadingStopped = true
                                }
                            }
                            guard let cursor = cursors[bPath] else {
                                unreadRoots.insert(bFile.root)
                                continue
                            }
                            records += cursor.parser.recordCount
                            if records > limits.records {
                                cursors[bPath] = nil
                                revision &+= 1
                                unreadRoots.insert(bFile.root)
                            }
                        }
                        index += batchIndices.count
                        continue
                    }
                }
            }

            switch try await read(path, work: &work) {
            case .read: break
            case .notRead: unreadRoots.insert(file.root)
            case .stopReading:
                unreadRoots.insert(file.root)
                isReadingStopped = true
            }
            guard let cursor = cursors[path] else {
                unreadRoots.insert(file.root)
                index += 1
                continue
            }
            records += cursor.parser.recordCount
            if records > limits.records {
                cursors[path] = nil
                revision &+= 1
                unreadRoots.insert(file.root)
            }
            index += 1
        }
        return unreadRoots
    }

    private enum BatchOutcome: Sendable {
        case progress(Cursor.Progress)
        case stopped
    }

    private func readBatch(
        _ paths: [String], availableEach: Int
    ) async throws -> [BatchOutcome] {
        let snapshots = paths.map { ($0, cursors[$0]) }
        let limits = self.limits
        return try await withThrowingTaskGroup(of: (Int, BatchOutcome).self) { group in
            for (idx, (path, previous)) in snapshots.enumerated() {
                group.addTask {
                    do {
                        let progress = try await self.blocking(key: path) { cancellation in
                            try Cursor.read(
                                path, after: previous, available: availableEach, limits: limits,
                                cancellation: cancellation)
                        }
                        return (idx, .progress(progress))
                    } catch is TimeoutError, is BlockingIO.BusyError {
                        return (idx, .stopped)
                    }
                }
            }
            var ordered = Array(repeating: BatchOutcome.stopped, count: paths.count)
            for try await (idx, outcome) in group {
                ordered[idx] = outcome
            }
            return ordered
        }
    }

    private enum ReadResult {
        /// The cursor is current. It can still be incomplete, which the file reports.
        case read
        /// The file keeps its previous cursor, or none.
        case notRead
        /// A blocking read timed out or found no free thread.
        case stopReading
    }

    /// Reads one file and stores its cursor.
    private func read(
        _ path: String, work: inout HistoryScan<Parser>.Work
    ) async throws -> ReadResult {
        // An earlier read of this file is still stuck. Skip only this file.
        if pool.isStuck(path) { return .notRead }
        let (previous, limits) = (cursors[path], self.limits)
        let available = limits.scanBytes - work.bytesRead
        let outcome: BatchOutcome
        do {
            let progress = try await blocking(key: path) { cancellation in
                try Cursor.read(
                    path, after: previous, available: available, limits: limits,
                    cancellation: cancellation)
            }
            outcome = .progress(progress)
        } catch is TimeoutError, is BlockingIO.BusyError {
            // A stuck disk would hold one more thread per file. Stop reading for this scan.
            outcome = .stopped
        }
        return apply(outcome, for: path, work: &work)
    }

    private func apply(
        _ outcome: BatchOutcome, for path: String, work: inout HistoryScan<Parser>.Work
    ) -> ReadResult {
        guard case .progress(let progress) = outcome else { return .stopReading }
        work.bytesRead += progress.bytesRead
        work.parsedLines += progress.parsedLines
        if progress.reachedAllowance { work.readStoppedAtBudget = true }
        switch progress.outcome {
        case .unchanged:
            work.cacheHits += 1
            return .read
        case .read(let cursor):
            cursors[path] = cursor
            revision &+= 1
            return .read
        case .failed(.budget):
            // Keep the previous cursor: its records are still valid, and it resumes later.
            work.readStoppedAtBudget = true
            return .notRead
        case .failed(.changed):
            // Keep the previous cursor, as for the budget.
            return .notRead
        case .failed:
            if cursors.removeValue(forKey: path) != nil { revision &+= 1 }
            return .notRead
        }
    }

    /// Runs blocking work with the scan time limit. A full pool is tried again after a short
    /// wait; cancellation ends the wait.
    private func blocking<Value: Sendable>(
        key: String, _ work: @escaping @Sendable (BlockingIO.Cancellation) throws -> Value
    ) async throws -> Value {
        try await pool.run(
            timeout: limits.blockingTimeout, key: key, busyWait: busyWait, work)
    }

    /// Cached files in root order, then path order, with each hard-linked file once.
    private func countedFiles() -> [HistoryScan<Parser>.File] {
        let ordered = inventory.files.compactMap { path, file -> (String, Int, Cursor)? in
            cursors[path].map { (path, file.root, $0) }
        }.sorted { $0.1 == $1.1 ? $0.0 < $1.0 : $0.1 < $1.1 }
        var seen = Set<FileStamp.FileID>()
        seen.reserveCapacity(ordered.count)
        return ordered.compactMap { path, root, cursor in
            guard seen.insert(cursor.stamp.fileID).inserted else { return nil }
            return HistoryScan.File(
                path: path, account: roots[root].account, parser: cursor.parser,
                isComplete: cursor.isComplete)
        }
    }
}
