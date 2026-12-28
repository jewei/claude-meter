import AwakeDaemon
import Foundation
import IOKit.ps
import ServiceManagement
import Testing

@testable import MeterPlatform

@Suite struct AwakePlatformTests {
    private func source(_ type: String, _ charge: Int, of maximum: Int = 100) -> [String: Any] {
        [kIOPSTypeKey: type, kIOPSCurrentCapacityKey: charge, kIOPSMaxCapacityKey: maximum]
    }

    @Test func readsTheChargeOnlyWhileTheMacRunsOnItsBattery() {
        let battery = source(kIOPSInternalBatteryType, 42)
        let mouse = source("Accessory Source", 7)
        func charge(_ power: String?, _ sources: [[String: Any]]) -> Int? {
            MacCondition.charge(powerType: power, sources: sources)
        }
        #expect(charge(kIOPMBatteryPowerKey, [mouse, battery]) == 42)
        #expect(
            charge(kIOPMBatteryPowerKey, [source(kIOPSInternalBatteryType, 2_100, of: 5_000)]) == 42
        )
        #expect(charge(kIOPMACPowerKey, [battery]) == nil)
        #expect(charge(nil, [battery]) == nil)
        #expect(charge(kIOPMBatteryPowerKey, [mouse]) == nil)
        #expect(charge(kIOPMBatteryPowerKey, [source(kIOPSInternalBatteryType, 1, of: 0)]) == nil)
    }

    @Test func readsTheRealMacWithoutRights() {
        let condition = MacCondition.current()
        #expect(condition.batteryCharge.map { (0...100).contains($0) } ?? true)
    }

    @Test func onlyAnApprovedDaemonCounts() {
        #expect(AwakeDaemonClient.approval(of: .enabled) == .approved)
        #expect(AwakeDaemonClient.approval(of: .notRegistered) == .notRegistered)
        #expect(AwakeDaemonClient.approval(of: .requiresApproval) == .waiting)
        // The answer for a daemon that was never registered.
        #expect(AwakeDaemonClient.approval(of: .notFound) == .notRegistered)
    }

    /// A test process has no daemon. The request ends with an error, not with a wait.
    @Test(.timeLimit(.minutes(1))) func aMissingDaemonIsAnError() async {
        let client = AwakeDaemonClient(name: "com.jewei.claudemeter.no-such-daemon")
        await #expect(throws: (any Error).self) { try await client.stayAwake(for: 1) }
        await #expect(throws: (any Error).self) { try await client.letSleep() }
    }
}
