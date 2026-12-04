import Foundation
import MeterDomain

/// Builds the "Tokens used" section for one card.
struct TokenRowsBuilder {
    let context: PresentationContext
    let dayBounds: TokenPeriod.DayBounds?
    let timeZoneID: String

    init(
        context: PresentationContext,
        dayBounds: TokenPeriod.DayBounds? = nil,
        timeZoneID: String? = nil
    ) {
        self.context = context
        self.dayBounds =
            dayBounds ?? TokenPeriod.dayBounds(at: context.now, calendar: context.calendar)
        self.timeZoneID = timeZoneID ?? context.calendar.timeZone.identifier
    }

    func model(provider: ProviderID, account: AccountID) -> TokenRowsModel? {
        guard context.isEnabled(provider), provider.reportsTokenHistory else { return nil }
        let reading = context.histories[provider]
        // The history says where its counts come from; before the first one, the provider's
        // usual source.
        let source = reading?.value?.source ?? (provider == .cursor ? .account : .thisMac)
        let isAccountSource = source == .account
        let history = reading?.value?.history(for: account)

        // Compute all three periods in one pass using precomputed day bounds.
        var sevenDayUnpriced: Int64?
        var rows: [(row: TokenRowsModel.Row, hasEstimate: Bool)] = []
        rows.reserveCapacity(3)
        for period in TokenPeriod.allCases {
            let metrics = history?.metrics(
                in: period, dayBounds: dayBounds, timeZoneID: timeZoneID)
            if period == .lastSevenDays { sevenDayUnpriced = metrics?.unpricedTokens }
            rows.append(Self.row(period, count: metrics?.tokens, estimate: metrics?.cost))
        }

        let note = note(
            reading: reading, history: history, provider: provider,
            isAccountSource: isAccountSource, sevenDayUnpriced: sevenDayUnpriced)
        var footnote: [TokenRowsModel.FootnotePart] = []
        if rows.contains(where: \.hasEstimate) {
            footnote.append(.text("Estimated at API list prices, not a bill."))
        }
        if let note {
            if note.explainsIncomplete, rows.contains(where: \.row.isIncomplete) {
                footnote.append(.mark)
            }
            footnote.append(.text(note.text))
        }
        return TokenRowsModel(
            sourceLabel: isAccountSource ? "Account usage" : "This Mac",
            help: isAccountSource
                ? "Token records reported by \(provider.displayName) for this account."
                : "Local sessions in this account's folder on this Mac, including earlier logins "
                    + "that used the folder. Other folders and devices are not included.",
            rows: rows.map(\.row), note: note?.text, footnote: footnote)
    }

    /// The note, and whether it says why an estimate can be incomplete.
    private func note(
        reading: Reading<ProviderTokenHistory>?, history: TokenHistory?, provider: ProviderID,
        isAccountSource: Bool, sevenDayUnpriced: Int64?
    ) -> (text: String, explainsIncomplete: Bool)? {
        if let issue = reading?.issue {
            return (NoticeText.text(for: issue, now: context.now), false)
        }
        guard let history else {
            return context.refreshingHistory.contains(provider)
                ? ("Reading token usage…", false) : ("Token usage unavailable", false)
        }
        if history.isPartial {
            return ("Partial history — some records couldn't be counted", true)
        }
        if !history.hasRecords {
            return (isAccountSource ? "No token records" : "No local token records", false)
        }
        let age = context.now.timeIntervalSince(history.observedAt)
        let sameDay: Bool
        if let dayBounds {
            sameDay =
                history.observedAt >= dayBounds.today && history.observedAt < dayBounds.tomorrow
        } else {
            sameDay = context.calendar.isDate(history.observedAt, inSameDayAs: context.now)
        }
        let isOld =
            age > context.staleAfter
            || history.timeZoneID != timeZoneID
            || !sameDay
        if isOld { return ("Token data may be stale", false) }
        return priceNote(history, unpriced: sevenDayUnpriced).map { ($0, true) }
    }

    private static func row(
        _ period: TokenPeriod, count: Int64?, estimate: CostEstimate?
    ) -> (row: TokenRowsModel.Row, hasEstimate: Bool) {
        guard let count else {
            let row = TokenRowsModel.Row(
                title: period.title, value: "—", isIncomplete: false, detail: nil,
                accessibilityValue: "Unavailable", help: "Token count unavailable")
            return (row, false)
        }
        let word = Formatting.tokenWord(count)
        let exact = count.formatted(Formatting.groupedIntegerStyle)
        guard let estimate else {
            let row = TokenRowsModel.Row(
                title: period.title, value: Formatting.compactCount(count), isIncomplete: false,
                detail: word, accessibilityValue: "\(count) \(word)",
                help: "\(exact) \(word), including cache tokens")
            return (row, false)
        }
        let row = TokenRowsModel.Row(
            title: period.title, value: Formatting.estimateAmount(estimate),
            isIncomplete: !estimate.isComplete, detail: Formatting.tokens(count),
            accessibilityValue: "\(count) \(word), \(Formatting.spokenEstimate(estimate))",
            help: "\(exact) \(word), including cache tokens. "
                + "Estimated at API list prices. Not a bill.")
        return (row, true)
    }

    /// Why some tokens have no estimate. It covers the widest row (Last 7 days), which
    /// contains the others, and shows whenever the rows show token counts, so a new model
    /// that is not in the price table still explains the missing estimate.
    private func priceNote(_ history: TokenHistory, unpriced: Int64?) -> String? {
        guard let unpriced, unpriced > 0 else { return nil }
        guard !history.unpricedModels.isEmpty else { return "Some tokens have no price" }
        let names = history.unpricedModels.sorted()
        let shown = names.prefix(3).joined(separator: ", ")
        let more = names.count > 3 ? " and \(names.count - 3) more" : ""
        return Redactor.redact("No price for: \(shown)\(more)")
    }
}
