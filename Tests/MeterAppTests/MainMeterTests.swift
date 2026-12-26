import Foundation
import MeterDomain
import MeterTestSupport
import Testing

@testable import MeterApp

@Suite struct MainMeterTests {
    private func meter(
        _ accounts: [AccountUsage], pin: AccountID? = nil, enabled: Set<ProviderID> = [.claude],
        reading: ((ProviderUsage) -> Reading<ProviderUsage>)? = nil, now: Date = .reference()
    ) -> MainMeter {
        let usage = ProviderUsage(provider: .claude, accounts: accounts)
        let settings = Fixture.settings(enabled: enabled) {
            $0.menuBar.pinnedAccounts[.claude] = pin
        }
        let context = Fixture.context(
            settings, readings: [.claude: reading?(usage) ?? Fixture.current(usage)], now: now)
        return MainMeter(context)
    }

    @Test func selectsTheAccountNearestItsLimit() {
        let meter = meter([
            Fixture.account("home", session: 20), Fixture.account("work", session: 80),
        ])
        #expect(meter.selected?.id == "work")
        #expect(meter.severity == .warning)
        #expect(meter.cardID == .account(.claude, "work"))
    }

    @Test func exactPinWinsAndLimitsSeverity() {
        let meter = meter(
            [Fixture.account("home", session: 20), Fixture.account("work", session: 99)],
            pin: "home")
        #expect(meter.selected?.id == "home")
        #expect(meter.severity == .normal)
    }

    @Test func missingPinIsUnavailableWithoutFallback() {
        let meter = meter([Fixture.account("home")], pin: "gone")
        #expect(meter.selected == nil)
        #expect(meter.severity == .unknown)
        #expect(meter.issue?.message == "The selected Claude account is no longer configured.")
    }

