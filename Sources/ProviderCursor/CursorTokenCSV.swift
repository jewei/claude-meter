import Foundation
import MeterDomain
import MeterPlatform

/// Counts tokens per local day in Cursor's usage export.
///
/// The four token columns are disjoint, so their sum is the row's token count. Prices and
/// models never decide what counts. A header-only export is a real zero for the range.
enum CursorTokenCSV {
    static let dateColumn = "Date"
    static let tokenColumns = [
        "Input (w/ Cache Write)", "Input (w/o Cache Write)", "Cache Read", "Output Tokens",
    ]
    /// Rows after this many are not counted, and the history is partial.
    static let maxRecords = 100_000

    private struct HeaderLayout {
        let columnCount: Int
        let dateIndex: Int
        let tokenIndices: [Int]
    }

    /// Cached safe UTC-seconds window with a constant timezone offset (no DST transitions inside),
    /// enabling zero-allocation parsing of `yyyy-MM-dd HH:mm:ss` local timestamps.
    private struct PlainDateCache {
        let timeZone: TimeZone
        let safeOffset: Int
        let safeStart: TimeInterval
        let safeEnd: TimeInterval
        var fallbackFormatter: DateFormatter?

        init(timeZone: TimeZone, around reference: Date) {
            self.timeZone = timeZone
            let offset = timeZone.secondsFromGMT(for: reference)
            self.safeOffset = offset
            // Find the DST-free window around `reference` with a 2-hour margin on each side so
            // ambiguous or non-existent local times always defer to `DateFormatter`.
            let margin: TimeInterval = 7_200
            let prevProbe = reference.addingTimeInterval(-30 * 86_400)
            let nextTransition = timeZone.nextDaylightSavingTimeTransition(after: prevProbe)
            if let transition = nextTransition {
                let t = transition.timeIntervalSince1970
                let ref = reference.timeIntervalSince1970
                if t > ref {
                    safeStart = prevProbe.timeIntervalSince1970 + margin
                    safeEnd = t - margin
                } else {
                    // Transition happened between prevProbe and reference.
                    let afterNext = timeZone.nextDaylightSavingTimeTransition(after: transition)
                    safeStart = t + margin
                    safeEnd =
                        afterNext.map { $0.timeIntervalSince1970 - margin }
                        ?? (ref + 180 * 86_400)
                }
            } else {
                // Zone has no future DST transitions (e.g., UTC or fixed offset).
                safeStart = DateBounds.earliest.timeIntervalSince1970
                safeEnd = DateBounds.latest.timeIntervalSince1970
            }
        }

        mutating func formatter() -> DateFormatter {
            if let existing = fallbackFormatter { return existing }
            let f = DateFormatter()
            f.locale = Locale(identifier: "en_US_POSIX")
            f.timeZone = timeZone
            f.dateFormat = "yyyy-MM-dd HH:mm:ss"
            fallbackFormatter = f
            return f
        }
    }

    /// Throws ``CursorFailure/unexpectedResponse`` for a missing header or malformed CSV, and
    /// `CancellationError`.
    static func history(
        _ data: Data, range: DateInterval, now: Date, calendar: Calendar,
        maxRecords: Int = maxRecords
    ) throws -> TokenHistory {
        var layout: HeaderLayout?
        var records = 0
        var daily: [Date: Int64] = [:]
        var isPartial = false
        var dateCache = PlainDateCache(timeZone: calendar.timeZone, around: now)
        let dayBounds = precomputedDayBounds(from: range.start, through: now, calendar: calendar)
        var lastDayIndex = max(0, dayBounds.count - 1)
        do {
            try CSVRecords.readSlices(data) { row in
                guard let layout else {
                    layout = try header(row)
                    return true
                }
                records += 1
                guard records <= maxRecords else {
                    isPartial = true
                    return false
                }
                guard row.count == layout.columnCount,
                    let date = parseDate(row.fieldBytes(at: layout.dateIndex), cache: &dateCache),
                    let count = tokens(in: row, indices: layout.tokenIndices)
                else {
                    isPartial = true
                    return true
                }
                if date < range.start { return true }
                guard date <= now else {
                    isPartial = true
                    return true
                }
                let day = dayStart(
                    for: date, bounds: dayBounds, lastIndex: &lastDayIndex, calendar: calendar)
                let (sum, overflow) = daily[day, default: 0].addingReportingOverflow(count)
                if overflow { isPartial = true } else { daily[day] = sum }
                return true
            }
        } catch is CSVRecords.MalformedError {
            throw CursorFailure.unexpectedResponse
        }
        guard layout != nil else { throw CursorFailure.unexpectedResponse }
        return TokenHistory(
            dailyTokens: daily, coverageStart: range.start, observedAt: now,
            timeZoneID: calendar.timeZone.identifier, hasRecords: true, isPartial: isPartial)
    }

