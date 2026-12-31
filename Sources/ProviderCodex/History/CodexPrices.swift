import Foundation
import MeterPlatform

/// OpenAI API list prices of the models that Codex uses, for the cost estimate of local
/// history. The table changes only with a release: check it before each one
/// (`docs/releasing.md`). A model that is not here has no price.
///
/// Source: https://developers.openai.com/api/docs/pricing, checked 2027-01-01, standard tier.
/// Codex logs do not say whether a cache write lasts 30 minutes or 12 hours, which OpenAI
/// prices differently, or whether a request ran in the fast tier. So cache writes have no
/// price, and every request uses the standard rate: the estimate can be low.
enum CodexPrices {
    /// US dollars per million tokens.
    struct Rates: Equatable, Sendable {
        let input: Decimal
        let cachedInput: Decimal
        let output: Decimal

        /// Exact integer rates in nanodollars per token (`rate_per_million * 1_000`).
        let inputNano: Int64?
        let cachedInputNano: Int64?
        let outputNano: Int64?

        init(input: String, cachedInput: String, output: String) {
            self.input = Decimal(string: input) ?? 0
            self.cachedInput = Decimal(string: cachedInput) ?? 0
            self.output = Decimal(string: output) ?? 0
            inputNano = Self.exactNano(self.input)
            cachedInputNano = Self.exactNano(self.cachedInput)
            outputNano = Self.exactNano(self.output)
        }

        private static func exactNano(_ rate: Decimal) -> Int64? {
            let scaled = rate * 1_000
            let double = NSDecimalNumber(decimal: scaled).doubleValue
            guard let int = Int64(exactly: double), Decimal(int) == scaled else { return nil }
            return int
        }

        func cost(uncachedInput: Int64, cachedInput: Int64, output: Int64) -> Decimal {
            if let iR = inputNano, let cR = cachedInputNano, let oR = outputNano,
                let nano = Self.totalNano(
                    uncached: uncachedInput, iR: iR, cached: cachedInput, cR: cR, output: output,
                    oR: oR)
            {
                return Decimal(sign: .plus, exponent: -9, significand: Decimal(nano))
            }
            let dollars =
                Decimal(uncachedInput) * self.input
                + Decimal(cachedInput) * self.cachedInput
                + Decimal(output) * self.output
            return dollars / 1_000_000
        }

        private static func totalNano(
            uncached: Int64, iR: Int64, cached: Int64, cR: Int64, output: Int64, oR: Int64
        ) -> Int64? {
            let (p1, o1) = uncached.multipliedReportingOverflow(by: iR)
            let (p2, o2) = cached.multipliedReportingOverflow(by: cR)
            let (p3, o3) = output.multipliedReportingOverflow(by: oR)
            guard !(o1 || o2 || o3) else { return nil }
            let (s1, a1) = p1.addingReportingOverflow(p2)
            let (s2, a2) = s1.addingReportingOverflow(p3)
            return (a1 || a2) ? nil : s2
        }
    }

    struct Price: Equatable, Sendable {
        let rates: Rates
        /// Rates for a request with more than ``longContextThreshold`` input tokens.
        var longContext: Rates?
    }

    /// A request with more input tokens than this uses the long-context rates.
    static let longContextThreshold: Int64 = 272_000

    static let table: [String: Price] = [
        "gpt-6.3-astra": Price(
            rates: Rates(input: "8", cachedInput: "0.4", output: "40"),
            longContext: Rates(input: "16", cachedInput: "0.8", output: "60")),
        "gpt-6.2-astra": Price(
            rates: Rates(input: "8", cachedInput: "0.4", output: "40"),
            longContext: Rates(input: "16", cachedInput: "0.8", output: "60")),
        "gpt-6.2-sol": Price(
            rates: Rates(input: "2", cachedInput: "0.1", output: "10"),
            longContext: Rates(input: "4", cachedInput: "0.2", output: "15")),
        "gpt-6-astra": Price(
            rates: Rates(input: "10", cachedInput: "1", output: "50"),
            longContext: Rates(input: "20", cachedInput: "2", output: "75")),
        "gpt-6.1-sol": Price(
            rates: Rates(input: "2", cachedInput: "0.1", output: "10"),
            longContext: Rates(input: "4", cachedInput: "0.2", output: "15")),
        "gpt-6.1-terra": Price(
            rates: Rates(input: "1", cachedInput: "0.05", output: "5"),
            longContext: Rates(input: "2", cachedInput: "0.1", output: "7.5")),
        "gpt-6-sol": Price(
            rates: Rates(input: "2", cachedInput: "0.2", output: "10"),
            longContext: Rates(input: "4", cachedInput: "0.4", output: "15")),
        "gpt-6-luna": Price(
            rates: Rates(input: "0.1", cachedInput: "0.01", output: "0.5"),
            longContext: Rates(input: "0.2", cachedInput: "0.02", output: "0.75")),
        "gpt-5.6-sol": Price(
            rates: Rates(input: "5", cachedInput: "0.5", output: "30"),
            longContext: Rates(input: "10", cachedInput: "1", output: "45")),
        "gpt-5.6-terra": Price(
            rates: Rates(input: "2", cachedInput: "0.2", output: "12"),
            longContext: Rates(input: "4", cachedInput: "0.4", output: "18")),
        "gpt-5.6-luna": Price(
            rates: Rates(input: "0.2", cachedInput: "0.02", output: "1.2"),
            longContext: Rates(input: "0.4", cachedInput: "0.04", output: "1.8")),
        "gpt-5.5": Price(
            rates: Rates(input: "5", cachedInput: "0.5", output: "30"),
            longContext: Rates(input: "10", cachedInput: "1", output: "45")),
        "gpt-5.4": Price(
            rates: Rates(input: "2.5", cachedInput: "0.25", output: "15"),
            longContext: Rates(input: "5", cachedInput: "0.5", output: "22.5")),
        "gpt-5.3-codex": Price(rates: Rates(input: "1.75", cachedInput: "0.175", output: "14")),
    ]