    /// A stored pin on a config dir whose tracking is off: the provider gives it no slot, but
    /// nothing failed. The meter asks the user to turn it on, with no warning bolt, also when
    /// the restored reading lacks it, and a failed refresh still gets its notice
    /// (review R5-A-01).
    @Test func pinOnAnUntrackedAccountIsNotAFailure() {
        let untracked = "The selected Claude account is not tracked. Turn it on in Settings > Data."
        let usage = Fixture.usage(.claude, Fixture.account("claude"))
        let settings = Fixture.settings {
            $0.claude.disabledAccounts = ["claude-work"]
            $0.menuBar.pinnedAccounts[.claude] = "claude-work"
        }
        for restored: Set<ProviderID> in [[], [.claude]] {
            let context = Fixture.context(
                settings, readings: [.claude: Fixture.current(usage)], refreshing: restored,
                restored: restored)
            let meter = MainMeter(context)
            #expect(meter.selected == nil)
            #expect(meter.issue?.message == untracked)
            #expect(!meter.hasFailure)
            #expect(!meter.isLoadingFirstReading)
            #expect(meter.severity == .unknown)
            #expect(MenuBarModel(context).icon == .bolt(.none))
        }

        let failed = Fixture.context(
            settings,
            readings: [
                .claude: .stale(usage, observedAt: .reference(), issue: UsageIssue("Offline."))
            ])
        #expect(MainMeter(failed).issue?.message == untracked)
        #expect(!MainMeter(failed).hasFailure)
        guard case .accounts(let accounts) = PopoverModel(failed).content else {
            Issue.record("Expected accounts")
            return
        }
        #expect(accounts.hero.subtitle == untracked)
        #expect(accounts.notices.map(\.text) == ["Offline."])

        // Turning tracking on again lets the pin select its account, and in manual mode the
        // config dirs are not listed, so the pin is only missing.
        var tracked = settings
        tracked.claude.disabledAccounts = []
        let both = Fixture.usage(.claude, Fixture.account("claude"), Fixture.account("claude-work"))
        #expect(
            MainMeter(Fixture.context(tracked, readings: [.claude: Fixture.current(both)]))
                .selected?.id == "claude-work")
        var manual = settings
        manual.claude.connection = .manual
        let missing = MainMeter(
            Fixture.context(manual, readings: [.claude: Fixture.current(usage)]))
        #expect(missing.issue?.message == "The selected Claude account is no longer configured.")
        #expect(missing.hasFailure)
    }

    /// The first refresh after a launch without a saved reading, a source switch, or a
    /// reconnect: the pin cannot be missing before anything was read.
    @Test func pinWithoutAReadingIsNotAFailure() {
        let settings = Fixture.settings { $0.menuBar.pinnedAccounts[.claude] = "home" }
        for refreshing: Set<ProviderID> in [[], [.claude]] {
            let meter = MainMeter(
                Fixture.context(settings, readings: [:], refreshing: refreshing))
            #expect(meter.selected == nil)
            #expect(meter.issue?.message == "Claude has no usage reading yet.")
            #expect(!meter.hasFailure)
            #expect(meter.isLoadingFirstReading == !refreshing.isEmpty)
        }
    }

    /// The archive saves only accounts with an identity owner, so the reading that a launch
    /// restores can lack the pinned account. Until the first refresh publishes, the pin is not
    /// missing, while paused and while the refresh runs (review R4-A-01).
    @Test func pinMissingFromARestoredReadingIsNotAFailure() {
        let codex = Fixture.current(Fixture.usage(.codex, Fixture.account("/h")))
        for paused in [true, false] {
            let settings = Fixture.settings(enabled: [.codex], main: .codex) {
                $0.menuBar.pinnedAccounts[.codex] = "/work"
                $0.isPaused = paused
            }
            let refreshing: Set<ProviderID> = paused ? [] : [.codex]
            let context = Fixture.context(
                settings, readings: [.codex: codex], refreshing: refreshing, restored: [.codex])
            let meter = MainMeter(context)
            #expect(meter.selected == nil)
            #expect(meter.issue?.message == "Codex has no usage reading yet.")
            #expect(!meter.hasFailure)
            #expect(meter.isLoadingFirstReading == !paused)
            #expect(MenuBarModel(context).icon == (paused ? .bolt(.none) : .loading))
            guard case .accounts(let accounts) = PopoverModel(context).content else {
                Issue.record("Expected accounts")
                continue
            }
            #expect(accounts.hero.subtitle == "Codex has no usage reading yet.")
            #expect(accounts.notices.isEmpty)
        }
    }

    /// A restored reading that holds the pinned account selects it, and after the first
    /// refresh a pin that the reading lacks is missing.
    @Test func restoredReadingStillSelectsThePinAndOnlyItsLackWaits() {
        let usage = Fixture.usage(.codex, Fixture.account("/h"), Fixture.account("/work"))
        let settings = Fixture.settings(enabled: [.codex], main: .codex) {
            $0.menuBar.pinnedAccounts[.codex] = "/work"
        }
        let restored = MainMeter(
            Fixture.context(
                settings, readings: [.codex: Fixture.current(usage)], restored: [.codex]))
        #expect(restored.selected?.id == "/work")
        let refreshed = MainMeter(
            Fixture.context(
                settings,
                readings: [.codex: Fixture.current(Fixture.usage(.codex, Fixture.account("/h")))]))
        #expect(refreshed.issue?.message == "The selected Codex account is no longer configured.")
        #expect(refreshed.hasFailure)
    }

    @Test func pinnedAccountWithoutReadingExplainsItself() {
        let meter = meter([Fixture.account("home", observedAt: nil)], pin: "home")
        #expect(meter.issue?.message == "The selected Claude account has no usage reading.")
    }

    @Test func offProviderWithoutAnotherMainProviderExplainsItself() {
        let meter = meter([Fixture.account("home")], enabled: [.cursor])
        #expect(meter.provider == .claude)
        #expect(meter.selected == nil)
        #expect(meter.issue?.message == "Claude is off. Turn it on in Settings > Data.")
    }

    @Test func unconnectedClaudeAsksToConnect() {
        let settings = Fixture.settings(enabled: [.claude]) { $0.claude.connection = .off }
        let meter = MainMeter(Fixture.context(settings, readings: [:]))
        #expect(meter.provider == .claude)
        #expect(meter.issue?.message == "Connect Claude in Settings > Data.")
    }

    @Test func offMainProviderYieldsToTheProviderInUse() {
        let codex = Fixture.usage(.codex, Fixture.account("/h"))
        for configure: (inout Settings) -> Void in [
            { $0.claude.connection = .off }, { $0.claude.isEnabled = false },
        ] {
            let settings = Fixture.settings(enabled: [.claude, .codex], configure: configure)
            let meter = MainMeter(
                Fixture.context(settings, readings: [.codex: Fixture.current(codex)]))
            #expect(meter.provider == .codex)
            #expect(meter.selected?.id == "/h")
        }
    }

    @Test func providerInUseNeverYieldsToTheOther() {
        let settings = Fixture.settings(enabled: [.claude, .codex])
        let codex = Fixture.usage(.codex, Fixture.account("/h"))
        let meter = MainMeter(
            Fixture.context(
                settings,
                readings: [
                    .claude: .failed(UsageIssue("Sign in again.")), .codex: Fixture.current(codex),
                ]))
        #expect(meter.provider == .claude)
        #expect(meter.selected == nil)
        #expect(meter.issue?.message == "Sign in again.")
    }

    @Test func missingCodexPinNeverFallsBackToAnotherCodexAccount() {
        let settings = Fixture.settings(enabled: [.codex], main: .codex) {
            $0.menuBar.pinnedAccounts[.codex] = "/gone"
        }
        let codex = Fixture.usage(.codex, Fixture.account("/h"))
        let meter = MainMeter(Fixture.context(settings, readings: [.codex: Fixture.current(codex)]))
        #expect(meter.provider == .codex)
        #expect(meter.selected == nil)
        #expect(meter.issue?.message == "The selected Codex account is no longer configured.")
    }

    @Test func oldObservationsAreStale() {
        let fresh = meter([Fixture.account("home")], now: .reference(900))
        let old = meter([Fixture.account("home")], now: .reference(901))
        #expect(!fresh.isStale)
        #expect(old.isStale)
    }

    @Test func futureObservationsBeyondSkewAreStale() {
        let meter = meter([Fixture.account("home", observedAt: .reference(301))])
        #expect(meter.isStale)
    }

    @Test func failedRefreshMakesTheReadingStale() {
        let meter = meter([Fixture.account("home")]) {
            .stale($0, observedAt: .reference(), issue: UsageIssue("Offline"))
        }
        #expect(meter.isStale)
        #expect(meter.issue?.message == "Offline")
    }

    @Test func displayNamesAndPlanOverridesApply() {
        let usage = Fixture.usage(.claude, Fixture.account("claude-work"))
        let settings = Fixture.settings {
            $0.claude.planOverrides = ["claude-work": "Pro"]
        }
        let context = Fixture.context(settings, readings: [.claude: Fixture.current(usage)])
        #expect(context.accounts(for: .claude).first?.name == "Claude Work")
        #expect(context.accounts(for: .claude).first?.plan == "Pro")

        var named = settings
        named.claude.accountNames = ["claude-work": "Day job"]
        let renamed = Fixture.context(named, readings: [.claude: Fixture.current(usage)])
        #expect(renamed.accounts(for: .claude).first?.name == "Day job")
    }

    /// Claude Code reports the plan of the last sign-in, which can be old after a plan
    /// change, so the user's pick wins.
    @Test func thePickWinsOverTheReportedPlan() {
        let usage = Fixture.usage(.claude, Fixture.account("claude", plan: "Pro"))
        let settings = Fixture.settings { $0.claude.planOverrides = ["claude": "Ultra"] }
        let context = Fixture.context(settings, readings: [.claude: Fixture.current(usage)])
        #expect(context.accounts(for: .claude).first?.plan == "Ultra")

        let reported = Fixture.context(
            Fixture.settings(), readings: [.claude: Fixture.current(usage)])
        #expect(reported.accounts(for: .claude).first?.plan == "Pro")
    }
}

