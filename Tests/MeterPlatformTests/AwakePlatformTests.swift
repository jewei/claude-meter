import AwakeDaemon
import Foundation
import IOKit.ps
import ServiceManagement
import Testing

@testable import MeterPlatform

@Suite struct AwakePlatformTests {
    private func source(
        _ type: String, _ charge: Int, of maximum: Int = 100, power: String = kIOPMBatteryPowerKey,
        isCharging: Bool = false
    ) -> [String: Any] {
        [
            kIOPSTypeKey: type, kIOPSCurrentCapacityKey: charge, kIOPSMaxCapacityKey: maximum,
            kIOPSPowerSourceStateKey: power, kIOPSIsChargingKey: isCharging,
        ]
    }

    @Test func readsTheChargeWhileNothingChargesTheBattery() {
        let mouse = source("Accessory Source", 7)
        func charge(_ sources: [String: Any]...) -> Int? { MacCondition.charge(of: sources) }
        #expect(charge(mouse, source(kIOPSInternalBatteryType, 42)) == 42)
        #expect(charge(source(kIOPSInternalBatteryType, 2_100, of: 5_000)) == 42)
        // A weak charger powers the Mac, but the battery drains.
        let onWeakCharger = source(kIOPSInternalBatteryType, 15, power: kIOPMACPowerKey)
        #expect(charge(onWeakCharger) == 15)
        let onCharger = source(
            kIOPSInternalBatteryType, 15, power: kIOPMACPowerKey, isCharging: true)
        #expect(charge(onCharger) == nil)
        #expect(charge(mouse) == nil)
        #expect(charge(source(kIOPSInternalBatteryType, 1, of: 0)) == nil)
    }

    @Test func readsTheRealMacWithoutRights() {
        let condition = MacCondition.current()
        #expect(condition.batteryCharge.map { (0...100).contains($0) } ?? true)
        #expect(condition.idleTime >= 0)
        #expect(!condition.isDarkWake)
        // Only a Mac with a battery runs on one.
        #expect(!condition.isOnBattery || condition.batteryCharge != nil)
        // A value in another unit would keep every Mac hot, or none.
        #expect(MacCondition.batteryTemperature().map { (1...80).contains($0) } ?? true)
    }

    /// Nobody can shut the lid here, but the stream must open and end without a leak.
    @Test(.timeLimit(.minutes(1))) func watchesTheLidUntilItIsCancelled() async {
        let watch = Task { for await _ in LidMonitor.changes() {} }
        try? await Task.sleep(for: .milliseconds(50))
        watch.cancel()
        await watch.value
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
