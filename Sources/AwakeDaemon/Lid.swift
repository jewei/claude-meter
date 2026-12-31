/// The lid, and what can make up for a shut one.
public struct Lid: Equatable, Sendable {
    /// How long a display must be missing, while the lid stays shut, before it counts as gone.
    /// Some displays drop their connection for a few seconds: again and again while they sleep,
    /// and when they wake. macOS stays awake then.
    static let displayGrace: Duration = .seconds(8)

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
    /// An external display went away while the lid was shut. Only ``after(_:at:)`` can tell.
    public private(set) var lostDisplay = false
    /// Since when a display is missing that still counts as ``hasExternalDisplay``.
    private var displayMissingSince: ContinuousClock.Instant?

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

    /// The external display is missing, maybe only for a moment. The next readings tell.
    public var isDisplayMissing: Bool { displayMissingSince != nil }

    /// This reading, taken at `now`, with what only the ones before it can tell.
    public func after(_ last: Lid, at now: ContinuousClock.Instant) -> Lid {
        // The kernel answers when the lid shuts, so then nothing is in doubt.
        guard isShut, last.isShut, !hasExternalDisplay else { return self }
        var lid = self
        let isMissingNow = last.hasExternalDisplay && !last.isDisplayMissing
        lid.lostDisplay = last.lostDisplay || isMissingNow
        // One cable can bring power and a display, which shows up a few seconds later.
        let isPluggedInNow = last.isOnBattery && !isOnBattery
        let since = isMissingNow || isPluggedInNow ? now : last.displayMissingSince
        if let since, now - since < Self.displayGrace {
            lid.hasExternalDisplay = true
            lid.displayMissingSince = since
        }
        return lid
    }
}
