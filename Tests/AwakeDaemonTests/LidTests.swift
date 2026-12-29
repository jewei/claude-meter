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
}
