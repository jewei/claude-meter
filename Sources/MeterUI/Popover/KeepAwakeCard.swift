import MeterApp
import SwiftUI

/// "Keep awake": one click on a time starts it. While it is on, the card shows the end time
/// and the time left, moves the end by half an hour, and stops it.
struct KeepAwakeCard: View {
    let awake: KeepAwakeModel
    let model: AppModel

    var body: some View {
        VStack(alignment: .leading, spacing: 9) {
            HStack(spacing: 5) {
                heading
                Spacer(minLength: 0)
                switch awake.phase {
                case .off: startControls
                case .needsApproval: stopButton("Cancel")
                case .starting, .awake, .resting:
                    moveControls
                    stopButton("Stop")
                }
            }
            if let message = awake.message {
                Text(message)
                    .font(MeterFont.body(12, .bold))
                    .foregroundStyle(Palette.energyLowInk)
                    .fixedSize(horizontal: false, vertical: true)
            }
            if awake.phase == .needsApproval {
                Button {
                    model.openAwakeApproval()
                } label: {
                    Text("Open System Settings").frame(maxWidth: .infinity, minHeight: 28)
                }
                .buttonStyle(KeepAwakeButtonStyle())
            } else if let sleeps = awake.sleepsWithAgents {
                CheckRow(title: "Sleep sooner if agents finish", isOn: sleeps) {
                    model.setSleepsWithAgents(!sleeps)
                }
                .help("Your Mac may sleep before the end time, 10 minutes after the last agent.")
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 10)
        .chunkyCard(radius: 14)
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Keep awake")
    }

    private var heading: some View {
        let isAwake = awake.phase == .awake
        return HStack(spacing: 8) {
            Image(systemName: isAwake ? "cup.and.saucer.fill" : "cup.and.saucer")
                .font(.system(size: 13, weight: .bold))
                .foregroundStyle(isAwake ? Palette.energyFullInk : Palette.inkMuted)
                .frame(width: 18)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 1) {
                Text(awake.title)
                    .font(MeterFont.display(13, .semibold))
                    .foregroundStyle(Palette.ink)
                if let detail = awake.detail {
                    Text(detail)
                        .font(MeterFont.body(11, .semibold))
                        .monospacedDigit()
                        .foregroundStyle(Palette.inkMuted)
                }
            }
            .lineLimit(1)
        }
        .accessibilityElement(children: .combine)
        .help("Keeps your Mac awake, also with the lid shut. It lets go at 20% battery.")
    }

    @ViewBuilder private var startControls: some View {
        ForEach(awake.durations) { choice in
            Button {
                model.stayAwake(until: choice.end)
            } label: {
                Text(choice.title).padding(.horizontal, 6).frame(minHeight: 26)
            }
            .buttonStyle(KeepAwakeButtonStyle())
            .accessibilityLabel("Keep awake for \(choice.label)")
        }
        Menu {
            ForEach(awake.times) { choice in
                Button(choice.title) { model.stayAwake(until: choice.end) }
            }
            if let agents = awake.whileAgentsWork {
                Divider()
                Button(agents.title) { model.stayAwake(until: nil) }
            }
        } label: {
            HStack(spacing: 3) {
                Text("Until")
                Image(systemName: "chevron.down").font(.system(size: 8, weight: .bold))
            }
            .padding(.horizontal, 6)
            .frame(minHeight: 26)
        }
        .menuStyle(.button)
        .menuIndicator(.hidden)
        .buttonStyle(KeepAwakeButtonStyle())
        .fixedSize()
        .accessibilityLabel("Keep awake until a time")
    }

    /// None while there is no end time to move.
    @ViewBuilder private var moveControls: some View {
        if awake.earlierEnd != nil || awake.laterEnd != nil {
            moveButton("minus", "End earlier", to: awake.earlierEnd)
            moveButton("plus", "End later", to: awake.laterEnd)
        }
    }

    private func stopButton(_ title: String) -> some View {
        Button {
            model.stopStayingAwake()
        } label: {
            Text(title).padding(.horizontal, 10).frame(minHeight: 26)
        }
        .buttonStyle(KeepAwakeButtonStyle())
        .accessibilityLabel("\(title) keeping the Mac awake")
    }

    private func moveButton(_ symbol: String, _ label: String, to end: Date?) -> some View {
        Button {
            // Without an end, the request would mean "while agents work".
            if let end { model.stayAwake(until: end) }
        } label: {
            Image(systemName: symbol)
                .font(.system(size: 10, weight: .heavy))
                .frame(width: 26, height: 26)
        }
        .buttonStyle(KeepAwakeButtonStyle())
        .disabled(end == nil)
        .accessibilityLabel(label)
        .help(label)
    }
}

/// The small buttons on the card: a flat neutral fill, so they stand out from the card.
private struct KeepAwakeButtonStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        QuietButtonStyle(radius: 8, surface: .fill(Palette.track))
            .makeBody(configuration: configuration)
            .font(MeterFont.body(12, .extraBold))
            .foregroundStyle(Palette.ink)
    }
}

/// A checkbox with its title. Drawn by hand, because the native one does not follow the fonts
/// and colors of the popover.
private struct CheckRow: View {
    let title: String
    let isOn: Bool
    let toggle: () -> Void

    var body: some View {
        Button(action: toggle) {
            HStack(spacing: 8) {
                Image(systemName: isOn ? "checkmark.square.fill" : "square")
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(isOn ? Palette.energyFullInk : Palette.inkMuted)
                    .frame(width: 18)
                Text(title)
                    .font(MeterFont.body(12, .bold))
                    .foregroundStyle(Palette.inkMuted)
                Spacer(minLength: 0)
            }
            .frame(minHeight: 20)
        }
        .buttonStyle(QuietButtonStyle(radius: 6))
        .accessibilityAddTraits(.isToggle)
        .accessibilityValue(isOn ? "On" : "Off")
    }
}
