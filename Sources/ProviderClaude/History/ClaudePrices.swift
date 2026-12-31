import Foundation
import MeterPlatform

/// Claude API list prices, for the cost estimate of local history. The table changes only
/// with a release: check it before each one (`docs/releasing.md`). A model that is not here
/// has no price; the app never guesses.
///
/// Source: https://platform.claude.com/docs/en/about-claude/pricing, checked 2027-01-01.
/// Cache writes cost 1.25 times the input rate for 5 minutes and 2 times for 1 hour on every
/// model; cache reads have their own rate per model.
enum ClaudePrices {
    /// US dollars per million tokens.
    struct Rates: Equatable, Sendable {
        let input: Decimal
        let fiveMinuteWrite: Decimal
        let oneHourWrite: Decimal
        let read: Decimal
        let output: Decimal

        /// Exact integer rates in nanodollars per token (`rate_per_million * 1_000`), when every
        /// rate is an exact multiple of 0.001 USD / 1M tokens. Enables overflow-checked Int64 math.
        let inputNano: Int64?
        let fiveMinuteWriteNano: Int64?
        let oneHourWriteNano: Int64?
        let readNano: Int64?
        let outputNano: Int64?

        init(input: String, read: String, output: String) {
            self.input = Decimal(string: input) ?? 0
            fiveMinuteWrite = self.input * 5 / 4
            oneHourWrite = self.input * 2
            self.read = Decimal(string: read) ?? 0
            self.output = Decimal(string: output) ?? 0
            inputNano = Self.exactNano(self.input)
            fiveMinuteWriteNano = Self.exactNano(fiveMinuteWrite)
            oneHourWriteNano = Self.exactNano(oneHourWrite)
            readNano = Self.exactNano(self.read)
            outputNano = Self.exactNano(self.output)
        }

        private static func exactNano(_ rate: Decimal) -> Int64? {
            let scaled = rate * 1_000
            let double = NSDecimalNumber(decimal: scaled).doubleValue
            guard let int = Int64(exactly: double), Decimal(int) == scaled else { return nil }
            return int
        }

        func cost(
            input: Int64, output: Int64, read: Int64, fiveMinuteWrite: Int64, oneHourWrite: Int64,
            multiplier: Decimal, multiplierInt: Int64?
        ) -> Decimal {
            if let iR = inputNano, let oR = outputNano, let rR = readNano,
                let w5R = fiveMinuteWriteNano, let w1R = oneHourWriteNano,
                let mult = multiplierInt,
                let nano = Self.totalNano(
                    input: input, iR: iR, output: output, oR: oR, read: read, rR: rR,
                    w5: fiveMinuteWrite, w5R: w5R, w1: oneHourWrite, w1R: w1R, mult: mult)
            {
                return Decimal(sign: .plus, exponent: -9, significand: Decimal(nano))
            }
            let dollars =
                Decimal(input) * self.input + Decimal(output) * self.output + Decimal(read)
                * self.read + Decimal(fiveMinuteWrite) * self.fiveMinuteWrite
                + Decimal(oneHourWrite) * self.oneHourWrite
            return dollars * multiplier / 1_000_000
        }

        private static func totalNano(
            input: Int64, iR: Int64, output: Int64, oR: Int64, read: Int64, rR: Int64,
            w5: Int64, w5R: Int64, w1: Int64, w1R: Int64, mult: Int64
        ) -> Int64? {
            let (p1, o1) = input.multipliedReportingOverflow(by: iR)
            let (p2, o2) = output.multipliedReportingOverflow(by: oR)
            let (p3, o3) = read.multipliedReportingOverflow(by: rR)
            let (p4, o4) = w5.multipliedReportingOverflow(by: w5R)
            let (p5, o5) = w1.multipliedReportingOverflow(by: w1R)
            guard !(o1 || o2 || o3 || o4 || o5) else { return nil }
            let (s1, a1) = p1.addingReportingOverflow(p2)
            let (s2, a2) = s1.addingReportingOverflow(p3)
            let (s3, a3) = s2.addingReportingOverflow(p4)
            let (s4, a4) = s3.addingReportingOverflow(p5)
            guard !(a1 || a2 || a3 || a4) else { return nil }
            let (total, om) = s4.multipliedReportingOverflow(by: mult)
            return om ? nil : total
        }
    }

    struct Price: Equatable, Sendable {
        let rates: Rates
        /// A prompt (input plus cache tokens) above this many tokens uses ``longContext``.
        var longContextThreshold: Int64?
        var longContext: Rates?
        /// Fast mode multiplies every rate. Nil when the model has no fast mode.
        var fastMultiplier: Decimal?
        var fastMultiplierInt: Int64?

        init(
            rates: Rates, longContextThreshold: Int64? = nil, longContext: Rates? = nil,
            fastMultiplier: Decimal? = nil
        ) {
            self.rates = rates
            self.longContextThreshold = longContextThreshold
            self.longContext = longContext
            self.fastMultiplier = fastMultiplier
            if let fastMultiplier {
                let d = NSDecimalNumber(decimal: fastMultiplier).doubleValue
                if let i = Int64(exactly: d), Decimal(i) == fastMultiplier {
                    self.fastMultiplierInt = i
                }
            }
        }
    }