@Suite struct MenuBarModelTests {
    private func model(
        _ account: AccountUsage, configure: (inout Settings) -> Void = { _ in },
        refreshing: Set<ProviderID> = [], now: Date = .reference(), runningAgents: Int = 0
    ) -> MenuBarModel {
        let settings = Fixture.settings(configure: configure)
        let reading = Fixture.current(Fixture.usage(.claude, account))
        return MenuBarModel(
            Fixture.context(
                settings, readings: [.claude: reading], refreshing: refreshing, now: now,
                runningAgents: runningAgents))
    }

    @Test func showsAndSpeaksTheRunningAgents() {
        let account = Fixture.account("a", session: 1, weekly: 27)
        let none = model(account)
        #expect(none.runningAgents == nil)
        #expect(!none.accessibilityLabel.contains("agent"))
        let one = model(account, runningAgents: 1)
        #expect(one.runningAgents == 1)
        #expect(one.text == "99% 5h")
        #expect(one.accessibilityLabel == "\(none.accessibilityLabel) 1 agent running.")
        #expect(model(account, runningAgents: 3).accessibilityLabel.hasSuffix(" 3 agents running."))
    }

    /// The count does not come from the quota reading, so trouble with that one leaves it.
    @Test func theRunningAgentsStayWithoutAQuotaNumber() {
        let stale = model(Fixture.account("a"), now: .reference(901), runningAgents: 2)
        #expect(stale.text == nil)
        #expect(stale.runningAgents == 2)
        let failed = MenuBarModel(
            Fixture.context(
                Fixture.settings(), readings: [.claude: .failed(UsageIssue("Sign in"))],
                runningAgents: 2))
        #expect(failed.icon == .error)
        #expect(failed.runningAgents == 2)
    }

