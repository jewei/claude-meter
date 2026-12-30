import AwakeDaemon
import CoreGraphics
import Foundation
import IOKit.ps

/// What decides whether the Mac may be kept awake now, and whether its display should be on.
public struct MacCondition: Equatable, Sendable {
    /// The battery's temperature in °C from which the Mac is too hot. The thermal state alone
    /// is not enough: it follows the chips, and it stays nominal while a shut Mac heats up in
    /// a bag.
    static let hotBattery = 45.0

    /// The Mac is not plugged in.
    public var isOnBattery: Bool
    /// The charge in percent while nothing charges the battery. Nil while it charges, and
    /// without a battery. A charger that is too weak counts as none: the battery drains.
    public var batteryCharge: Int?
    /// The thermal state is serious or critical, or the battery is hot.
    public var isHot: Bool
    /// The Mac sleeps, but it is up for a moment by itself (``SleepRegistry/isDarkWake``).
    public var isDarkWake: Bool
    /// The lid is shut and there is no other display (``Lid/hidesDisplays``).
    public var hidesDisplays: Bool
    /// The next reading should come soon (``Lid/isDisplayMissing``).
    public var isDisplayMissing: Bool
    /// Sleep is held off now, by this app or by the user (``SleepRegistry/isSleepDisabled``).
    public var isSleepDisabled: Bool
    public var isDisplayOn: Bool
    /// How long nobody has used the Mac, neither at its keyboard nor from another computer.
    public var idleTime: TimeInterval
    /// What the next reading needs from this one.
    private var lid = Lid()

    public init(
        isOnBattery: Bool = false, batteryCharge: Int? = nil, isHot: Bool = false,
        isDarkWake: Bool = false, hidesDisplays: Bool = false, isDisplayMissing: Bool = false,
        isSleepDisabled: Bool = false, isDisplayOn: Bool = true, idleTime: TimeInterval = 0
    ) {
        self.isOnBattery = isOnBattery
        self.batteryCharge = batteryCharge
        self.isHot = isHot
        self.isDarkWake = isDarkWake
        self.hidesDisplays = hidesDisplays
        self.isDisplayMissing = isDisplayMissing
        self.isSleepDisabled = isSleepDisabled
        self.isDisplayOn = isDisplayOn
        self.idleTime = idleTime
    }

    /// The live values. `last` is the reading before this one, if there is one.
    public static func current(after last: MacCondition = MacCondition()) -> MacCondition {
        let heat = ProcessInfo.processInfo.thermalState
        let battery = batteryTemperature() ?? 0
        let lid = SleepRegistry.lid.after(last.lid, at: .now)
        var condition = MacCondition(
            isOnBattery: lid.isOnBattery, batteryCharge: chargeWithoutCharger(),
            isHot: heat == .serious || heat == .critical || battery >= hotBattery,
            isDarkWake: SleepRegistry.isDarkWake, hidesDisplays: lid.hidesDisplays,
            isDisplayMissing: lid.isDisplayMissing,
            isSleepDisabled: SleepRegistry.isSleepDisabled, isDisplayOn: isAnyDisplayOn(),
            idleTime: secondsSinceInput())
        condition.lid = lid
        return condition
    }

    // MARK: - The battery

    private static func chargeWithoutCharger() -> Int? {
        guard let snapshot = IOPSCopyPowerSourcesInfo()?.takeRetainedValue(),
            let sources = IOPSCopyPowerSourcesList(snapshot)?.takeRetainedValue() as? [CFTypeRef]
        else { return nil }
        return charge(
            of: sources.compactMap {
                IOPSGetPowerSourceDescription(snapshot, $0)?.takeUnretainedValue()
                    as? [String: Any]
            })
    }

    /// The charge of the internal battery while nothing charges it, else nil. A UPS or the
    /// battery of a mouse is also a power source.
    static func charge(of sources: [[String: Any]]) -> Int? {
        let battery = sources.first {
            $0[kIOPSTypeKey] as? String == kIOPSInternalBatteryType
        }
        guard let battery, battery[kIOPSIsChargingKey] as? Bool != true,
            let current = battery[kIOPSCurrentCapacityKey] as? Int,
            let maximum = battery[kIOPSMaxCapacityKey] as? Int, maximum > 0
        else { return nil }
        return current * 100 / maximum
    }

    /// In °C, or nil without a battery. macOS 27 keeps the value in the battery's pack, and
    /// older versions in the battery itself, both in hundredths.
    static func batteryTemperature() -> Double? {
        let pack = property("BatteryData", of: "AppleSmartBatteryPack") as? [String: Any]
        let value = pack?["Temperature"] ?? property("Temperature", of: "AppleSmartBattery")
        return (value as? Int).map { Double($0) / 100 }
    }

    private static func property(_ name: String, of service: String) -> Any? {
        let service = IOServiceGetMatchingService(kIOMainPortDefault, IOServiceMatching(service))
        guard service != IO_OBJECT_NULL else { return nil }
        defer { IOObjectRelease(service) }
        return IORegistryEntryCreateCFProperty(service, name as CFString, kCFAllocatorDefault, 0)?
            .takeRetainedValue()
    }

    // MARK: - The display

    /// A display that sleeps stays in the list. When there is no list, the answer is yes,
    /// because a request to turn off a dark display does nothing.
    private static func isAnyDisplayOn() -> Bool {
        var displays = [CGDirectDisplayID](repeating: kCGNullDirectDisplay, count: 16)
        var count: UInt32 = 0
        guard CGGetOnlineDisplayList(UInt32(displays.count), &displays, &count) == .success else {
            return true
        }
        return displays.prefix(Int(count)).contains { CGDisplayIsAsleep($0) == 0 }
    }

    private static func secondsSinceInput() -> TimeInterval {
        // `kCGAnyInputEventType`, which Swift does not import.
        guard let anyInput = CGEventType(rawValue: ~0) else { return 0 }
        return CGEventSource.secondsSinceLastEventType(
            .combinedSessionState, eventType: anyInput)
    }
}
