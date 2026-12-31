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
    /// macOS answers that it has unregistered a daemon a moment before it has, and until then it
    /// refuses to register it. So this waits for that, but not forever.
    func registerAgain(sleep: @Sendable (TimeInterval) async throws -> Void) async throws {
        try await unregister()
        for _ in 1...30 {
            guard await approval() != .notRegistered else { break }
            try await sleep(0.1)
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
