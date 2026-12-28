import Foundation

/// The root daemon: takes the requests of the app and runs the lease.
///
/// launchd starts it for a request, when the Mac starts, and after a crash. It ends when it
/// has had nothing to do for a while, so no root process stays around.
///
/// `@unchecked Sendable`: `lease` and `idleSince` are touched only on the serial queue
/// `queue`; the other properties do not change after `init`.
public final class AwakeListener: NSObject, @unchecked Sendable {
    /// How often it checks whether the lease is over.
    static let checkInterval: Duration = .seconds(5)
    /// How long it stays without a lease. launchd delays the next start of a job that ran for
    /// less than 10 s.
    static let idleLimit: Duration = .seconds(30)

    private let queue = DispatchQueue(label: "com.jewei.claudemeter.awake")
    private let listener: NSXPCListener
    private let clock = ContinuousClock()
    private let lease: AwakeLease
    private var idleSince: ContinuousClock.Instant

    init(listener: NSXPCListener, mac: any SleepSwitching) {
        self.listener = listener
        lease = AwakeLease(mac: mac, now: clock.now)
        idleSince = clock.now
    }

    /// Runs the daemon of the app `bundleID` in this process.
    public static func run(forApp bundleID: String) -> Never {
        let service = AwakeService.name(ofApp: bundleID)
        let listener = NSXPCListener(machServiceName: service)
        listener.setConnectionCodeSigningRequirement(AwakeService.requirement(for: bundleID))
        let daemon = AwakeListener(listener: listener, mac: SleepSwitch(service: service))
        daemon.start()

        let timer = DispatchSource.makeTimerSource(queue: daemon.queue)
        timer.schedule(deadline: .now(), repeating: Double(checkInterval.components.seconds))
        timer.setEventHandler { daemon.check(exit: exit) }
        timer.resume()

        // launchd ends the daemon with SIGTERM: when the Mac shuts down, and when the user turns
        // it off or removes the app. Nobody could turn the switch off after that.
        signal(SIGTERM, SIG_IGN)
        let termination = DispatchSource.makeSignalSource(signal: SIGTERM, queue: daemon.queue)
        termination.setEventHandler {
            exit(daemon.lease.finish(sleepsWithLid: false, now: daemon.clock.now) ? 0 : 1)
        }
        termination.resume()

        withExtendedLifetime((daemon, timer, termination)) { dispatchMain() }
    }

    func start() {
        listener.delegate = self
        listener.activate()
    }

    /// Runs on `queue`.
    private func check(exit: (Int32) -> Never) {
        lease.check(now: clock.now)
        if lease.isRunning { idleSince = clock.now }
        if clock.now - idleSince > Self.idleLimit { exit(0) }
    }
}

extension AwakeListener: NSXPCListenerDelegate {
    public func listener(
        _ listener: NSXPCListener, shouldAcceptNewConnection connection: NSXPCConnection
    ) -> Bool {
        connection.exportedInterface = NSXPCInterface(with: (any AwakeRequests).self)
        connection.exportedObject = self
        connection.activate()
        return true
    }
}

extension AwakeListener: AwakeRequests {
    public func stayAwake(seconds: Double, reply: @escaping @Sendable (Bool) -> Void) {
        queue.async { [self] in reply(lease.renew(seconds: seconds, now: clock.now)) }
    }

    public func letSleep(reply: @escaping @Sendable (Bool) -> Void) {
        queue.async { [self] in reply(lease.finish(now: clock.now)) }
    }
}
