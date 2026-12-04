import AppKit
import MeterDomain
import MeterPlatform
import SwiftUI
import Testing

@testable import MeterUI

@MainActor @Suite struct DesignSystemTests {
    @Test func bundledFacesRegister() {
        MeterFont.registerBundledFonts()
        #expect(
            MeterFont.availableFaces == [
                "Fredoka-SemiBold", "Fredoka-Bold", "Nunito-SemiBold",
                "Nunito-Bold", "Nunito-ExtraBold",
            ])
    }

    /// `.monospacedDigit()` keeps a number at one width only in a face whose digits are all
    /// as wide: every Nunito face, and the menu bar's system rounded font. Fredoka has
    /// neither, so its changing numbers take a fixed width (review R5-U-01,
    /// ``FixedNumberWidthTests``).
    @Test func onlyFacesWithEqualDigitsUseMonospacedDigits() throws {
        MeterFont.registerBundledFonts()
        func widths(_ font: NSFont) -> Set<CGFloat> {
            Set(
                "0123456789".map { digit in
                    NSAttributedString(string: String(digit), attributes: [.font: font]).size()
                        .width
                })
        }
        for weight in [MeterFont.BodyWeight.semibold, .bold, .extraBold] {
            let font = try #require(NSFont(name: weight.face, size: 11))
            #expect(widths(font).count == 1, "\(weight.face)")
        }
        let system = NSFont.monospacedDigitSystemFont(ofSize: 12, weight: .bold)
        let rounded = try #require(
            system.fontDescriptor.withDesign(.rounded).flatMap { NSFont(descriptor: $0, size: 12) })
        #expect(widths(rounded).count == 1)
        for weight in [MeterFont.DisplayWeight.semibold, .bold] {
            let font = try #require(NSFont(name: weight.face, size: 14))
            #expect(widths(font).count > 1, "\(weight.face) has tabular digits now")
        }
    }

    @Test func paletteAdaptsToTheAppearance() throws {
        let color = Palette.popoverBackground
        let light = try #require(NSAppearance(named: .aqua))
        let dark = try #require(NSAppearance(named: .darkAqua))
        var lightColor: NSColor?
        var darkColor: NSColor?
        light.performAsCurrentDrawingAppearance { lightColor = color.usingColorSpace(.sRGB) }
        dark.performAsCurrentDrawingAppearance { darkColor = color.usingColorSpace(.sRGB) }
        #expect(lightColor == NSColor(hex: 0xFBF9F2).usingColorSpace(.sRGB))
        #expect(darkColor == NSColor(hex: 0x201E18).usingColorSpace(.sRGB))
    }

    @Test func energyBarHidesItsHighlightOnTinyFills() {
        #expect(EnergyBar.fillWidth(fraction: 0.5, in: 200) == 100)
        #expect(EnergyBar.fillWidth(fraction: 1.4, in: 200) == 200)
        #expect(EnergyBar.fillWidth(fraction: -1, in: 200) == 0)
        #expect(EnergyBar.fillWidth(fraction: .nan, in: 200) == 0)
        #expect(!EnergyBar.showsHighlight(fillWidth: 6))
        #expect(EnergyBar.showsHighlight(fillWidth: 6.5))
    }

    /// The shortfall runs from under the end of the fill to a mark beyond it, and the mark
    /// is white only where it sits on the fill, clear of the rounded ends.
    @Test func energyBarShortfallAndMarkStyle() {
        #expect(EnergyBar.shortfallSpan(fraction: 0.5, mark: 0.8, in: 200) == 92...160)
        #expect(EnergyBar.shortfallSpan(fraction: 0.02, mark: 0.5, in: 200) == 0...100)
        #expect(EnergyBar.shortfallSpan(fraction: 0, mark: 0.5, in: 200) == 0...100)
        #expect(EnergyBar.shortfallSpan(fraction: 0.8, mark: 0.5, in: 200) == nil)
        #expect(EnergyBar.shortfallSpan(fraction: 0.5, mark: 0.5, in: 200) == nil)
        #expect(EnergyBar.shortfallSpan(fraction: 0.5, mark: nil, in: 200) == nil)
        func style(_ fraction: Double, _ mark: Double) -> PaceMark.Style {
            EnergyBar.markStyle(fraction: fraction, mark: mark, in: 200, height: 14)
        }
        #expect(style(0.8, 0.5) == .onFill)
        #expect(style(0.5, 0.8) == .onTrack)
        #expect(style(0.5, 0.5) == .onTrack)
        // Within 7 pt (half the height) of the end of the fill: partly on the track.
        #expect(style(0.5, 0.47) == .onTrack)
        #expect(style(0.5, 0.46) == .onFill)
        // At the rounded left end, a bar-high line would stick out of the capsule.
        #expect(style(0.5, 0.03) == .onTrack)
        #expect(style(0.5, 0.04) == .onFill)
    }

    @Test func thresholdSliderSnapsAndSteps() {
        let range = 50.0...90.0
        #expect(ThresholdSlider.snapped(72.4, in: range, step: 5) == 70)
        #expect(ThresholdSlider.snapped(73, in: range, step: 5) == 75)
        #expect(ThresholdSlider.snapped(120, in: range, step: 5) == 90)
        #expect(ThresholdSlider.stepped(90, up: true, in: range, step: 5) == 90)
        #expect(ThresholdSlider.stepped(80, up: false, in: range, step: 5) == 75)
        #expect(ThresholdSlider.stepped(.nan, up: true, in: range, step: 5) == 55)
        #expect(ThresholdSlider.fraction(for: 70, in: range) == 0.5)
        #expect(ThresholdSlider.fraction(for: 70, in: 70...70) == 0)
    }

    @Test func avatarColorIsStablePerAccount() {
        let index = AccountAvatar.paletteIndex(for: "claude-work")
        #expect(index == AccountAvatar.paletteIndex(for: "claude-work"))
        #expect(AccountAvatar.palette.indices.contains(index))
    }

    @Test func secondClockTicksOnWholeSecondsOnlyWhileRunning() {
        let start = Date(timeIntervalSinceReferenceDate: 100.4)
        let running = Array(
            SecondClock(isPaused: false).entries(from: start, mode: .normal).prefix(3))
        #expect(running.map(\.timeIntervalSinceReferenceDate) == [100.4, 101, 102])
        let paused = Array(
            SecondClock(isPaused: true).entries(from: start, mode: .normal).prefix(3))
        #expect(paused == [start])
    }

    @Test func popoverClockTicksOnAlignedIntervalsOnlyWhileRunning() {
        let start = Date(timeIntervalSinceReferenceDate: 100.4)
        let running = Array(
            PopoverClock(interval: 15, isPaused: false).entries(from: start, mode: .normal)
                .prefix(4))
        #expect(running.map(\.timeIntervalSinceReferenceDate) == [100.4, 105, 120, 135])
        let paused = Array(
            PopoverClock(interval: 15, isPaused: true).entries(from: start, mode: .normal)
                .prefix(3))
        #expect(paused == [start])
    }

    @Test func ageClockTicksOnlyWhenAgeTextChanges() {
        let observed = Date(timeIntervalSinceReferenceDate: 1_000)
        // Starts at "Just now" (1.25s old), jumps to 5s, then 6s, then 7s.
        let fresh = Array(
            AgeClock(since: observed).entries(
                from: observed.addingTimeInterval(1.25), mode: .normal
            )
            .prefix(4))
        #expect(
            fresh.map { $0.timeIntervalSince(observed) } == [1.25, 5, 6, 7])
        // Once past a minute, ticks only on whole-minute boundaries.
        let minutes = Array(
            AgeClock(since: observed).entries(
                from: observed.addingTimeInterval(125.5), mode: .normal
            ).prefix(3))
        #expect(minutes.map { $0.timeIntervalSince(observed) } == [125.5, 180, 240])
        // Without a timestamp, never ticks again.
        let empty = Array(AgeClock(since: nil).entries(from: observed, mode: .normal).prefix(3))
        #expect(empty == [observed])
    }

    /// "Cannot start this copy" is a warning, not a wait (review UI-51).
    @Test func loginItemNotesHaveTheirOwnSymbol() {
        #expect(LoginItem.Status.requiresApproval.noteSymbol == "hourglass")
        #expect(LoginItem.Status.unavailable.noteSymbol == "exclamationmark.triangle.fill")
        #expect(LoginItem.Status.enabled.noteSymbol == nil)
    }

    @Test func statusMessagesRenderInlineCode() {
        let message = StatusScreenView.message("Run `codex login` first.")
        #expect(String(message.characters) == "Run codex login first.")
        #expect(message.runs.contains { $0.inlinePresentationIntent?.contains(.code) == true })
    }

    @Test func everyProviderHasABundledMark() {
        for provider in ProviderID.allCases {
            #expect(ProviderMark.image(for: provider) != nil, "\(provider.rawValue)")
        }
    }
}