    @Test func hidesTheRunningAgentsWhileCalmOrLoading() {
        let paused = model(
            Fixture.account("a"), configure: { $0.isPaused = true }, runningAgents: 2)
        #expect(paused.runningAgents == nil)
        #expect(paused.accessibilityLabel == "Claude Meter. Claude. Paused.")
        let fresh = MenuBarModel(Fixture.context(Settings(), readings: [:], runningAgents: 2))
        #expect(fresh.runningAgents == nil)
        // The loading arrow turns the whole label, and a number must not turn with it.
        let loading = MenuBarModel(
            Fixture.context(
                Fixture.settings(), readings: [:], refreshing: [.claude], runningAgents: 2))
        #expect(loading.icon == .loading)
        #expect(loading.runningAgents == nil)
    }

    @Test func showsTheSessionWindowByDefault() {
        let model = model(Fixture.account("a", session: 1, weekly: 27))
        #expect(model.text == "99% 5h")
        #expect(model.icon == .bolt(.none))
        #expect(!model.isDimmed)
    }

    @Test func fallsBackToWeeklyWithoutASessionValue() {
        let model = model(Fixture.account("a", session: nil, weekly: 27))
        #expect(model.text == "73% 7d")
    }

    @Test func showsBothWindowsOrUsedPercentages() {
        let both = model(Fixture.account("a", session: 1, weekly: 27)) {
            $0.appearance.menuBarWindow = .both
        }
        #expect(both.text == "99% 5h · 73% 7d")
        let used = model(Fixture.account("a", session: 1, weekly: 27)) {
            $0.appearance.meterMode = .used
            $0.appearance.menuBarWindow = .weekly
        }
        #expect(used.text == "27% 7d")
    }

