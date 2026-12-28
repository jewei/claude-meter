import Foundation

/// Decides whether "Keep awake" holds off sleep now.
public enum AwakeRule {
    /// Agents have finished when none has worked for this long. They pause between two steps.
    public static let agentGrace: TimeInterval = 10 * 60
    /// The charge in percent from which the Mac may sleep while it runs on its battery.
    public static let lowBattery = 20

    public enum Decision: Equatable, Sendable {
        case stayAwake
        /// The Mac may sleep now. It stays awake again when the reason goes away.
        case maySleep(Reason)
        /// The end time has come, so "Keep awake" turns off.
        case over
    }

    public enum Reason: Equatable, Sendable {
        case agentsFinished
        case lowBattery
        case heat
    }

    /// - Parameters:
    ///   - end: when it ends, or nil without an end time.
    ///   - lastAgentWork: when an agent last worked, or nil when the agents do not matter.
    ///   - batteryCharge: the charge in percent, or nil when the Mac does not run on a battery.
    public static func decide(
        end: Date?, lastAgentWork: Date?, batteryCharge: Int?, isHot: Bool, now: Date
    ) -> Decision {
        if let end, end <= now { return .over }
        // With sleep held off, macOS itself no longer sleeps for heat or an empty battery.
        if isHot { return .maySleep(.heat) }
        if let batteryCharge, batteryCharge <= lowBattery { return .maySleep(.lowBattery) }
        if let lastAgentWork, now.timeIntervalSince(lastAgentWork) >= agentGrace {
            return .maySleep(.agentsFinished)
        }
        return .stayAwake
    }
}
