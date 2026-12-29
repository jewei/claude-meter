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

    /// Somebody turns the display off, or pulls its cable, and the charger stays.
    @Test func remembersADisplayThatWent() {
        let atTheDesk = Lid(isShut: true, hasExternalDisplay: true).after(Lid())
        let without = Lid(isShut: true)
        #expect(!atTheDesk.callsForSleep)
        var lid = without.after(atTheDesk)
        for _ in 1...2 {
            #expect(lid.callsForSleep && lid.hidesDisplays)
            lid = without.after(lid)
        }
        #expect(!atTheDesk.after(lid).callsForSleep)
        #expect(!Lid().after(lid).callsForSleep)
        #expect(!without.after(Lid().after(lid)).callsForSleep)
        // The lid was open when the display went, so the kernel answers when it shuts.
        #expect(!without.after(Lid(hasExternalDisplay: true)).callsForSleep)
    }
}
