import Foundation
import MeterDomain

/// The hero, notices, and cards.
public struct AccountsModel: Equatable, Sendable {
    public let notices: [Notice]
    public let hero: HeroModel
    public let cards: [CardModel]
    /// The ring legend, when any card is drawn as rings.
    public let ringLegend: RingLegendModel?
    /// The tooltip of the info icon beside "ACCOUNTS". Shown when more than one card can own
    /// the menu bar.
    public let dragHint: String?

    init(_ context: PresentationContext, meter: MainMeter, automatic: [CardModel]) {
        if context.settings.cards.order.isEmpty {
            cards = automatic
        } else {
            let ids = CardOrder.ordered(
                automatic: automatic.map(\.id), saved: context.settings.cards.order,
                main: meter.cardID)
            let byID = Dictionary(
                automatic.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
            cards = ids.compactMap { byID[$0] }
        }
        hero = HeroModel(meter, context: context)
        notices = Notice.notices(context, meter: meter)
        var hasRings = false
        var eligible = 0
        for card in cards {
            if case .rings = card.summary { hasRings = true }
            if card.id.menuBarSelection != nil { eligible += 1 }
        }
        ringLegend = hasRings ? .standard : nil
        dragHint =
            eligible > 1
            ? "Drag cards to reorder. The top Claude or Codex card shows in the menu bar." : nil
    }
}