    /// Column positions by trimmed name. Names must be unique and include every needed column.
    private static func header(_ row: CSVRecords.RowView) throws -> HeaderLayout {
        var map: [String: Int] = Dictionary(minimumCapacity: row.count)
        for index in 0..<row.count {
            let name = row.string(at: index).trimmingCharacters(in: .whitespacesAndNewlines)
            guard map.updateValue(index, forKey: name) == nil else {
                throw CSVRecords.MalformedError()
            }
        }
        guard let dateIndex = map[dateColumn] else { throw CSVRecords.MalformedError() }
        var tokenIndices: [Int] = []
        tokenIndices.reserveCapacity(tokenColumns.count)
        for name in tokenColumns {
            guard let index = map[name] else { throw CSVRecords.MalformedError() }
            tokenIndices.append(index)
        }
        return HeaderLayout(
            columnCount: row.count, dateIndex: dateIndex, tokenIndices: tokenIndices)
    }

    /// An ISO-8601 date, an epoch in seconds or milliseconds, or `yyyy-MM-dd HH:mm:ss` local.
    private static func parseDate(
        _ raw: UnsafeBufferPointer<UInt8>, cache: inout PlainDateCache
    ) -> Date? {
        let trimmed = trimWhitespace(raw)
        guard !trimmed.isEmpty else { return nil }

        // 1. ISO-8601 fast path (most Cursor exports use `YYYY-MM-DDTHH:MM:SS.sssZ`).
        if let parsed = DateParsing.iso8601(trimmed) { return parsed }

        // 2. Fast ASCII `yyyy-MM-dd HH:mm:ss` local timestamp without DateFormatter overhead.
        if trimmed.count == 19, trimmed[4] == 0x2D, trimmed[7] == 0x2D, trimmed[10] == 0x20,
            trimmed[13] == 0x3A, trimmed[16] == 0x3A
        {
            if let fast = parsePlainLocalDate(trimmed, cache: &cache) {
                return DateBounds.validated(fast)
            }
        }

        // 3. Epoch number (seconds or milliseconds).
        if let number = NumericText.double(trimmed), let epoch = DateParsing.epoch(number) {
            return epoch
        }

        // 4. Fallback to DateFormatter (handles DST boundary dates or unusual spacing).
        guard let text = String(bytes: trimmed, encoding: .utf8) else { return nil }
        return DateBounds.validated(cache.formatter().date(from: text))
    }

    private static func parsePlainLocalDate(
        _ bytes: UnsafeBufferPointer<UInt8>, cache: inout PlainDateCache
    ) -> Date? {
        func digit(_ i: Int) -> Int? {
            let b = bytes[i]
            guard b >= 0x30 && b <= 0x39 else { return nil }
            return Int(b - 0x30)
        }
        guard let y0 = digit(0), let y1 = digit(1), let y2 = digit(2), let y3 = digit(3),
            let m0 = digit(5), let m1 = digit(6),
            let d0 = digit(8), let d1 = digit(9),
            let h0 = digit(11), let h1 = digit(12),
            let min0 = digit(14), let min1 = digit(15),
            let s0 = digit(17), let s1 = digit(18)
        else { return nil }

        let year = y0 * 1_000 + y1 * 100 + y2 * 10 + y3
        let month = m0 * 10 + m1
        let day = d0 * 10 + d1
        let hour = h0 * 10 + h1
        let minute = min0 * 10 + min1
        let second = s0 * 10 + s1

        guard (1...12).contains(month),
            (1...DateParsing.daysInMonth(year: year, month: month)).contains(day),
            (0...23).contains(hour), (0...59).contains(minute), (0...59).contains(second)
        else { return nil }

        let days = DateParsing.daysFromCivil(year: year, month: month, day: day)
        let wallSeconds = Double(days * 86_400 + hour * 3_600 + minute * 60 + second)
        let candidate = wallSeconds - Double(cache.safeOffset)
        if candidate >= cache.safeStart && candidate <= cache.safeEnd {
            return Date(timeIntervalSince1970: candidate)
        }
        return nil
    }

