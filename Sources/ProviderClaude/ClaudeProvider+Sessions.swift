import Foundation
import MeterPlatform

extension ClaudeProvider {
    /// How many Claude Code sessions work now (``SessionRegistry``), in the folders that
    /// `select` picks from every config dir for `configuration`. Two folders that share their
    /// sessions count each once.
    ///
    /// Nil when the count is unknown, because the folders cannot be listed in time. The caller
    /// polls often, so at most one read waits on a stuck folder: while it does, the next calls
    /// return nil at once. The reads use the pool of history scans, so a stuck folder cannot
    /// make quota reads fail.
    public func workingSessionCount(
        for configuration: ClaudeConfiguration,
        in select: @escaping @Sendable ([ClaudeAccount]) -> [URL]
    ) async -> Int? {
        let (home, scan) = (home, automatic.scan)
        let key = "claude-sessions/\(home.path)"
        guard !BlockingIO.history.isStuck(key) else { return nil }
        return try? await BlockingIO.history.run(timeout: limits.discovery, key: key) { _ in
            var working: Set<Int32> = []
            for directory in select(try scan(home, configuration)) {
                working.formUnion(SessionRegistry.workingProcesses(in: directory))
            }
            return working.count
        }
    }
}
