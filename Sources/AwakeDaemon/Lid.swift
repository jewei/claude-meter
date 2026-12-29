/// The lid, and what can make up for a shut one.
public struct Lid: Equatable, Sendable {
    /// False on a Mac without a lid.
    public var isShut: Bool
    public var isOnBattery: Bool
    /// False for a display that macOS does not drive itself, such as one on a DisplayLink dock.
    public var hasExternalDisplay: Bool
    /// The last answer of the kernel to "does the shut lid cause sleep?". It is often old. The
    /// kernel does not answer again when a display comes or goes with the lid shut, and after a
    /// wake it says no.
    public var kernelWantsSleep: Bool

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
    /// answer. On power both sources must agree: to stay awake there does less harm than to
    /// fall asleep while somebody works on the external display.
    public var callsForSleep: Bool {
        isShut && (isOnBattery || (kernelWantsSleep && !hasExternalDisplay))
    }

    /// Nobody can see a display, so they should be off.
    public var hidesDisplays: Bool { callsForSleep && !hasExternalDisplay }
}