    private static func tokens(in row: CSVRecords.RowView, indices: [Int]) -> Int64? {
        var total: Int64 = 0
        for index in indices {
            guard let value = integer(row.fieldBytes(at: index)) else { return nil }
            let (sum, overflow) = total.addingReportingOverflow(value)
            guard !overflow else { return nil }
            total = sum
        }
        return total
    }

    /// A non-negative integer, with optional thousands separators in strict groups of three.
    /// An empty field is zero. Parses UTF-8 bytes directly without intermediate allocations.
    static func integer(_ field: String) -> Int64? {
        var text = field
        return text.withUTF8 { integer($0) }
    }

    static func integer(_ raw: UnsafeBufferPointer<UInt8>) -> Int64? {
        let bytes = trimWhitespace(raw)
        if bytes.isEmpty { return 0 }

        var value: Int64 = 0
        var hasComma = false
        var groupDigits = 0
        for byte in bytes {
            if byte >= 0x30, byte <= 0x39 {
                let digit = Int64(byte - 0x30)
                let (multiplied, mOverflow) = value.multipliedReportingOverflow(by: 10)
                guard !mOverflow else { return nil }
                let (sum, aOverflow) = multiplied.addingReportingOverflow(digit)
                guard !aOverflow else { return nil }
                value = sum
                groupDigits += 1
            } else if byte == 0x2C {
                if !hasComma {
                    guard groupDigits >= 1, groupDigits <= 3 else { return nil }
                    hasComma = true
                } else {
                    guard groupDigits == 3 else { return nil }
                }
                groupDigits = 0
            } else {
                return nil
            }
        }
        if hasComma {
            guard groupDigits == 3 else { return nil }
        } else {
            guard groupDigits > 0 else { return nil }
        }
        return value
    }

    private static func trimWhitespace(
        _ bytes: UnsafeBufferPointer<UInt8>
    ) -> UnsafeBufferPointer<UInt8> {
        guard let base = bytes.baseAddress else { return bytes }
        var start = 0
        var end = bytes.count
        while start < end && isWhitespace(bytes[start]) { start += 1 }
        while end > start && isWhitespace(bytes[end - 1]) { end -= 1 }
        return UnsafeBufferPointer(start: base + start, count: end - start)
    }

    private static func isWhitespace(_ byte: UInt8) -> Bool {
        byte == 0x20 || byte == 0x09 || byte == 0x0A || byte == 0x0D
    }

    private static func precomputedDayBounds(
        from start: Date, through now: Date, calendar: Calendar
    ) -> [(start: Date, end: Date)] {
        var bounds: [(start: Date, end: Date)] = []
        var dayStart = start
        for _ in 0..<8 where dayStart <= now {
            guard let nextDay = calendar.date(byAdding: .day, value: 1, to: dayStart) else { break }
            bounds.append((start: dayStart, end: nextDay))
            dayStart = nextDay
        }
        return bounds
    }

    private static func dayStart(
        for date: Date, bounds: [(start: Date, end: Date)], lastIndex: inout Int, calendar: Calendar
    ) -> Date {
        if !bounds.isEmpty {
            let cached = bounds[lastIndex]
            if date >= cached.start, date < cached.end { return cached.start }
            for index in bounds.indices.reversed() {
                let bound = bounds[index]
                if date >= bound.start, date < bound.end {
                    lastIndex = index
                    return bound.start
                }
            }
        }
        return calendar.startOfDay(for: date)
    }
}
