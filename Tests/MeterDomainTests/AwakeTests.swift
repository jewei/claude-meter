import Foundation
import MeterDomain
import MeterTestSupport
import Testing

@Suite struct AwakeRuleTests {
    /// Ends in one hour, on power, without agents, unless a test says otherwise.
    private func decide(
        end: Date? = .reference(.hours(1)), lastAgentWork: Date? = nil, isOnBattery: Bool = false,
        battery: Int? = nil, isHot: Bool = false, now: Date = .reference()
    ) -> AwakeRule.Decision {
        AwakeRule.decide(
            end: end, lastAgentWork: lastAgentWork, isOnBattery: isOnBattery,
            batteryCharge: battery, isHot: isHot, now: now)
    }

    @Test func staysAwakeUntilTheEnd() {
        #expect(decide() == .stayAwake)
        #expect(decide(now: .reference(3_599)) == .stayAwake)
        #expect(decide(now: .reference(3_600)) == .over)
        #expect(decide(end: nil, now: .reference(.days(30))) == .stayAwake)
    }

    @Test func agentsThatFinishedEndItSooner() {
        #expect(decide(lastAgentWork: .reference(-599)) == .stayAwake)
        #expect(decide(lastAgentWork: .reference(-600)) == .maySleep(.agentsFinished))
        #expect(decide(end: nil, lastAgentWork: .reference(-600)) == .maySleep(.agentsFinished))
        // Whichever comes first: agents that still work do not move the end.
        #expect(decide(lastAgentWork: .reference(3_600), now: .reference(3_600)) == .over)
    }

    /// An unplugged Mac sleeps as usual, whatever the user asked for.
    @Test func staysAwakeOnlyWhilePluggedIn() {
        #expect(decide(isOnBattery: true, battery: 100) == .maySleep(.unplugged))
        #expect(
            decide(end: nil, lastAgentWork: .reference(), isOnBattery: true, battery: 100)
                == .maySleep(.unplugged))
        #expect(decide(isOnBattery: true, battery: 5, isHot: true) == .maySleep(.unplugged))
        #expect(decide(isOnBattery: true, now: .reference(3_600)) == .over)
    }

    @Test func aLowBatteryAndHeatComeBeforeTheUser() {
        #expect(decide(battery: 21) == .stayAwake)
        #expect(decide(battery: 20) == .maySleep(.lowBattery))
        #expect(decide(isHot: true) == .maySleep(.heat))
        #expect(decide(end: nil, lastAgentWork: .reference(), battery: 5) == .maySleep(.lowBattery))
        #expect(decide(battery: 5, isHot: true, now: .reference(3_600)) == .over)
    }
}

@Suite struct AwakeTimeTests {
    /// `hour` and `minute` on 4 October 2026 in `calendar`.
    private func time(_ hour: Int, _ minute: Int, _ calendar: Calendar) throws -> Date {
        try #require(
            calendar.date(
                from: DateComponents(year: 2026, month: 10, day: 4, hour: hour, minute: minute)))
    }

    @Test(arguments: ["UTC", "Asia/Kuala_Lumpur", "Asia/Kathmandu"])
    func offersTheNextFullHours(zone: String) throws {
        let calendar = Calendar.fixed(zone)
        let hours = AwakeTime.fullHours(
            after: try time(22, 47, calendar), count: 3, calendar: calendar)
        let expected = try [time(23, 0, calendar), time(24, 0, calendar), time(25, 0, calendar)]
        #expect(hours == expected)
        // At 11 PM, 11 PM is over.
        let next = AwakeTime.fullHours(
            after: try time(23, 0, calendar), count: 1, calendar: calendar)
        #expect(next == [try time(24, 0, calendar)])
    }

    @Test(arguments: ["UTC", "Asia/Kathmandu"]) func movesByHalfHours(zone: String) throws {
        let calendar = Calendar.fixed(zone)
        let now = try time(14, 47, calendar)
        func later(_ end: Date) -> Date? {
            AwakeTime.later(than: end, now: now, calendar: calendar)
        }
        func earlier(_ end: Date) -> Date? {
            AwakeTime.earlier(than: end, now: now, calendar: calendar)
        }
        #expect(later(try time(16, 47, calendar)) == (try time(17, 0, calendar)))
        #expect(later(try time(17, 0, calendar)) == (try time(17, 30, calendar)))
        #expect(earlier(try time(16, 47, calendar)) == (try time(16, 30, calendar)))
        #expect(earlier(try time(16, 30, calendar)) == (try time(16, 0, calendar)))
    }

    @Test func staysBetweenNowAndADay() throws {
        let calendar = Calendar.fixed()
        let now = try time(14, 47, calendar)
        #expect(
            AwakeTime.earlier(than: try time(15, 0, calendar), now: now, calendar: calendar) == nil)
        #expect(
            AwakeTime.later(
                than: now.addingTimeInterval(.hours(23.9)), now: now, calendar: calendar)
                == nil)
        let almost = now.addingTimeInterval(.hours(23.5))
        #expect(AwakeTime.later(than: almost, now: now, calendar: calendar) != nil)
    }
}
