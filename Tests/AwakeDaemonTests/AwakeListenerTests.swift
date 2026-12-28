import Foundation
import Security
import Testing

@testable import AwakeDaemon

/// Sends real requests to a daemon inside this process.
@Suite(.timeLimit(.minutes(1))) struct AwakeListenerTests {
    private let mac = FakeSwitch()

    /// Sends one request and returns the answer, or nil when none came.
    private func ask(
        _ endpoint: NSXPCListenerEndpoint,
        _ send: (any AwakeRequests, @escaping @Sendable (Bool) -> Void) -> Void
    ) async throws -> Bool? {
        let connection = NSXPCConnection(listenerEndpoint: endpoint)
        connection.remoteObjectInterface = NSXPCInterface(with: (any AwakeRequests).self)
        connection.activate()
        defer { connection.invalidate() }
        return await withCheckedContinuation { continuation in
            // The connection calls exactly one of the two.
            let proxy = connection.remoteObjectProxyWithErrorHandler { _ in
                continuation.resume(returning: nil)
            }
            guard let daemon = proxy as? any AwakeRequests else {
                continuation.resume(returning: nil)
                return
            }
            send(daemon) { continuation.resume(returning: $0) }
        }
    }

    @Test func answersTheRequestsOfTheApp() async throws {
        let listener = NSXPCListener.anonymous()
        let daemon = AwakeListener(listener: listener, mac: mac)
        daemon.start()
        defer { listener.invalidate() }

        #expect(try await ask(listener.endpoint) { $0.stayAwake(seconds: 60, reply: $1) } == true)
        #expect(mac.isOn && mac.isMarked)
        #expect(try await ask(listener.endpoint) { $0.letSleep(reply: $1) } == true)
        #expect(!mac.isOn && !mac.isMarked)

        mac.obeys = false
        #expect(try await ask(listener.endpoint) { $0.stayAwake(seconds: 60, reply: $1) } == false)
    }

    @Test(arguments: [Double.nan, .infinity, -.infinity])
    func refusesATimeThatIsNoNumber(seconds: Double) async throws {
        let listener = NSXPCListener.anonymous()
        let daemon = AwakeListener(listener: listener, mac: mac)
        daemon.start()
        defer { listener.invalidate() }
        let answer = try await ask(listener.endpoint) { $0.stayAwake(seconds: seconds, reply: $1) }
        #expect(answer == false)
        #expect(mac.actions == [])
    }

    /// Foundation raises an exception for a requirement with a mistake in it.
    @Test func theRequirementIsValid() {
        let name = AwakeService.name(ofApp: "com.jewei.claudemeter")
        #expect(name == "com.jewei.claudemeter.awake")
        var requirement: SecRequirement?
        let text = AwakeService.requirement(for: name)
        #expect(
            SecRequirementCreateWithString(text as CFString, [], &requirement) == errSecSuccess)
        #expect(text.contains(#"identifier "com.jewei.claudemeter.awake""#))
    }
}
