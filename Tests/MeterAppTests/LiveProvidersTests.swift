import Foundation
import MeterDomain
import MeterPlatform
import ProviderClaude
import Testing

@testable import MeterApp

@MainActor
@Suite struct LiveProvidersTests {
    /// Building providers reads nothing: each reads its configuration when it refreshes.
    let providers = LiveProviders(
        settings: SettingsStore(store: MemoryStore()), store: MemoryStore())

    @Test(arguments: ProviderID.allCases)
    func everyProviderIsWired(_ provider: ProviderID) {
        #expect(providers.usageProvider(provider).id == provider)
        #expect(
            providers.historyProvider(provider)?.id
                == (provider.reportsTokenHistory ? provider : nil),
            "LiveProviders.historyProvider(_:) and ProviderID.reportsTokenHistory disagree.")
    }

    @Test func claudeHistoryReadsOnlyFoldersWithACard() {
        let accounts = [
            ClaudeAccount(
                id: "claude", name: "default", directory: URL(fileURLWithPath: "/c"),
                isDefault: true, isEnabled: true),
            ClaudeAccount(
                id: "claude-work", name: "work", directory: URL(fileURLWithPath: "/w"),
                isDefault: false, isEnabled: true),
            ClaudeAccount(
                id: "claude-old", name: "old", directory: URL(fileURLWithPath: "/o"),
                isDefault: false, isEnabled: false),
        ]
        #expect(LiveProviders.claudeHistoryRoots(accounts, connection: .off).isEmpty)
        #expect(
            LiveProviders.claudeHistoryRoots(accounts, connection: .manual).map(\.account)
                == ["claude"])
        #expect(
            LiveProviders.claudeHistoryRoots(accounts, connection: .automatic).map(\.account)
                == ["claude", "claude-work"])
    }
}
