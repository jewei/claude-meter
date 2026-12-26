import Foundation
import MeterDomain
import MeterPlatform
import ProviderAntigravity
import ProviderClaude
import ProviderCodex
import ProviderCursor
import ProviderGrok

/// Every live provider, built once. This is the only file that names concrete provider types.
@MainActor
struct LiveProviders {
    let claude: ClaudeProvider
    let codex: CodexProvider
    let cursor: CursorProvider
    let grok: GrokProvider
    let antigravity: AntigravityProvider
    let claudeHistory: ClaudeTokenHistory
    let cursorHistory: CursorTokenHistory
    let codexHistory: CodexTokenHistory
    let grokHistory: GrokTokenHistory
    /// Counts the Claude Code sessions that work now, in the config dirs that have a card. Nil
    /// when the count is unknown.
    let runningAgents: @Sendable () async -> Int?

    init(settings: SettingsStore, store: any KeyValueStore) {
        let claude = ClaudeProvider(
            configuration: { @MainActor in settings.claudeConfiguration }, store: store)
        self.claude = claude
        // A slow disk throws instead of returning no config dirs, so the scan state survives.
        claudeHistory = ClaudeTokenHistory(roots: {
            let configuration = await MainActor.run { settings.claudeConfiguration }
            guard configuration.connection != .off else { return [] }
            return Self.claudeHistoryRoots(
                try await claude.accounts(for: configuration),
                connection: configuration.connection)
        })
        runningAgents = {
            let configuration = await MainActor.run { settings.claudeConfiguration }
            guard configuration.connection != .off else { return 0 }
            return await claude.workingSessionCount(for: configuration) { accounts in
                Self.claudeHistoryRoots(accounts, connection: configuration.connection)
                    .map(\.directory)
            }
        }
        let codex = CodexProvider(configuration: { @MainActor in settings.codexConfiguration })
        self.codex = codex
        cursor = CursorProvider()
        grok = GrokProvider()
        antigravity = AntigravityProvider()
        cursorHistory = CursorTokenHistory()
        // Each Codex home is one account's history root, the same homes that quota reads.
        // A slow disk throws instead of returning no homes, so the scan state survives.
        codexHistory = CodexTokenHistory(roots: {
            let configuration = await MainActor.run { settings.codexConfiguration }
            return try await codex.resolveHomes(for: configuration).map {
                HistoryRoot(account: $0.id, directory: $0.directory)
            }
        })
        let grokHome = GrokProvider.homeDirectory(
            environment: ProcessInfo.processInfo.environment,
            home: FileManager.default.homeDirectoryForCurrentUser)
        grokHistory = GrokTokenHistory(roots: {
            [HistoryRoot(account: .default, directory: grokHome)]
        })
    }

    /// The config dirs whose local sessions count as Claude token history: only folders that
    /// have a card. None before Claude is connected, only the default folder for a manual
    /// login (its one account), and every enabled folder in automatic mode.
    nonisolated static func claudeHistoryRoots(
        _ accounts: [ClaudeAccount], connection: ClaudeConfiguration.Connection
    ) -> [HistoryRoot] {
        let shown: [ClaudeAccount] =
            switch connection {
            case .off: []
            case .manual: accounts.filter { $0.id == ClaudeAccount.defaultID }
            case .automatic: accounts.filter(\.isEnabled)
            }
        return shown.map { HistoryRoot(account: $0.id, directory: $0.directory) }
    }

    /// The quota source of `provider`. Every provider has one, and describes itself in
    /// Diagnostics.
    func usageProvider(_ provider: ProviderID) -> any UsageProvider & DiagnosticsReporting {
        switch provider {
        case .claude: claude
        case .codex: codex
        case .cursor: cursor
        case .grok: grok
        case .antigravity: antigravity
        }
    }

    /// The token history of `provider`, nil exactly when it does not report one
    /// (`ProviderID.reportsTokenHistory`).
    func historyProvider(_ provider: ProviderID) -> (any TokenHistoryProvider)? {
        switch provider {
        case .claude: claudeHistory
        case .codex: codexHistory
        case .cursor: cursorHistory
        case .grok: grokHistory
        case .antigravity: nil
        }
    }

    var usageProviders: [any UsageProvider] {
        ProviderID.allCases.map(usageProvider)
    }

    var historyProviders: [any TokenHistoryProvider] {
        ProviderID.allCases.compactMap(historyProvider)
    }

    /// Providers that describe themselves in Diagnostics, in provider order.
    var diagnostics: [(ProviderID, any DiagnosticsReporting)] {
        ProviderID.allCases.map { ($0, usageProvider($0)) }
    }
}

extension SettingsStore {
    /// What the Claude provider reads: the connection is off while the Claude switch is off.
    var claudeConfiguration: ClaudeConfiguration {
        let claude = settings.claude
        let connection: ClaudeConfiguration.Connection =
            switch claude.isEnabled ? claude.connection : .off {
            case .off: .off
            case .automatic: .automatic
            case .manual: .manual
            }
        return ClaudeConfiguration(
            connection: connection,
            extraDirectories: claude.extraDirectories.map { URL(fileURLWithPath: $0) },
            disabledAccounts: claude.disabledAccounts)
    }

    var codexConfiguration: CodexConfiguration {
        CodexConfiguration(
            extraHomes: settings.codex.extraHomes.map { URL(fileURLWithPath: $0) })
    }
}
