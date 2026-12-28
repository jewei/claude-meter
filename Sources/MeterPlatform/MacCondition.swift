import AwakeDaemon
import Foundation
import IOKit.ps

/// What decides whether the Mac may be kept awake now.
public struct MacCondition: Equatable, Sendable {
    /// The charge in percent while the Mac runs on its battery. Nil on power.
    public var batteryCharge: Int?
    /// The thermal state is serious or critical.
    public var isHot: Bool
    /// The lid is shut and nothing makes up for it (``SleepRegistry/lidCallsForSleep``).
    public var lidCallsForSleep: Bool
    /// Sleep is held off now, by this app or by the user (``SleepRegistry/isSleepDisabled``).
    public var isSleepDisabled: Bool

    public init(
        batteryCharge: Int? = nil, isHot: Bool = false, lidCallsForSleep: Bool = false,
        isSleepDisabled: Bool = false
    ) {
        self.batteryCharge = batteryCharge
        self.isHot = isHot
        self.lidCallsForSleep = lidCallsForSleep
        self.isSleepDisabled = isSleepDisabled
    }

    /// The live values.
    public static func current() -> MacCondition {
        let heat = ProcessInfo.processInfo.thermalState
        return MacCondition(
            batteryCharge: chargeOnBattery(), isHot: heat == .serious || heat == .critical,
            lidCallsForSleep: SleepRegistry.lidCallsForSleep,
            isSleepDisabled: SleepRegistry.isSleepDisabled)
    }

    private static func chargeOnBattery() -> Int? {
        guard let snapshot = IOPSCopyPowerSourcesInfo()?.takeRetainedValue(),
            let sources = IOPSCopyPowerSourcesList(snapshot)?.takeRetainedValue() as? [CFTypeRef]
        else { return nil }
        return charge(
            powerType: IOPSGetProvidingPowerSourceType(snapshot)?.takeUnretainedValue() as String?,
            sources: sources.compactMap {
                IOPSGetPowerSourceDescription(snapshot, $0)?.takeUnretainedValue()
                    as? [String: Any]
            })
    }

    /// The charge of the internal battery when it powers the Mac, else nil. A UPS or the
    /// battery of a mouse is also a power source.
    static func charge(powerType: String?, sources: [[String: Any]]) -> Int? {
        guard powerType == kIOPMBatteryPowerKey else { return nil }
        let battery = sources.first {
            $0[kIOPSTypeKey] as? String == kIOPSInternalBatteryType
        }
        guard let battery, let current = battery[kIOPSCurrentCapacityKey] as? Int,
            let maximum = battery[kIOPSMaxCapacityKey] as? Int, maximum > 0
        else { return nil }
        return current * 100 / maximum
    }
}
