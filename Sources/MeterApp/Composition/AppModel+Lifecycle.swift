import Foundation
import MeterDomain
import MeterPlatform

extension AppModel {
    /// Applies the log setting, restores saved readings, and starts refreshing. Call once.
    func start(archive: ReadingArchive?) async {
        // First, so the log file also gets the warnings of the archive load. A change while
        // the file loads reaches the log file through `settingsDidChange`.
        logFile.setEnabled(settings.settings.writesLogFile)
        alerts.observe(usage)
        var restored: Set<ProviderID> = []
        if let archive {
            let saved = await archive.load()
            // Settings can change while the file loads, so read them after it.
            let enabled = settings.settings.enabledProviders
            let kept = saved.filter { enabled.contains($0.key) }
            usage.restore(kept)
            restored = Set(kept.keys)
        }
        let configuration = Self.refreshConfiguration(settings.settings)
        scheduler?.update(configuration)
        agents?.setOn(Self.countsRunningAgents(settings.settings))
        // A refresh reconciles first. When no request may go out (paused, before onboarding,
        // or with the display asleep), still drop saved accounts whose login or folder is
        // gone, from local reads only.
        if scheduler?.canRequest != true, !restored.isEmpty {
            await usage.reconcile(restored)
        }
        async let claudeReload: Void = claudeSettings?.reload() ?? ()
        async let codexReload: Void = codexSettings?.reload() ?? ()
        async let alertsStart: Void = alerts.start()
        _ = await (claudeReload, codexReload, alertsStart)
    }

    /// Refreshing runs once the welcome is done and while the user has not paused it.
    static func refreshConfiguration(_ settings: Settings) -> RefreshConfiguration {
        RefreshConfiguration(
            isActive: settings.hasCompletedOnboarding && !settings.isPaused,
            enabledProviders: settings.enabledProviders)
    }

    /// The menu bar counts running agents while refreshing runs, Claude is in use, and the
    /// setting is on. Only Claude Code reports its running sessions.
    static func countsRunningAgents(_ settings: Settings) -> Bool {
        let configuration = refreshConfiguration(settings)
        return configuration.isActive && configuration.enabledProviders.contains(.claude)
            && settings.appearance.showsRunningAgents
    }

    /// Applies a saved settings change to the services that depend on it.
    func settingsDidChange(from old: Settings, to new: Settings) {
        if old.writesLogFile != new.writesLogFile {
            logFile.setEnabled(new.writesLogFile)
        }
        alerts.settingsDidChange(from: old, to: new)
        if old.claude.isEnabled, !new.claude.isEnabled, claudeSettings?.isWorking == true {
            // A connect that finishes after Claude was turned off must store nothing.
            Task { await claudeSettings?.abandonConnect() }
        }
        if !old.claude.isEnabled, new.claude.isEnabled {
            claudeSettings?.claudeWasTurnedOn()
        }
        let configuration = Self.refreshConfiguration(new)
        if configuration != Self.refreshConfiguration(old) {
            scheduler?.update(configuration)
        }
        agents?.setOn(Self.countsRunningAgents(new))
        if old.claude.connection != new.claude.connection
            || old.claude.extraDirectories != new.claude.extraDirectories
            || old.claude.disabledAccounts != new.claude.disabledAccounts
        {
            scheduler?.refreshNow([.claude])
        }
        if old.claude.extraDirectories != new.claude.extraDirectories {
            Task { await claudeSettings?.reload() }
        }
        if old.codex.extraHomes != new.codex.extraHomes {
            scheduler?.refreshNow([.codex])
            Task { await codexSettings?.reload() }
        }
    }
}
