import Foundation
import IOKit

/// What the kernel's power management says about sleep. Reading it needs no rights.
public enum SleepRegistry {
    /// The switch behind `pmset disablesleep` is on, so nothing puts the Mac to sleep.
    public static var isSleepDisabled: Bool { flag("SleepDisabled") }

    /// The lid is shut and nothing makes up for it, so macOS wants to sleep. False for a Mac
    /// that runs with a shut lid on power and an external display, and for a Mac without a lid.
    public static var lidCallsForSleep: Bool {
        flag("AppleClamshellState") && flag("AppleClamshellCausesSleep")
    }

    private static func flag(_ name: String) -> Bool {
        let root = IOServiceGetMatchingService(
            kIOMainPortDefault, IOServiceMatching("IOPMrootDomain"))
        guard root != IO_OBJECT_NULL else { return false }
        defer { IOObjectRelease(root) }
        let value = IORegistryEntryCreateCFProperty(root, name as CFString, kCFAllocatorDefault, 0)
        return value?.takeRetainedValue() as? Bool ?? false
    }
}