    /// The price of `model`, matched exactly after ``normalized(_:)``.
    static func price(for model: String) -> Price? {
        if let exact = table[model] { return exact }
        return table[normalized(model)]
    }

    /// Lowercase, without a leading `openai/` and without a trailing date such as
    /// `-2026-08-14`. No fuzzy matching: a wrong price is worse than none.
    static func normalized(_ model: String) -> String {
        let utf8 = model.utf8
        var hasUpper = false
        for b in utf8 where b >= 0x41 && b <= 0x5A {
            hasUpper = true
            break
        }
        var name = hasUpper ? model.lowercased() : model
        let prefix = "openai/"
        if name.hasPrefix(prefix) {
            name.removeFirst(prefix.count)
        }
        // Strip trailing `-YYYY-MM-DD` (11 ASCII bytes).
        let bytes = name.utf8
        if bytes.count >= 11 {
            let start = bytes.index(bytes.endIndex, offsetBy: -11)
            func isDigit(_ offset: Int) -> Bool {
                let b = bytes[bytes.index(start, offsetBy: offset)]
                return b >= 0x30 && b <= 0x39
            }
            if bytes[start] == 0x2D,
                isDigit(1), isDigit(2), isDigit(3), isDigit(4),
                bytes[bytes.index(start, offsetBy: 5)] == 0x2D,
                isDigit(6), isDigit(7),
                bytes[bytes.index(start, offsetBy: 8)] == 0x2D,
                isDigit(9), isDigit(10)
            {
                name = String(name[..<start])
            }
        }
        return name
    }

    /// The record of one response. Only a delta that is exactly one response's usage is
    /// priced (`CounterWalk`); its cache parts must fit inside its input.
    static func record(
        date: Date, counts: CodexTokenCounts, cache: CodexCacheParts?, model: String?
    ) -> TokenRecord? {
        guard let count = counts.total else { return nil }
        guard let model, let price = price(for: model) else {
            return TokenRecord(
                date: date, count: count, unpricedTokens: count, unpricedModel: model)
        }
        let rates =
            counts.input > longContextThreshold ? price.longContext ?? price.rates : price.rates
        let cost: Decimal
        let unpricedTokens: Int64
        // A missing breakdown is zero; an invalid one (nil) cannot split the input.
        if let cache, let parts = TokenRecord.sum(cache.cachedInput, cache.cacheWrite),
            parts <= counts.input
        {
            let uncached = counts.input - parts
            cost = rates.cost(
                uncachedInput: uncached, cachedInput: cache.cachedInput, output: counts.output)
            unpricedTokens = cache.cacheWrite
        } else {
            // The breakdown does not fit the input, so the input has no price.
            cost = rates.cost(uncachedInput: 0, cachedInput: 0, output: counts.output)
            unpricedTokens = counts.input
        }
        return TokenRecord(
            date: date, count: count, cost: cost, unpricedTokens: unpricedTokens)
    }

    /// `model` when the table has no price for it, for the price note.
    static func unpricedName(_ model: String?) -> String? {
        model.flatMap { price(for: $0) == nil ? $0 : nil }
    }
}

/// The cache parts of one usage object. Both are parts of `input_tokens`.
struct CodexCacheParts: Hashable, Sendable {
    static let zero = CodexCacheParts(cachedInput: 0, cacheWrite: 0)

    let cachedInput: Int64
    let cacheWrite: Int64
}