    @Test func hidesTheWindowLabelsWhenAsked() {
        let one = model(Fixture.account("a", session: 1, weekly: 27)) {
            $0.appearance.showsMenuBarWindowLabel = false
        }
        #expect(one.text == "99%")
        #expect(one.accessibilityLabel.contains("Session 99 percent left."))
        let both = model(Fixture.account("a", session: 1, weekly: 27)) {
            $0.appearance.menuBarWindow = .both
            $0.appearance.showsMenuBarWindowLabel = false
        }
        #expect(both.text == "99% · 73%")
    }

    @Test func exhaustedAtExactlyOneHundredPercent() {
        #expect(model(Fixture.account("a", session: 100)).icon == .bolt(.exhausted))
        #expect(model(Fixture.account("a", session: 96)).icon == .bolt(.none))
    }

    @Test func staleHidesTheNumber() {
        let model = model(Fixture.account("a"), now: .reference(901))
        #expect(model.icon == .bolt(.stale))
        #expect(model.text == nil)
        #expect(model.accessibilityLabel == "Claude Meter. Claude. Data is stale.")
    }

    @Test func pausedDimsAndHidesTheNumber() {
        let model = model(Fixture.account("a")) { $0.isPaused = true }
        #expect(model.isDimmed)
        #expect(model.text == nil)
        #expect(model.icon == .bolt(.none))
        #expect(model.accessibilityLabel == "Claude Meter. Claude. Paused.")
    }

