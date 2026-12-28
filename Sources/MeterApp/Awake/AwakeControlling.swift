import Foundation
import MeterPlatform

/// The root daemon, as ``KeepAwake`` uses it. The live implementation asks launchd.
public protocol AwakeControlling: Sendable {
    func approval() async -> AwakeDaemonClient.Approval
    func register() async throws
    func registerAgain() async throws
    func stayAwake(for seconds: TimeInterval) async throws
    func letSleep() async throws
}

extension AwakeDaemonClient: AwakeControlling {}

/// Stands in where nothing may change how the Mac sleeps: previews and tests.
struct UnavailableAwakeDaemon: AwakeControlling {
    func approval() async -> AwakeDaemonClient.Approval { .notRegistered }
    func register() async throws {}
    func registerAgain() async throws {}
    func stayAwake(for seconds: TimeInterval) async throws {}
    func letSleep() async throws {}
}
