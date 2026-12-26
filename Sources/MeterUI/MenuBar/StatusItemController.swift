import AppKit
import MeterApp
import MeterPlatform
import Observation
import SwiftUI

/// Owns the `NSStatusItem`. Its button shows ``MenuBarLabel`` as a template image with the
/// colored badge on top (``MenuBarImage``), and speaks the model's summary.
///
/// The label renders again when the model's inputs change and on a 30-second clock, so a
/// reset or an old reading shows without a refresh. A render that would show the same thing
/// does not touch the button. While the loading arrow turns, a frame clock
/// draws the image again. The clocks stop while the display sleeps.
@MainActor final class StatusItemController {
    /// The clock that keeps countdown-driven state (resets, staleness) current.
    static let clockInterval: TimeInterval = 30
    /// How late the clock may fire, so the system can group its wake-ups.
    static let clockTolerance: TimeInterval = 5
    /// Space between the label and the edges of the status button.
    static let horizontalPadding: CGFloat = 5

    /// Called on every click of the status button.
    var onClick: (() -> Void)?

    private let model: AppModel
    private let statusItem: NSStatusItem
    private let badgeView = BadgeImageView()
    private let displaySleep = DisplaySleepMonitor()
    private var clock: Timer?
    /// Draws the turning loading arrow. Nil while the label is still.
    private var frameClock: Timer?
    private let screenObserver = ScreenObserverCleanup()
    /// What the button shows now.
    private var shown: MenuBarModel?
    /// Screen scales and bar height used by the last draw, to ignore unrelated display events.
    private var drawnGeometry: (scales: Set<CGFloat>, height: CGFloat)?

    init(model: AppModel) {
        self.model = model
        statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        statusItem.autosaveName = "ClaudeMeter"
        if let button = statusItem.button {
            button.imagePosition = .imageOnly
            button.imageScaling = .scaleNone
            // The badge fills the button and centers its image, as the button centers the
            // ink, so the two line up at every menu-bar height.
            badgeView.frame = button.bounds
            badgeView.autoresizingMask = [.width, .height]
            button.addSubview(badgeView)
            button.target = self
            button.action = #selector(buttonClicked)
            button.sendAction(on: [.leftMouseDown, .rightMouseDown])
        }
        observe()
        startClock()
        displaySleep.onSleep = { [weak self] in
            self?.stopClock()
            self?.stopFrames()
        }
        displaySleep.onWake = { [weak self] in
            self?.render()
            self?.updateFrames()
            self?.startClock()
        }
        // A display with another scale needs the image drawn for that scale.
        screenObserver.token = NotificationCenter.default.addObserver(
            forName: NSApplication.didChangeScreenParametersNotification, object: nil,
            queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated { self?.screenParametersChanged() }
        }
    }

    /// The status button, for positioning the popover under it.
    var button: NSStatusBarButton? { statusItem.button }

    /// Shows the button as pressed while the popover is open.
    func setHighlighted(_ highlighted: Bool) {
        statusItem.button?.highlight(highlighted)
    }

    /// Builds the model for now and puts it on the button when it changed. Does not register a
    /// new observation closure, so the 30-second clock never piles up duplicate observers.
    func render() {
        let menuBar = model.menuBarModel(at: Date())
        guard menuBar != shown else { return }
        if menuBar.accessibilityLabel != shown?.accessibilityLabel {
            statusItem.button?.setAccessibilityLabel(menuBar.accessibilityLabel)
        }
        // Refreshing toggles only `accessibilityLabel` while pixels stay identical; skip bitmap
        // rasterization unless visual fields changed.
        let visualsChanged =
            shown == nil || menuBar.icon != shown?.icon || menuBar.text != shown?.text
            || menuBar.runningAgents != shown?.runningAgents
            || menuBar.isDimmed != shown?.isDimmed
        shown = menuBar
        if visualsChanged {
            draw()
            updateFrames()
        }
    }

    /// Tracks the properties read by ``render()`` and re-arms once per change.
    private func observe() {
        withObservationTracking {
            render()
        } onChange: { [weak self] in
            // Called before the change lands; re-arm on the next turn of the main loop.
            Task { @MainActor [weak self] in
                self?.observe()
            }
        }
    }

    /// Puts the shown label on the button: the ink as its image, the red "0" pill on top.
    private func draw() {
        guard let shown, let button = statusItem.button else { return }
        let label = MenuBarLabel(model: shown)
        let scales = Self.currentScales()
        let height = NSStatusBar.system.thickness
        guard
            let image = MenuBarImage.make(
                label, padding: Self.horizontalPadding, height: height, scales: scales)
        else { return }
        drawnGeometry = (scales, height)
        button.image = image.ink
        badgeView.image = image.badge
        if statusItem.length != image.ink.size.width { statusItem.length = image.ink.size.width }
    }

    private func screenParametersChanged() {
        let scales = Self.currentScales()
        let height = NSStatusBar.system.thickness
        if let drawnGeometry, drawnGeometry.scales == scales, drawnGeometry.height == height {
            return
        }
        draw()
    }

    private static func currentScales() -> Set<CGFloat> {
        var scales: Set<CGFloat> = [2]
        for screen in NSScreen.screens { scales.insert(screen.backingScaleFactor) }
        return scales
    }

    /// Runs the frame clock while the loading arrow turns, unless Reduce Motion is on.
    private func updateFrames() {
        guard shown?.icon == .loading,
            !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
        else { return stopFrames() }
        guard frameClock == nil else { return }
        let frameClock = Timer(timeInterval: Motion.spinFrameInterval, repeats: true) {
            [weak self] _ in
            MainActor.assumeIsolated { self?.draw() }
        }
        RunLoop.main.add(frameClock, forMode: .common)
        self.frameClock = frameClock
    }

    private func stopFrames() {
        frameClock?.invalidate()
        frameClock = nil
    }

    private func startClock() {
        clock?.invalidate()
        let clock = Timer(timeInterval: Self.clockInterval, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.render() }
        }
        clock.tolerance = Self.clockTolerance
        // Common modes: the label stays current while a menu is open.
        RunLoop.main.add(clock, forMode: .common)
        self.clock = clock
    }

    private func stopClock() {
        clock?.invalidate()
        clock = nil
    }

    @objc private func buttonClicked() {
        onClick?()
    }
}

/// Shows the colored badge over the status button. It lets clicks through and stays out of
/// the accessibility tree, so the button is the one element that VoiceOver sees.
private final class BadgeImageView: NSImageView {
    override init(frame: NSRect) {
        super.init(frame: frame)
        imageScaling = .scaleNone
        imageAlignment = .alignCenter
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("Not used from a nib")
    }

    override func hitTest(_ point: NSPoint) -> NSView? { nil }
    override func isAccessibilityElement() -> Bool { false }
}

/// Removes the screen-parameter observer when the status item controller goes away.
private final class ScreenObserverCleanup {
    var token: (any NSObjectProtocol)?

    deinit {
        if let token { NotificationCenter.default.removeObserver(token) }
    }
}