    @Test func spokenSummaryNamesWindowAndSeverity() {
        let model = model(Fixture.account("a", session: 85, weekly: 10))
        #expect(
            model.accessibilityLabel
                == "Claude Meter. Claude. Session 15 percent left. Overall quota warning.")
    }

    @Test func loadingAndErrorIcons() {
        let settings = Fixture.settings()
        let loading = MenuBarModel(Fixture.context(settings, readings: [:], refreshing: [.claude]))
        #expect(loading.icon == .loading)
        #expect(loading.accessibilityLabel == "Claude Meter. Claude. Loading.")
        let failed = MenuBarModel(
            Fixture.context(settings, readings: [.claude: .failed(UsageIssue("Sign in"))]))
        #expect(failed.icon == .error)
        #expect(failed.accessibilityLabel == "Claude Meter. Claude. Usage unavailable.")
    }

    /// Only the first reading loads. A retry after a failure keeps the warning bolt.
    @Test func aRetryOfAFailedReadingShowsTheError() {
        let settings = Fixture.settings()
        let failed: [ProviderID: Reading<ProviderUsage>] = [
            .claude: .failed(UsageIssue("Sign in"))
        ]
        let retry = MenuBarModel(Fixture.context(settings, readings: failed, refreshing: [.claude]))
        #expect(retry.icon == .error)
        #expect(retry.accessibilityLabel == "Claude Meter. Claude. Usage unavailable. Refreshing.")
        let meter = MainMeter(Fixture.context(settings, readings: failed, refreshing: [.claude]))
        #expect(meter.isRefreshing)
        #expect(!meter.isLoadingFirstReading)
    }

    @Test func notSetUpShowsACalmDimmedBolt() {
        // The first launch: Claude's switch is on, nothing is connected or read yet.
        var fresh = Settings()
        let first = MenuBarModel(Fixture.context(fresh, readings: [:]))
        #expect(first.icon == .bolt(.none))
        #expect(first.isDimmed)
        #expect(first.text == nil)
        #expect(first.accessibilityLabel == "Claude Meter. Not set up.")
        // Connected before onboarding, with a failure left from an earlier run.
        fresh.claude.connection = .automatic
        let failed = MenuBarModel(
            Fixture.context(fresh, readings: [.claude: .failed(UsageIssue("Sign in"))]))
        #expect(failed.icon == .bolt(.none))
        #expect(failed.accessibilityLabel == "Claude Meter. Not set up.")
    }

    @Test func pausedWithoutDataShowsACalmDimmedBolt() {
        let settings = Fixture.settings { $0.isPaused = true }
        let paused = MenuBarModel(
            Fixture.context(settings, readings: [.claude: .failed(UsageIssue("Sign in"))]))
        #expect(paused.icon == .bolt(.none))
        #expect(paused.isDimmed)
        #expect(paused.accessibilityLabel == "Claude Meter. Claude. Paused.")
    }

    @Test func noReadingYetIsNotAnError() {
        let model = MenuBarModel(Fixture.context(Fixture.settings(), readings: [:]))
        #expect(model.icon == .bolt(.none))
        #expect(!model.isDimmed)
        let off = MenuBarModel(Fixture.context(Fixture.settings(enabled: [.cursor]), readings: [:]))
        #expect(off.icon == .bolt(.none))
    }

    @Test func pinWithoutAReadingShowsTheCalmBolt() {
        let settings = Fixture.settings { $0.menuBar.pinnedAccounts[.claude] = "home" }
        let idle = MenuBarModel(Fixture.context(settings, readings: [:]))
        #expect(idle.icon == .bolt(.none))
        let loading = MenuBarModel(
            Fixture.context(settings, readings: [:], refreshing: [.claude]))
        #expect(loading.icon == .loading)
    }

    @Test func missingPinShowsTheWarningBolt() {
        let model = model(Fixture.account("a")) { $0.menuBar.pinnedAccounts[.claude] = "gone" }
        #expect(model.icon == .error)
        #expect(model.text == nil)
    }

    @Test func menuBarSeverityUsesEveryAccountWithoutAPin() {
        let usage = Fixture.usage(
            .claude, Fixture.account("home", session: 10), Fixture.account("work", session: 96))
        let unpinned = MenuBarModel(
            Fixture.context(Fixture.settings(), readings: [.claude: Fixture.current(usage)]))
        #expect(unpinned.accessibilityLabel.hasSuffix("Overall quota is critical."))
        let pinned = MenuBarModel(
            Fixture.context(
                Fixture.settings { $0.menuBar.pinnedAccounts[.claude] = "home" },
                readings: [.claude: Fixture.current(usage)]))
        #expect(pinned.accessibilityLabel.hasSuffix("Overall quota is normal."))
        #expect(pinned.text == "90% 5h")
    }

    @Test func menuBarTextAndSpeechResolveAtReset() {
        // Observed a minute before the 2 h reset, rendered at the reset.
        let account = Fixture.account(
            "a", session: 85, observedAt: .reference(.hours(2) - .minutes(1)))
        let model = model(account, now: .reference(.hours(2)))
        #expect(model.text == "100% 5h")
        #expect(
            model.accessibilityLabel
                == "Claude Meter. Claude. Session 100 percent left. Overall quota is normal.")
    }

    @Test func spokenSummaryBothWindowsAndRefreshingSuffix() {
        let model = model(
            Fixture.account("a", session: 1, weekly: 27),
            configure: { $0.appearance.menuBarWindow = .both },
            refreshing: [.claude])
        #expect(
            model.accessibilityLabel
                == "Claude Meter. Claude. Session 99 percent left. Weekly 73 percent left. "
                + "Overall quota is normal. Refreshing.")
    }

    @Test func percentRoundingAtTheEdges() {
        let cases: [(Double, Int)] = [
            (0, 0), (0.01, 1), (0.4, 1), (0.5, 1), (1.4, 1), (50.5, 51), (99.4, 99), (99.6, 99),
            (99.99, 99), (100, 100),
        ]
        for (value, shown) in cases {
            #expect(Formatting.wholePercent(value) == shown, "\(value)")
        }
        let almostEmpty = model(Fixture.account("a", session: 99.6))
        #expect(almostEmpty.text == "1% 5h")
        #expect(almostEmpty.icon == .bolt(.none))
        #expect(almostEmpty.accessibilityLabel.contains("Session 1 percent left."))
        #expect(model(Fixture.account("a", session: 0.4)).text == "99% 5h")
        let used = model(Fixture.account("a", session: 0.4)) { $0.appearance.meterMode = .used }
        #expect(used.text == "1% 5h")
        #expect(model(Fixture.account("a", session: 100)).text == "0% 5h")
    }
}
