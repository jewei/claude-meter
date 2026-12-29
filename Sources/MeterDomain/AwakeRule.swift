import Foundation

/// Decides whether "Keep awake" holds off sleep now. It does so only while the Mac is plugged in:
/// an unplugged Mac is often in a bag, hot and without a network.
public enum AwakeRule {
    /// Agents have finished when none has worked for this long. They pause between two steps.
    public static let agentGrace: TimeInterval = 10 * 60
    /// The charge in percent from which the Mac may sleep while nothing charges its battery.
    public static let lowBattery = 20

    public enum Decision: Equatable, Sendable {
        case stayAwake
        /// The Mac may sleep now. It stays awake again when the reason goes away.
        case maySleep(Reason)
        /// The end time has come, so "Keep awake" turns off.
        case over
    }

    public enum Reason: Equatable, Sendable {
        case unplugged
        case agentsFinished
        /// The Mac is plugged in, but its charger is too weak.
        case lowBattery
        case heat
    }

    /// - Parameters:
    ///   - end: when it ends, or nil without an end time.
    ///   - lastAgentWork: when an agent last worked, or nil when the agents do not matter.
    ///   - isOnBattery: the Mac is not plugged in.
    ///   - batteryCharge: the charge in percent, or nil while the battery charges.
    public static func decide(
        end: Date?, lastAgentWork: Date?, isOnBattery: Bool, batteryCharge: Int?, isHot: Bool,
        now: Date
    ) -> Decision {
        if let end, end <= now { return .over }
        if isOnBattery { return .maySleep(.unplugged) }
        // With sleep held off, macOS itself no longer sleeps for heat or an empty battery.
        if isHot { return .maySleep(.heat) }
        if let batteryCharge, batteryCharge <= lowBattery { return .maySleep(.lowBattery) }
        if let lastAgentWork, now.timeIntervalSince(lastAgentWork) >= agentGrace {
            return .maySleep(.agentsFinished)
        }
        return .stayAwake
    }
}