    static let table: [String: Price] = [
        "claude-fable-5-2": Price(
            rates: Rates(input: "8", read: "0.2", output: "40"), fastMultiplier: 2),
        "claude-fable-5-1": Price(rates: Rates(input: "10", read: "0.25", output: "50")),
        "claude-fable-5": Price(rates: Rates(input: "10", read: "1", output: "50")),
        "claude-opus-5-6": Price(
            rates: Rates(input: "4", read: "0.2", output: "20"), fastMultiplier: 2),
        "claude-opus-5-5": Price(
            rates: Rates(input: "4", read: "0.2", output: "20"), fastMultiplier: 2),
        "claude-opus-5": Price(
            rates: Rates(input: "5", read: "0.5", output: "25"), fastMultiplier: 2),
        "claude-opus-4-8": Price(
            rates: Rates(input: "5", read: "0.5", output: "25"), fastMultiplier: 2),
        "claude-opus-4-7": Price(rates: Rates(input: "5", read: "0.5", output: "25")),
        "claude-opus-4-6": Price(rates: Rates(input: "5", read: "0.5", output: "25")),
        "claude-sonnet-5-6": Price(rates: Rates(input: "2", read: "0.1", output: "10")),
        "claude-sonnet-5-5": Price(rates: Rates(input: "2", read: "0.1", output: "10")),
        "claude-sonnet-5": Price(rates: Rates(input: "2", read: "0.2", output: "10")),
        "claude-sonnet-4-6": Price(rates: Rates(input: "3", read: "0.3", output: "15")),
        // Priced by prompt length: a prompt over 100,000 tokens pays the higher rates.
        "claude-haiku-5-5": Price(
            rates: Rates(input: "0.1", read: "0.01", output: "0.5"),
            longContextThreshold: 100_000,
            longContext: Rates(input: "0.5", read: "0.05", output: "2.5")),
        "claude-haiku-4-5": Price(rates: Rates(input: "1", read: "0.1", output: "5")),
    ]

    /// The price of `model`, matched exactly after ``normalized(_:)``.
    static func price(for model: String) -> Price? {
        if let exact = table[model] { return exact }
        return table[normalized(model)]
    }

    /// Lowercase, without a leading `anthropic/` and without a trailing date such as
    /// `-20250514`. No fuzzy matching: a wrong price is worse than none.
    static func normalized(_ model: String) -> String {
        let utf8 = model.utf8
        var hasUpper = false
        for b in utf8 where b >= 0x41 && b <= 0x5A {
            hasUpper = true
            break
        }
        var name = hasUpper ? model.lowercased() : model
        let prefix = "anthropic/"
        if name.hasPrefix(prefix) {
            name.removeFirst(prefix.count)
        }
        // Strip trailing `-YYYYMMDD` (9 ASCII bytes: '-' + 8 digits).
        let bytes = name.utf8
        if bytes.count >= 9 {
            let dashIndex = bytes.index(bytes.endIndex, offsetBy: -9)
            if bytes[dashIndex] == 0x2D {
                var allDigits = true
                var idx = bytes.index(after: dashIndex)
                while idx < bytes.endIndex {
                    let b = bytes[idx]
                    if b < 0x30 || b > 0x39 {
                        allDigits = false
                        break
                    }
                    idx = bytes.index(after: idx)
                }
                if allDigits {
                    name = String(name[..<dashIndex])
                }
            }
        }
        return name
    }
}

extension ClaudePrices {
    /// The record of one response: its tokens, and their cost when the model and every part
    /// have a price. A record without a price counts all its tokens as unpriced.
    static func record(
        date: Date, count: Int64, usage: ClaudeLogLine.Usage, model: String?
    ) -> TokenRecord {
        let resolvedPrice = model.flatMap(price(for:))
        func unpriced() -> TokenRecord {
            TokenRecord(
                date: date, count: count, unpricedTokens: count,
                unpricedModel: resolvedPrice == nil ? model : nil)
        }
        guard let price = resolvedPrice,
            let input = usage.input?.value, let output = usage.output?.value,
            let read = HistoryJSON.Count.orZero(usage.cacheRead),
            let writes = usage.cacheWrites,
            let prompt = TokenRecord.sum(input, read, writes.fiveMinutes, writes.oneHour)
        else { return unpriced() }
        var multiplier: Decimal = 1
        var multiplierInt: Int64? = 1
        if usage.speed?.value == "fast" {
            guard let fast = price.fastMultiplier else { return unpriced() }
            multiplier = fast
            multiplierInt = price.fastMultiplierInt
        }
        let rates: Rates
        if let threshold = price.longContextThreshold, prompt > threshold,
            let long = price.longContext
        {
            rates = long
        } else {
            rates = price.rates
        }
        let cost = rates.cost(
            input: input, output: output, read: read, fiveMinuteWrite: writes.fiveMinutes,
            oneHourWrite: writes.oneHour, multiplier: multiplier, multiplierInt: multiplierInt)
        return TokenRecord(date: date, count: count, cost: cost)
    }

    /// `model` when the table has no price for it, for the price note.
    static func unpricedName(_ model: String?) -> String? {
        model.flatMap { price(for: $0) == nil ? $0 : nil }
    }
}
