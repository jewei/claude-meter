import Foundation
import MeterDomain
import MeterTestSupport
import SwiftUI
import Testing

@testable import MeterApp
@testable import MeterUI

/// Renders the "Keep awake" card in each state.
@MainActor @Suite struct KeepAwakeRenderTests {
    private func render(
        _ name: String, status: KeepAwake.Status, agents: Int? = nil,
        request change: (inout KeepAwakeSettings) -> Void
    ) {
        var request = KeepAwakeSettings()
        change(&request)
        let awake = KeepAwakeModel(
            request: request, status: status, workingAgents: agents, canWatchAgents: true,
            now: .reference(), calendar: .fixed(), locale: Locale(identifier: "en_US"))
        Snapshot.render("keep-awake-\(name)", padding: 15) {
            KeepAwakeCard(awake: awake, model: .preview()).frame(width: 330)
        }
    }

    @Test func off() {
        render("off", status: .off) { _ in }
        render("failed", status: .failed("macOS did not change its sleep setting.")) { _ in }
    }

    @Test func on() {
        render("starting", status: .starting) { request in
            request.isOn = true
            request.end = .reference(.hours(5))
        }
        render("timer", status: .awake) { request in
            request.isOn = true
            request.end = .reference(.hours(5))
        }
        render("timer-agents", status: .awake, agents: 2) { request in
            request.isOn = true
            request.end = .reference(.minutes(134))
            request.sleepsWithAgents = true
        }
        render("agents", status: .awake, agents: 1) { $0.isOn = true }
    }

    @Test func needsTheUser() {
        render("approval", status: .needsApproval) { request in
            request.isOn = true
            request.end = .reference(.hours(2))
        }
        render("resting", status: .resting(.agentsFinished)) { request in
            request.isOn = true
            request.end = .reference(.hours(2))
            request.sleepsWithAgents = true
        }
        render("unplugged", status: .resting(.unplugged)) { request in
            request.isOn = true
            request.end = .reference(.hours(2))
        }
        render("weak-charger", status: .resting(.lowBattery)) { $0.isOn = true }
        render("hot", status: .resting(.heat)) { $0.isOn = true }
    }
}
