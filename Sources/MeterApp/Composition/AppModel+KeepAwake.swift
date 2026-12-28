import Foundation
import MeterDomain
import MeterPlatform

extension AppModel {
    public func keepAwakeModel(at now: Date) -> KeepAwakeModel {
        KeepAwakeModel(
            request: settings.settings.keepAwake, status: keepAwake.status,
            workingAgents: keepAwake.workingAgents,
            canWatchAgents: settings.settings.isInUse(.claude), now: now, calendar: .current,
            locale: .current)
    }

    /// Keeps the Mac awake until `end`, or while agents work when it is nil.
    public func stayAwake(until end: Date?) {
        settings.update {
            $0.keepAwake.end = end
            $0.keepAwake.isOn = true
        }
    }

    public func stopStayingAwake() {
        settings.update { $0.keepAwake.isOn = false }
    }

    public func setSleepsWithAgents(_ sleeps: Bool) {
        settings.update { $0.keepAwake.sleepsWithAgents = sleeps }
    }

    /// Opens System Settings where the user allows the daemon.
    public func openAwakeApproval() {
        AwakeDaemonClient.openSystemSettings()
    }
}
