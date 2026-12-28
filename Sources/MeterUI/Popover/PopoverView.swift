import MeterApp
import SwiftUI

/// The popover: a fixed header over a body that scrolls when it is taller than the cap.
///
/// The view builds ``PopoverModel`` on a coarse ``PopoverClock`` while on screen so minute-
/// resolution countdowns and pace marks stay current without rebuilding the whole tree every
/// second; the header's relative age label ticks on its own ``AgeClock``. While the panel is
/// hidden both clocks stop. It reports the header and content heights so the panel can size itself.
struct PopoverView: View {
    static let cornerRadius: CGFloat = 22
    /// Cadence for body countdowns and pace marks while visible.
    static let bodyClockInterval: TimeInterval = 15

    let model: AppModel
    let presentation: PopoverPresentation
    var actions = PopoverActions()

    @Environment(\.rendersStatically) private var rendersStatically

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: Self.cornerRadius, style: .continuous)
        Group {
            if presentation.isVisible {
                TimelineView(PopoverClock(interval: Self.bodyClockInterval, isPaused: false)) {
                    timeline in
                    let popover = model.popoverModel(at: timeline.date)
                    VStack(spacing: 0) {
                        PopoverHeader(popover: popover, model: model, actions: actions)
                            .onGeometryChange(for: CGFloat.self) { proxy in
                                proxy.size.height
                            } action: { height in
                                actions.headerHeightChanged(height)
                            }
                        scrollingBody(popover, awake: model.keepAwakeModel(at: timeline.date))
                    }
                }
            } else {
                // Hidden popovers avoid observing UsageStore and SettingsStore altogether, so
                // background refreshes and Settings edits never re-render offscreen views.
                Color.clear
            }
        }
        .frame(width: PanelLayout.width)
        .frame(maxHeight: .infinity, alignment: .top)
        .background(Palette.popover)
        .clipShape(shape)
        .overlay(shape.strokeBorder(Palette.popoverBorder, lineWidth: 2))
        .environment(\.popoverIsVisible, presentation.isVisible)
    }

    @ViewBuilder private func scrollingBody(
        _ popover: PopoverModel, awake: KeepAwakeModel
    ) -> some View {
        let content = PopoverBody(popover: popover, awake: awake, model: model, actions: actions)
            .onGeometryChange(for: CGFloat.self) { proxy in
                proxy.size.height
            } action: { height in
                actions.contentHeightChanged(height)
            }
        if rendersStatically {
            content
        } else {
            ScrollView(.vertical) { content }
                .scrollDisabled(!presentation.scrolls)
                .scrollIndicators(presentation.scrolls ? .automatic : .never)
        }
    }
}
