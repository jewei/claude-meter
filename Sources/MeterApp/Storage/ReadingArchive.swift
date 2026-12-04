import Foundation
import MeterDomain
import MeterPlatform

/// Saves the latest readings so the next launch can show them before its first refresh.
///
/// Only observations with an identity owner are saved; credential-derived owners never reach
/// the disk. Writes are coalesced and run on a private serial queue, so the newest recorded
/// value always wins and the main thread never waits for the disk.
public final class ReadingArchive: Sendable {
    public static let maxFileBytes = 4 * 1024 * 1024

    public let file: URL
    private let state = Locked(State())
    private let queue = DispatchQueue(label: "com.jewei.claudemeter.reading-archive", qos: .utility)
    private let log: Log

    /// Coalescing delay so a 5-provider refresh wave performs one atomic write instead of five.
    private static let writeDebounce: DispatchTimeInterval = .milliseconds(300)

    private struct State: Sendable {
        var readings: [ProviderID: ProviderUsage] = [:]
        /// Providers recorded or forgotten this launch. A later load never brings back their
        /// saved values.
        var recorded: Set<ProviderID> = []
        var hasLoaded = false
        var isWriteScheduled = false
        var cancelPending: (@Sendable () -> Void)?
    }

    /// - Parameter logFile: Also receives the warnings of a load or a write. The app passes the
    ///   file that the log setting turns on, which it turns on before the first load.
    public init(file: URL, logFile: LogFile = .shared) {
        self.file = file
        self.log = Log(.app, file: logFile)
    }

    /// `~/Library/Application Support/ClaudeMeter/readings.json` (`ClaudeMeter Debug` for a
    /// development build).
    public static var standardFile: URL {
        FileManager.default.homeDirectoryForCurrentUser
            .appending(path: "Library/Application Support/\(AppIdentity.folderName)/readings.json")
    }

    /// Reads the saved readings. A missing or unreadable file reads as empty. Each provider
    /// loads on its own: an entry that does not decode (an unknown provider or window kind,
    /// for example from another version) is skipped, and the others still load. A provider
    /// that was recorded or forgotten before the load keeps that newer value: it is neither
    /// merged nor returned.
    public func load() async -> [ProviderID: ProviderUsage] {
        let file = file
        let loaded: [ProviderID: ProviderUsage]
        do {
            let data = try await BlockingIO.run(timeout: .seconds(5)) { _ in
                try LocalFile.read(file, maxBytes: Self.maxFileBytes)
            }
            let entries = try JSONDecoder.meter.decode([String: Entry].self, from: data)
            var readings: [ProviderID: ProviderUsage] = [:]
            var skipped = 0
            for (key, entry) in entries {
                guard let id = ProviderID(rawValue: key), let usage = entry.usage,
                    usage.provider == id
                else {
                    skipped += 1
                    continue
                }
                if let usage = usage.persistable { readings[id] = usage }
            }
            if skipped > 0 {
                log.warning("Skipped \(skipped) saved readings that did not load.")
            }
            loaded = readings
        } catch LocalFile.ReadError.notFound {
            loaded = [:]
        } catch {
            log.warning("Ignored the saved readings: \(error.localizedDescription)")
            loaded = [:]
        }
        return state.withLock { state in
            state.hasLoaded = true
            let older = loaded.filter { !state.recorded.contains($0.key) }
            state.readings.merge(older) { current, _ in current }
            return older
        }
    }

    /// One saved provider value, or nil when it does not decode.
    private struct Entry: Decodable {
        let usage: ProviderUsage?

        init(from decoder: any Decoder) throws {
            usage = try? ProviderUsage(from: decoder)
        }
    }

    /// Records the newest value for a provider, or nil to forget it, and schedules a coalesced
    /// write when the stored value changed.
    public func record(_ usage: ProviderUsage?, for provider: ProviderID) {
        let persistable = usage?.persistable
        let timerToResume: (any DispatchSourceTimer)? = state.withLock { state in
            let wasRecorded = !state.recorded.insert(provider).inserted
            // Skip disk writes when the archive already holds the same value (for example
            // providers whose observations carry no identity owner, such as Antigravity).
            if state.readings[provider] == persistable, state.hasLoaded || wasRecorded {
                return nil
            }
            state.readings[provider] = persistable
            guard !state.isWriteScheduled else { return nil }
            state.isWriteScheduled = true
            let timer = DispatchSource.makeTimerSource(queue: queue)
            timer.schedule(deadline: .now() + Self.writeDebounce)
            timer.setEventHandler { [self] in
                timer.cancel()
                write()
            }
            state.cancelPending = { timer.cancel() }
            return timer
        }
        timerToResume?.resume()
    }

    /// Cancels any debounce delay and writes pending changes immediately.
    public func flush() {
        let (pending, cancel) = state.withLock { state -> (Bool, (@Sendable () -> Void)?) in
            let cancel = state.cancelPending
            state.cancelPending = nil
            return (state.isWriteScheduled, cancel)
        }
        cancel?()
        if pending {
            queue.sync { write() }
        } else {
            queue.sync {}
        }
    }

    private func write() {
        let readings: [ProviderID: ProviderUsage]? = state.withLock { state in
            guard state.isWriteScheduled else { return nil }
            state.isWriteScheduled = false
            state.cancelPending = nil
            return state.readings
        }
        guard let readings else { return }
        do {
            let directory = file.deletingLastPathComponent()
            try FileManager.default.createDirectory(
                at: directory, withIntermediateDirectories: true,
                attributes: [.posixPermissions: 0o700])
            // An existing folder keeps its mode, so set it on every write. The atomic write
            // creates the file with the default mode before it becomes 0600; a private folder
            // keeps other users out for that moment.
            try FileManager.default.setAttributes(
                [.posixPermissions: 0o700], ofItemAtPath: directory.path)
            let data = try JSONEncoder.meter.encode(readings)
            try data.write(to: file, options: [.atomic])
            try FileManager.default.setAttributes(
                [.posixPermissions: 0o600], ofItemAtPath: file.path)
        } catch {
            log.error("Could not save readings", error)
        }
    }
}

extension ProviderUsage {
    /// The part that may be stored: observed accounts with an identity owner.
    var persistable: ProviderUsage? {
        let accounts = accounts.filter { $0.hasObservation && $0.owner?.isPersistable == true }
        return accounts.isEmpty ? nil : ProviderUsage(provider: provider, accounts: accounts)
    }
}
