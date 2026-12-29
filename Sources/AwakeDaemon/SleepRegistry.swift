import Foundation
import IOKit
import IOKit.ps

/// What macOS says about sleep and the lid. Reading it needs no rights.
public enum SleepRegistry {
    /// The switch behind `pmset disablesleep` is on, so nothing puts the Mac to sleep.
    public static var isSleepDisabled: Bool { flag("SleepDisabled") }

    public static var lid: Lid {
        Lid(
            isShut: flag("AppleClamshellState"), isOnBattery: isOnBattery,
            hasExternalDisplay: hasExternalDisplay,
            kernelWantsSleep: flag("AppleClamshellCausesSleep"))
    }

    private static var isOnBattery: Bool {
        guard let sources = IOPSCopyPowerSourcesInfo()?.takeRetainedValue() else { return false }
        let type = IOPSGetProvidingPowerSourceType(sources)?.takeUnretainedValue()
        return type as String? == kIOPMBatteryPowerKey
    }

    /// Apple silicon has one of these services for each display. The display list of
    /// CoreGraphics is no help: with the lid shut it keeps a display that is gone, and a root
    /// process has none. On an Intel Mac the kernel's answer covers this.
    private static var hasExternalDisplay: Bool {
        var services: io_iterator_t = IO_OBJECT_NULL
        guard
            IOServiceGetMatchingServices(
                kIOMainPortDefault, IOServiceMatching("DCPAVServiceProxy"), &services)
                == KERN_SUCCESS
        else { return false }
        defer { IOObjectRelease(services) }
        while case let service = IOIteratorNext(services), service != IO_OBJECT_NULL {
            defer { IOObjectRelease(service) }
            if property("Location", of: service) as? String == "External" { return true }
        }
        return false
    }

    private static func flag(_ name: String) -> Bool {
        let root = IOServiceGetMatchingService(
            kIOMainPortDefault, IOServiceMatching("IOPMrootDomain"))
        guard root != IO_OBJECT_NULL else { return false }
        defer { IOObjectRelease(root) }
        return property(name, of: root) as? Bool ?? false
    }

    private static func property(_ name: String, of service: io_service_t) -> Any? {
        IORegistryEntryCreateCFProperty(service, name as CFString, kCFAllocatorDefault, 0)?
            .takeRetainedValue()
    }
}
