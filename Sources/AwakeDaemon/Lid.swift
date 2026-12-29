/// The lid, and what can make up for a shut one.
public struct Lid: Equatable, Sendable {
    /// False on a Mac without a lid.
    public var isShut: Bool
    /// The Mac is not plugged in. False on a Mac without a battery.
    public var isOnBattery: Bool
    /// False for a display that macOS does not drive itself, such as one on a DisplayLink dock.
    public var hasExternalDisplay: Bool
    /// The last answer of the kernel to "does the shut lid cause sleep?". It is often old. The
    /// kernel does not answer again when a display comes or goes with the lid shut, and after a
    /// wake it says no.
    public var kernelWantsSleep: Bool
    /// An external display went away while the lid was shut. Only ``after(_:)`` can tell.
    public private(set) var lostDisplay = false

    public init(
        isShut: Bool = false, isOnBattery: Bool = false, hasExternalDisplay: Bool = false,
        kernelWantsSleep: Bool = false
    ) {
        self.isShut = isShut
        self.isOnBattery = isOnBattery
        self.hasExternalDisplay = hasExternalDisplay
        self.kernelWantsSleep = kernelWantsSleep
    }

    /// The Mac belongs asleep: macOS runs one with a shut lid only on power and with an
    /// external display.
    ///
    /// On battery the lid alone decides, so a Mac that leaves its desk never depends on an old
    /// answer. On power there can be a display that nothing here sees: to stay awake there does
    /// less harm than to fall asleep while somebody works on it.
    public var callsForSleep: Bool {
        isShut && (isOnBattery || (!hasExternalDisplay && (kernelWantsSleep || lostDisplay)))
    }

    /// Nobody can see a display, so they should be off.
    public var hidesDisplays: Bool { callsForSleep && !hasExternalDisplay }

    /// This reading, with what only the one before it can tell.
    public func after(_ last: Lid) -> Lid {
        var lid = self
        lid.lostDisplay =
            isShut && last.isShut && !hasExternalDisplay
            && (last.hasExternalDisplay || last.lostDisplay)
        return lid
    }
}
