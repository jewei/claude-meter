import Foundation
import MeterDomain
import MeterTestSupport
import Testing

@testable import MeterApp

@Suite struct KeepAwakeModelTests {
    /// At noon in UTC, in the United States format.
    private func model(
        _ status: KeepAwake.Status = .off, agents: Int? = nil, canWatchAgents: Bool = true,
        locale: String = "en_US", request change: (inout KeepAwakeSettings) -> Void = { _ in }
    ) -> KeepAwakeModel {
        var request = KeepAwakeSettings()
        change(&request)
        return KeepAwakeModel(
            request: request, status: status, workingAgents: agents,
            canWatchAgents: canWatchAgents, now: .reference(), calendar: .fixed(),
            locale: Locale(identifier: locale))
    }

    /// Times have a narrow no-break space before AM and PM.
    private func plain(_ text: String) -> String {
        text.replacing("\u{202F}", with: " ").replacing("\u{00A0}", with: " ")
    }

    @Test func offOffersDurationsAndTimes() {
        let model = model()
        #expect(model.phase == .off)
        #expect(model.title == "Keep awake")
        #expect(model.detail == nil && model.message == nil)
        #expect(model.durations.map(\.title) == ["30m", "1h", "2h", "4h"])
        #expect(
            model.durations.map(\.end)
                == [0.5, 1, 2, 4].map { Date.reference(.hours($0)) })
        #expect(model.times.count == 12)
        #expect(model.times.first.map { plain($0.title) } == "1:00 PM")
        #expect(model.times.last.map { plain($0.title) } == "12:00 AM")
        #expect(model.times.last?.end == .reference(.hours(12)))
        #expect(model.whileAgentsWork != nil)
        #expect(model.earlierEnd == nil && model.laterEnd == nil)
        #expect(model.sleepsWithAgents == false)
    }

    @Test func timesFollowTheClockOfTheUser() {
        let model = model(.awake, locale: "de_DE") {
            $0.isOn = true
            $0.end = .reference(.hours(5))
        }
        #expect(model.title == "Awake until 17:00")
        #expect(model.times.first?.title == "13:00")
    }

    @Test func onShowsTheEndAndTheTimeLeft() {
        let model = model(.awake, agents: 2) {
            $0.isOn = true
            $0.end = .reference(.minutes(134))
            $0.sleepsWithAgents = true
        }
        #expect(model.phase == .awake)
        #expect(plain(model.title) == "Awake until 2:14 PM")
        #expect(model.detail.map(plain) == "2h 14m left · 2 agents working")
        #expect(model.earlierEnd == .reference(.hours(2)))
        #expect(model.laterEnd == .reference(.hours(2.5)))
        #expect(model.sleepsWithAgents == true)
    }

    @Test(arguments: [(0, "no agent working"), (1, "1 agent working"), (3, "3 agents working")])
    func whileAgentsWorkCountsThem(count: Int, text: String) {
        let model = model(.awake, agents: count) { $0.isOn = true }
        #expect(model.title == "Awake while agents work")
        #expect(model.detail == text)
        // Without an end time there is nothing to move, and the checkbox would change nothing.
        #expect(model.earlierEnd == nil && model.laterEnd == nil)
        #expect(model.sleepsWithAgents == nil)
    }

    @Test func saysWhyTheMacMaySleep() {
        for (reason, text) in [
            (.unplugged, "Plug in your Mac to keep it awake."),
            (.agentsFinished, "No agent has worked for 10 minutes."),
            (.lowBattery, "Your charger is too weak: the battery is at 20% or less."),
            (.heat, "It is too hot to stay awake."),
        ] as [(AwakeRule.Reason, String)] {
            let model = model(.resting(reason)) {
                $0.isOn = true
                $0.end = .reference(.hours(2))
            }
            #expect(model.phase == .resting)
            #expect(model.title == "Your Mac may sleep")
            #expect(model.detail == "2h left")
            #expect(model.message == text)
        }
    }

    /// Someone who shuts the lid must not believe a promise that is not kept yet.
    @Test func doesNotSayAwakeBeforeItIs() {
        let model = model(.starting) {
            $0.isOn = true
            $0.end = .reference(.hours(2))
        }
        #expect(model.phase == .starting)
        #expect(plain(model.title) == "Awake until 2:00 PM")
        #expect(model.detail == "Starting…")
    }

    @Test func asksForApproval() {
        let model = model(.needsApproval) { $0.isOn = true }
        #expect(model.phase == .needsApproval)
        #expect(model.message?.contains("System Settings > Login Items") == true)
    }

    @Test func aFailureStaysUntilTheNextRequest() {
        #expect(model(.failed("It broke.")).message == "It broke.")
        #expect(model(.failed("It broke.")).phase == .off)
        #expect(model(.failed("It broke.")) { $0.isOn = true }.message == nil)
    }

    /// Without Claude there is no agent to see.
    @Test func hidesTheAgentsItCannotSee() {
        let model = model(canWatchAgents: false)
        #expect(model.whileAgentsWork == nil)
        #expect(model.sleepsWithAgents == nil)
    }
}
