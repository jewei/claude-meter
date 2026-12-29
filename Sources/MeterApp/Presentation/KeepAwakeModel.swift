import Foundation
import MeterDomain

/// What the "Keep awake" card shows, and what its buttons do.
public struct KeepAwakeModel: Equatable, Sendable {
    /// A button or menu item that starts it.
    public struct Choice: Equatable, Sendable, Identifiable {
        public let title: String
        /// The spoken title, when the short one does not read well.
        public let label: String
        /// Nil: while agents work.
        public let end: Date?

        public var id: String { title }
    }

    public enum Phase: Equatable, Sendable {
        case off
        /// The user must allow the daemon in System Settings.
        case needsApproval
        /// It is on, but not in force yet.
        case starting
        case awake
        /// It is on, but the Mac may sleep now.
        case resting
    }

    public let phase: Phase
    /// `Keep awake`, or `Awake until 5:00 PM`.
    public let title: String
    /// `2h left · 1 agent working`.
    public let detail: String?
    /// What went wrong, what the user must do, or why the Mac may sleep.
    public let message: String?

    /// The short durations, such as `1h`.
    public let durations: [Choice]
    /// The next full hours.
    public let times: [Choice]
    /// `While agents work`, or nil when the app cannot see any agent.
    public let whileAgentsWork: Choice?

    /// Half an hour less or more. Nil when it cannot move that way.
    public let earlierEnd: Date?
    public let laterEnd: Date?

    /// Whether the Mac may sleep before the end time when the agents have finished. Nil when
    /// the choice makes no difference.
    public let sleepsWithAgents: Bool?

    public init(
        request: KeepAwakeSettings, status: KeepAwake.Status, workingAgents: Int?,
        canWatchAgents: Bool, now: Date, calendar: Calendar, locale: Locale
    ) {
        func time(_ date: Date) -> String {
            var style = Date.FormatStyle(
                date: .omitted, time: .shortened, locale: locale, calendar: calendar)
            style.timeZone = calendar.timeZone
            return date.formatted(style)
        }

        switch status {
        case _ where !request.isOn:
            phase = .off
            title = "Keep awake"
            detail = nil
            message = if case .failed(let text) = status { text } else { nil }
        case .needsApproval:
            phase = .needsApproval
            title = "One last step"
            detail = nil
            message =
                "macOS asks for your OK once. Turn on Claude Meter in "
                + "System Settings > Login Items."
        case .resting(let reason):
            phase = .resting
            title = "Your Mac may sleep"
            detail = Self.left(request, now: now)
            message = Self.text(reason)
        case .off, .starting, .failed:
            phase = .starting
            title = Self.title(request, time)
            detail = "Starting…"
            message = nil
        case .awake:
            phase = .awake
            title = Self.title(request, time)
            let parts = [
                Self.left(request, now: now), workingAgents.map(Self.text(workingAgents:)),
            ]
            let text = parts.compactMap(\.self).joined(separator: " · ")
            detail = text.isEmpty ? nil : text
            message = nil
        }

        durations = [
            (0.5, "30m", "30 minutes"), (1, "1h", "1 hour"), (2, "2h", "2 hours"),
            (4, "4h", "4 hours"),
        ].map { hours, title, label in
            Choice(title: title, label: label, end: now.addingTimeInterval(hours * 3_600))
        }
        times = AwakeTime.fullHours(after: now, count: 12, calendar: calendar).map {
            Choice(title: time($0), label: "Until \(time($0))", end: $0)
        }
        whileAgentsWork =
            canWatchAgents
            ? Choice(title: "While agents work", label: "While agents work", end: nil) : nil

        let end = request.isOn ? request.end : nil
        earlierEnd = end.flatMap { AwakeTime.earlier(than: $0, now: now, calendar: calendar) }
        laterEnd = end.flatMap { AwakeTime.later(than: $0, now: now, calendar: calendar) }
        sleepsWithAgents =
            canWatchAgents && !(request.isOn && request.end == nil)
            ? request.sleepsWithAgents : nil
    }

    private static func title(_ request: KeepAwakeSettings, _ time: (Date) -> String) -> String {
        request.end.map { "Awake until \(time($0))" } ?? "Awake while agents work"
    }

    private static func left(_ request: KeepAwakeSettings, now: Date) -> String? {
        request.end.flatMap { Countdown.text(until: $0, now: now) }.map { "\($0) left" }
    }

    private static func text(workingAgents count: Int) -> String {
        switch count {
        case 0: "no agent working"
        case 1: "1 agent working"
        default: "\(count) agents working"
        }
    }

    private static func text(_ reason: AwakeRule.Reason) -> String {
        switch reason {
        case .unplugged: "Plug in your Mac to keep it awake."
        case .agentsFinished:
            "No agent has worked for \(Int(AwakeRule.agentGrace / 60)) minutes."
        case .lowBattery:
            "Your charger is too weak: the battery is at \(AwakeRule.lowBattery)% or less."
        case .heat: "It is too hot to stay awake."
        }
    }
}
