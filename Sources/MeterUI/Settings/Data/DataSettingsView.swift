import MeterApp
import MeterDomain
import SwiftUI

/// Settings > Data: one card per source.
///
/// Each card is a ``DataSourceCard`` with the source switch. Claude adds its connection and
/// config dirs, Codex its homes, and Antigravity its plan badge. To add controls for a source,
/// put a section view in its card's content; it shows below a divider while the source is on.
struct DataSettingsView: View {
    let model: AppModel

    var body: some View {
        let settings = model.settings.settings
        SettingsPage(
            title: "Data sources", subtitle: "Connect your accounts. Keep your energy in view.",
            spacing: 16
        ) {
            ForEach(ProviderID.allCases, id: \.self) { provider in
                card(for: provider)
            }
        }
        .task { await reload() }
        .onChange(of: settings.claude.isEnabled) { Task { await model.claudeSettings?.reload() } }
        .onChange(of: settings.codex.isEnabled) { Task { await model.codexSettings?.reload() } }
    }

    /// One card per provider. The `switch` makes a new provider a compile error until it has a
    /// card.
    @ViewBuilder
    private func card(for provider: ProviderID) -> some View {
        @Bindable var store = model.settings
        let settings = store.settings
        let isEnabled = $store.settings[sourceSwitch: provider]
        switch provider {
        case .claude:
            DataSourceCard(
                provider: .claude, tint: Palette.Tile.gold, title: "Claude",
                subtitle: DataSourceText.claudeSubtitle(
                    connection: settings.claude.connection, isEnabled: settings.claude.isEnabled,
                    connectWasNotSaved: model.claudeSettings?.connectWasNotSaved ?? false),
                isEnabled: isEnabled, showsContent: model.claudeSettings != nil
            ) {
                if let claude = model.claudeSettings {
                    ClaudeSourceSection(claude: claude, settings: settings.claude)
                }
            }
        case .codex:
            DataSourceCard(
                provider: .codex, tint: Palette.Tile.lagoon, title: "Codex",
                subtitle: DataSourceText.codexSubtitle, isEnabled: isEnabled,
                showsContent: model.codexSettings != nil
            ) {
                if let codex = model.codexSettings {
                    CodexSourceSection(codex: codex, names: settings.codex.accountNames)
                }
            }
        case .cursor:
            DataSourceCard(
                provider: .cursor, tint: Palette.Tile.teal, title: "Cursor",
                subtitle: DataSourceText.cursorSubtitle, isEnabled: isEnabled)
        case .grok:
            DataSourceCard(
                provider: .grok, tint: Palette.Tile.graphite, title: "Grok",
                subtitle: DataSourceText.grokSubtitle, isEnabled: isEnabled)
        case .antigravity:
            DataSourceCard(
                provider: .antigravity, tint: Palette.Tile.indigo, title: "Antigravity",
                subtitle: DataSourceText.antigravitySubtitle, isEnabled: isEnabled
            ) {
                AntigravitySourceSection(model: model)
            }
        }
    }

    private func reload() async {
        async let claude: Void? = model.claudeSettings?.reload()
        async let codex: Void? = model.codexSettings?.reload()
        _ = await (claude, codex)
    }
}
