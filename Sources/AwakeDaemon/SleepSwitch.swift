import Foundation

/// What a lease needs from macOS. The live implementation is ``SleepSwitch``.
protocol SleepSwitching {
    /// The switch is on, whoever turned it on.
    var isOn: Bool { get }
    /// Turns the switch on or off. Returns whether macOS now has that value.
    func turn(on: Bool) -> Bool

    /// The daemon turned the switch on. The mark survives a crash and a restart, as the switch
    /// itself does.
    var isMarked: Bool { get }
    /// Returns false when the mark could not be saved.
    func mark() -> Bool
    func removeMark()

    /// See ``Lid/callsForSleep``.
    var lidCallsForSleep: Bool { get }
    /// Asks macOS to sleep. It can refuse.
    func sleepNow()
}

/// The switch behind `pmset disablesleep`, the only one that also keeps a Mac with a shut lid
/// awake. Turning it needs root.
struct SleepSwitch: SleepSwitching {
    /// How long `pmset` may take.
    private static let limit: DispatchTimeInterval = .seconds(10)

    /// An empty file in a folder that only root can write.
    let markPath: String

    init(service: String) {
        markPath = "/var/db/\(service)"
    }

    var isOn: Bool { SleepRegistry.isSleepDisabled }

    func turn(on: Bool) -> Bool {
        guard pmset("-a", "disablesleep", on ? "1" : "0") else { return false }
        // The kernel can get the value a moment after `pmset` returns.
        for _ in 0..<20 where isOn != on { usleep(100_000) }
        return isOn == on
    }

    var isMarked: Bool { FileManager.default.fileExists(atPath: markPath) }

    func mark() -> Bool { FileManager.default.createFile(atPath: markPath, contents: nil) }

    func removeMark() { try? FileManager.default.removeItem(atPath: markPath) }

    var lidCallsForSleep: Bool { SleepRegistry.lid.callsForSleep }

    func sleepNow() { _ = pmset("sleepnow") }

    /// Runs `pmset` and returns whether it succeeded in time.
    private func pmset(_ arguments: String...) -> Bool {
        let process = Process()
        process.executableURL = URL(filePath: "/usr/bin/pmset")
        process.arguments = arguments
        process.environment = [:]
        process.standardInput = FileHandle.nullDevice
        process.standardOutput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice
        let ended = DispatchSemaphore(value: 0)
        process.terminationHandler = { _ in ended.signal() }
        do { try process.run() } catch { return false }
        guard ended.wait(timeout: .now() + Self.limit) == .success else {
            process.terminate()
            return false
        }
        return process.terminationStatus == 0
    }
}
