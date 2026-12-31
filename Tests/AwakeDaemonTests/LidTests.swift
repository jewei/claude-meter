import Testing

@testable import AwakeDaemon

@Suite struct LidTests {
    struct Case: CustomTestStringConvertible, Sendable {
        let testDescription: String
        let lid: Lid
        var callsForSleep = false
        var hidesDisplays = false
    }

    /// `kernelWantsSleep` is the old answer that each case leaves behind.
    static let cases = [
        Case(
            testDescription: "open on battery",
            lid: Lid(isOnBattery: true, kernelWantsSleep: true)),
        Case(
            testDescription: "shut on battery",
            lid: Lid(isShut: true, isOnBattery: true, kernelWantsSleep: true),
            callsForSleep: true, hidesDisplays: true),
        Case(
            testDescription: "left the desk with the lid shut",
            lid: Lid(isShut: true, isOnBattery: true), callsForSleep: true, hidesDisplays: true),
        Case(
            testDescription: "a display but no power",
            lid: Lid(isShut: true, isOnBattery: true, hasExternalDisplay: true),
            callsForSleep: true),
        Case(testDescription: "at the desk", lid: Lid(isShut: true, hasExternalDisplay: true)),
        Case(
            testDescription: "came to the desk while it was kept awake",
            lid: Lid(isShut: true, hasExternalDisplay: true, kernelWantsSleep: true)),
        Case(
            testDescription: "on its charger", lid: Lid(isShut: true, kernelWantsSleep: true),
            callsForSleep: true, hidesDisplays: true),
        Case(testDescription: "at a DisplayLink desk", lid: Lid(isShut: true)),
    ]

    @Test(arguments: cases) func followsTheLidAndNotAnOldAnswer(_ test: Case) {
        #expect(test.lid.callsForSleep == test.callsForSleep)
        #expect(test.lid.hidesDisplays == test.hidesDisplays)
    }

    private static let start = ContinuousClock.now
    private let atTheDesk = Lid(isShut: true, hasExternalDisplay: true)

    /// Reads a Mac that was at the desk every 5 s, as the daemon does. Each element says whether
    /// the display is there.
    private func readings(_ display: [Bool], kernelWantsSleep: Bool = false) -> [Lid] {
        var last = atTheDesk
        return display.enumerated().map { index, isThere in
            let lid = Lid(
                isShut: true, hasExternalDisplay: isThere, kernelWantsSleep: kernelWantsSleep)
            last = lid.after(last, at: Self.start + .seconds(5 * index))
            return last
        }
    }

    /// Somebody turns the display off, or pulls its cable, and the charger stays.
    @Test func remembersADisplayThatWent() throws {
        let lids = readings([false, false, false, false])
        #expect(lids.map(\.callsForSleep) == [false, false, true, true])
        #expect(lids.map(\.hidesDisplays) == [false, false, true, true])
        #expect(lids.map(\.isDisplayMissing) == [true, true, false, false])
        let gone = try #require(lids.last)
        let later = Self.start + .seconds(20)
        #expect(!atTheDesk.after(gone, at: later).callsForSleep)
        #expect(!Lid().after(gone, at: later).callsForSleep)
        #expect(!Lid(isShut: true).after(Lid(), at: later).callsForSleep)
    }

    /// Some displays do this about every 11 s while they sleep, for 1 to 3 s.
    @Test(arguments: [false, true]) func aDisplayThatDropsOutStillCounts(kernelWantsSleep: Bool) {
        let display = [false, true, false, false, true, true, false, true]
        let lids = readings(display, kernelWantsSleep: kernelWantsSleep)
        #expect(lids.allSatisfy { !$0.callsForSleep && !$0.hidesDisplays })
        #expect(lids.map(\.isDisplayMissing) == display.map { !$0 })
    }

    /// One cable can bring power and a display. The display shows up about 2 s after the power.
    /// The Mac slept in between, after one look on battery or more.
    @Test(arguments: [[0], [0, 60]], [true, false])
    func waitsForADisplayThatComesWithThePower(looksOnBattery: [Int], hadDisplay: Bool) {
        let charging = Lid(isShut: true)
        var asleep = hadDisplay ? atTheDesk : charging
        for second in looksOnBattery {
            asleep = Lid(isShut: true, isOnBattery: true)
                .after(asleep, at: Self.start + .seconds(second))
        }
        var lids: [Lid] = []
        for second in [100, 105, 110] {
            let lid = charging.after(lids.last ?? asleep, at: Self.start + .seconds(second))
            lids.append(lid)
        }
        #expect(lids.map(\.isDisplayMissing) == [true, true, false])
        // Only a charger came. Without a display before, this can be a DisplayLink desk.
        #expect(lids.map(\.hidesDisplays) == [false, false, hadDisplay])
        let docked = atTheDesk.after(lids[0], at: Self.start + .seconds(105))
        #expect(!docked.hidesDisplays && !docked.isDisplayMissing)
    }

    /// The lid was open when the display went, so the kernel answers when it shuts.
    @Test func theKernelDecidesWhenTheLidShuts() {
        let open = Lid(hasExternalDisplay: true)
        for kernelWantsSleep in [false, true] {
            let lid = Lid(isShut: true, kernelWantsSleep: kernelWantsSleep)
                .after(open, at: Self.start)
            #expect(lid.callsForSleep == kernelWantsSleep)
            #expect(lid.hidesDisplays == kernelWantsSleep)
            #expect(!lid.isDisplayMissing)
        }
    }
}
