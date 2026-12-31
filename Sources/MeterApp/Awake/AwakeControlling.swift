import Foundation
import MeterPlatform

/// The root daemon, as ``KeepAwake`` uses it. The live implementation asks launchd.
public protocol AwakeControlling: Sendable {
    func approval() async -> AwakeDaemonClient.Approval
    func register() async throws
    func unregister() async throws
    func stayAwake(for seconds: TimeInterval) async throws
    func letSleep() async throws
}

extension AwakeDaemonClient: AwakeControlling {}

extension AwakeControlling {
    /// Registers the daemon again. This ends the one that runs, which lets the Mac sleep first.
    ///
    /// Apple says that a daemon can be registered again as soon as it is unregistered. macOS 27.3
    /// refuses that for up to a second, and ``approval()`` does not show it: it already answers
    /// that macOS does not know the daemon. So this tries until macOS accepts it, for 10 s.
    func registerAgain(sleep: @Sendable (TimeInterval) async throws -> Void) async throws {
        try await unregister()
        for _ in 1...40 {
            do { return try await register() } catch { try await sleep(0.25) }
        }
        try await register()
    }
}

/// Stands in where nothing may change how the Mac sleeps: previews and tests.
struct UnavailableAwakeDaemon: AwakeControlling {
    func approval() async -> AwakeDaemonClient.Approval { .notRegistered }
    func register() async throws {}
    func unregister() async throws {}
    func stayAwake(for seconds: TimeInterval) async throws {}
    func letSleep() async throws {}
}
