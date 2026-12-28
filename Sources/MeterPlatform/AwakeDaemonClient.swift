import AwakeDaemon
import Foundation
import ServiceManagement

/// The app's side of the root daemon that keeps the Mac awake (``AwakeRequests``): its
/// registration with macOS, and the requests to it.
public struct AwakeDaemonClient: Sendable {
    public enum Approval: Equatable, Sendable {
        case approved
        /// The user must allow it in System Settings > Login Items.
        case waiting
        /// macOS does not know the daemon. ``register()`` tells it.
        case notRegistered
    }

    /// The daemon answered that macOS did not do what it asked.
    public struct RefusedError: Error, LocalizedError, Equatable, Sendable {
        public init() {}

        public var errorDescription: String? { "macOS did not change its sleep setting." }
    }

    /// Longer than the daemon needs for a `pmset` that hangs.
    private static let requestLimit: Duration = .seconds(15)
    private static let registrationLimit: Duration = .seconds(10)

    private let name: String

    public init() {
        self.init(name: AwakeService.name(ofApp: AppIdentity.bundleID))
    }

    init(name: String) {
        self.name = name
    }

    private var plist: String { name + ".plist" }

    // MARK: - Registration

    public func approval() async -> Approval {
        // The answer comes from another process.
        let status = try? await BlockingIO.run(timeout: Self.registrationLimit) { [plist] _ in
            SMAppService.daemon(plistName: plist).status
        }
        return status.map(Self.approval) ?? .notRegistered
    }

    static func approval(of status: SMAppService.Status) -> Approval {
        switch status {
        case .enabled: .approved
        case .requiresApproval: .waiting
        // Before the first registration, macOS answers `notFound`, not `notRegistered`.
        case .notRegistered, .notFound: .notRegistered
        @unknown default: .notRegistered
        }
    }

    /// Tells macOS about the daemon. macOS then asks the user to allow it, once.
    public func register() async throws {
        try await BlockingIO.run(timeout: Self.registrationLimit) { [plist] _ in
            let service = SMAppService.daemon(plistName: plist)
            do {
                try service.register()
            } catch {
                // A daemon that waits for the user is registered, and still an error.
                guard service.status == .requiresApproval else { throw error }
            }
        }
    }

    /// Registers the daemon again. macOS may refuse to start the daemon of an updated app
    /// until then. This ends a running daemon, which lets the Mac sleep first.
    public func registerAgain() async throws {
        try await SMAppService.daemon(plistName: plist).unregister()
        try await register()
    }

    /// Opens System Settings where the user allows the daemon.
    @MainActor public static func openSystemSettings() {
        SMAppService.openSystemSettingsLoginItems()
    }

    // MARK: - Requests

    /// Keeps the Mac awake for `seconds` from now, also with the lid shut.
    public func stayAwake(for seconds: TimeInterval) async throws {
        try await request { $0.stayAwake(seconds: seconds, reply: $1) }
    }

    /// Lets the Mac sleep again, at once when its lid is shut.
    public func letSleep() async throws {
        try await request { $0.letSleep(reply: $1) }
    }

    /// Sends one request over its own connection, so a daemon that ended in between costs
    /// nothing: macOS starts it again.
    private func request(
        _ send: @escaping @Sendable (any AwakeRequests, @escaping @Sendable (Bool) -> Void) -> Void
    ) async throws {
        // Unsafe only by name: a connection takes calls from any thread, and only the closure
        // below uses it while this function waits.
        nonisolated(unsafe) let connection = NSXPCConnection(
            machServiceName: name, options: .privileged)
        connection.remoteObjectInterface = NSXPCInterface(with: (any AwakeRequests).self)
        connection.setCodeSigningRequirement(AwakeService.requirement(for: name))
        connection.activate()
        // This also ends a request that is still waiting at the limit.
        defer { connection.invalidate() }
        let accepted = try await withDeadline(Self.requestLimit) {
            try await withCheckedContinuation {
                (continuation: CheckedContinuation<Result<Bool, any Error>, Never>) in
                let answer = ResumeOnce(continuation)
                let daemon = connection.remoteObjectProxyWithErrorHandler {
                    answer.resume(.failure($0))
                }
                guard let daemon = daemon as? any AwakeRequests else {
                    answer.resume(.success(false))
                    return
                }
                send(daemon) { answer.resume(.success($0)) }
            }.get()
        }
        guard accepted else { throw RefusedError() }
    }
}
