import Darwin
import Foundation

/// Single-pass streaming UTF-8 JSON object validator and field extractor for JSONL history files.
///
/// Every line in a history file must be one valid RFC 8259 JSON object (`docs/token-history.md`),
/// even when the line is ignored. `JSONLineScanner` validates every byte of the line in one linear
/// pass without building an intermediate DOM or allocating for skipped fields or ignored lines.
public struct JSONLineScanner {
    /// A scanned JSON string token inside the line buffer.
    public struct StringSlice {
        let start: Int
        let end: Int
        let hasEscape: Bool

        /// True when the decoded string equals an ASCII literal without allocating.
        public func equals(_ literal: StaticString, in scanner: JSONLineScanner) -> Bool {
            if !hasEscape {
                let len = end - start
                guard len == literal.utf8CodeUnitCount else { return false }
                guard len > 0 else { return true }
                guard let base = scanner.bytes.baseAddress else { return false }
                return memcmp(base + start, literal.utf8Start, len) == 0
            }
            guard let decoded = scanner.decodeString(self) else { return false }
            return decoded.utf8.elementsEqual(
                UnsafeBufferPointer(start: literal.utf8Start, count: literal.utf8CodeUnitCount))
        }
    }

    private static let maxDepth = 512

    fileprivate let bytes: UnsafeBufferPointer<UInt8>
    private var index = 0
    private var depth = 0

    public init(_ bytes: UnsafeBufferPointer<UInt8>) {
        self.bytes = bytes
    }

    /// Validates that the entire buffer is a single JSON object and invokes `onField` for each
    /// top-level key. `onField` must consume or skip the field's value and return true to continue.
    public mutating func parseRootObject(
        _ onField: (StringSlice, inout JSONLineScanner) -> Bool
    ) -> Bool {
        skipWhitespace()
        guard readObject(onField) else { return false }
        skipWhitespace()
        return index == bytes.count
    }

    /// Parses a JSON object at the current position, invoking `onField` for each key-value pair.
    public mutating func readObject(
        _ onField: (StringSlice, inout JSONLineScanner) -> Bool
    ) -> Bool {
        guard index < bytes.count, bytes[index] == 0x7B else { return false }  // '{'
        depth += 1
        guard depth <= Self.maxDepth else { return false }
        index += 1
        skipWhitespace()
        if index < bytes.count, bytes[index] == 0x7D {  // '}'
            index += 1
            depth -= 1
            return true
        }
        while true {
            guard let key = scanStringSlice() else { return false }
            skipWhitespace()
            guard index < bytes.count, bytes[index] == 0x3A else { return false }  // ':'
            index += 1
            skipWhitespace()
            guard onField(key, &self) else { return false }
            skipWhitespace()
            guard index < bytes.count else { return false }
            let sep = bytes[index]
            if sep == 0x2C {  // ','
                index += 1
                skipWhitespace()
                continue
            }
            if sep == 0x7D {  // '}'
                index += 1
                depth -= 1
                return true
            }
            return false
        }
    }

    /// Validates and skips any JSON value with zero heap allocations.
    public mutating func skipValue() -> Bool {
        skipWhitespace()
        guard index < bytes.count else { return false }
        switch bytes[index] {
        case 0x22:  // '"'
            return scanStringSlice() != nil
        case 0x7B:  // '{'
            return readObject { _, scanner in scanner.skipValue() }
        case 0x5B:  // '['
            return skipArray()
        case 0x74:  // 't'
            return consumeLiteral(0x74, 0x72, 0x75, 0x65)
        case 0x66:  // 'f'
            return consumeLiteral(0x66, 0x61, 0x6C, 0x73, 0x65)
        case 0x6E:  // 'n'
            return consumeLiteral(0x6E, 0x75, 0x6C, 0x6C)
        case 0x2D, 0x30...0x39:
            return scanNumberRange() != nil
        default:
            return false
        }
    }

    /// True if the next value is `null`, consuming it when true.
    public mutating func consumeNull() -> Bool {
        skipWhitespace()
        guard index + 4 <= bytes.count,
            bytes[index] == 0x6E, bytes[index + 1] == 0x75,
            bytes[index + 2] == 0x6C, bytes[index + 3] == 0x6C
        else { return false }
        index += 4
        return true
    }

    /// True if the next token starts a JSON object `{`.
    public var isNextObject: Bool {
        index < bytes.count && bytes[index] == 0x7B
    }

    /// Reads a JSON string value as a slice if the next value is a string; otherwise skips the
    /// value and returns nil. Returns false only on malformed JSON.
    public mutating func readLenientStringSlice(_ out: inout StringSlice?) -> Bool {
        skipWhitespace()
        guard index < bytes.count else { return false }
        if bytes[index] == 0x22 {
            guard let slice = scanStringSlice() else { return false }
            out = slice
            return true
        }
        out = nil
        return skipValue()
    }

    /// Reads a `String` leniently (nil if null or non-string). Returns false only on invalid JSON.
    public mutating func readLenientString(_ out: inout String?) -> Bool {
        var slice: StringSlice?
        guard readLenientStringSlice(&slice) else { return false }
        if let slice {
            guard let decoded = decodeString(slice) else { return false }
            out = decoded
        } else {
            out = nil
        }
        return true
    }

    /// Reads a ``HistoryJSON/Text`` leniently: nil for `null`, `.init(value: nil)` for non-string
    /// or empty/overlong string. Returns false only on malformed JSON.
    public mutating func readLenientText(_ out: inout HistoryJSON.Text?) -> Bool {
        skipWhitespace()
        guard index < bytes.count else { return false }
        if consumeNull() {
            out = nil
            return true
        }
        if bytes[index] == 0x22 {
            guard let slice = scanStringSlice() else { return false }
            let rawLen = slice.end - slice.start
            if rawLen == 0 || (!slice.hasEscape && rawLen > HistoryJSON.Text.maxBytes) {
                out = HistoryJSON.Text(value: nil)
                return true
            }
            guard let decoded = decodeString(slice) else { return false }
            if !decoded.isEmpty, decoded.utf8.count <= HistoryJSON.Text.maxBytes {
                out = HistoryJSON.Text(value: decoded)
            } else {
                out = HistoryJSON.Text(value: nil)
            }
            return true
        }
        guard skipValue() else { return false }
        out = HistoryJSON.Text(value: nil)
        return true
    }

    /// Reads a ``HistoryJSON/Count`` leniently without allocating strings or throwing errors.
    /// Returns false only on malformed JSON.
    public mutating func readLenientCount(_ out: inout HistoryJSON.Count?) -> Bool {
        skipWhitespace()
        guard index < bytes.count else { return false }
        if consumeNull() {
            out = nil
            return true
        }
        let b = bytes[index]
        if b == 0x2D || (b >= 0x30 && b <= 0x39) {
            guard let range = scanNumberRange() else { return false }
            out = HistoryJSON.Count(value: parseCountNumber(range))
            return true
        }
        if b == 0x22 {
            guard let slice = scanStringSlice() else { return false }
            out = HistoryJSON.Count(value: parseCountString(slice))
            return true
        }
        guard skipValue() else { return false }
        out = HistoryJSON.Count(value: nil)
        return true
    }

    /// Reads a ``HistoryJSON/Timestamp`` leniently directly from UTF-8 bytes.
    /// Returns false only on malformed JSON.
    public mutating func readLenientTimestamp(_ out: inout HistoryJSON.Timestamp?) -> Bool {
        skipWhitespace()
        guard index < bytes.count else { return false }
        if consumeNull() {
            out = nil
            return true
        }
        let b = bytes[index]
        if b == 0x22 {
            guard let slice = scanStringSlice() else { return false }
            let date: Date?
            if !slice.hasEscape {
                let sub = subBuffer(slice.start..<slice.end)
                date =
                    DateParsing.iso8601(sub) ?? NumericText.double(sub).flatMap(DateParsing.epoch)
            } else if let text = decodeString(slice) {
                date =
                    DateParsing.iso8601(text) ?? NumericText.double(text).flatMap(DateParsing.epoch)
            } else {
                return false
            }
            out = HistoryJSON.Timestamp(date: date)
            return true
        }
        if b == 0x2D || (b >= 0x30 && b <= 0x39) {
            guard let range = scanNumberRange() else { return false }
            let value = parseDouble(range)
            out = HistoryJSON.Timestamp(date: value.flatMap(DateParsing.epoch))
            return true
        }
        guard skipValue() else { return false }
        out = HistoryJSON.Timestamp(date: nil)
        return true
    }

    /// Reads a ``HistoryJSON/Number`` leniently directly from UTF-8 bytes.
    /// Returns false only on malformed JSON.
    public mutating func readLenientNumber(_ out: inout HistoryJSON.Number?) -> Bool {
        skipWhitespace()
        guard index < bytes.count else { return false }
        if consumeNull() {
            out = nil
            return true
        }
        let b = bytes[index]
        if b == 0x2D || (b >= 0x30 && b <= 0x39) {
            guard let range = scanNumberRange() else { return false }
            out = HistoryJSON.Number(value: parseDouble(range))
            return true
        }
        if b == 0x22 {
            guard let slice = scanStringSlice() else { return false }
            let val: Double?
            if !slice.hasEscape {
                val = NumericText.double(subBuffer(slice.start..<slice.end))
            } else if let text = decodeString(slice) {
                val = NumericText.double(text)
            } else {
                return false
            }
            out = HistoryJSON.Number(value: val)
            return true
        }
        guard skipValue() else { return false }
        out = HistoryJSON.Number(value: nil)
        return true
    }

    /// Decodes a previously scanned string slice into a Swift `String`.
    public func decodeString(_ slice: StringSlice) -> String? {
        guard slice.start <= slice.end else { return nil }
        if !slice.hasEscape {
            if slice.start == slice.end { return "" }
            return String(decoding: subBuffer(slice.start..<slice.end), as: UTF8.self)
        }
        var output: [UInt8] = []
        output.reserveCapacity(slice.end - slice.start)
        var i = slice.start
        while i < slice.end {
            let b = bytes[i]
            if b != 0x5C {  // '\\'
                output.append(b)
                i += 1
                continue
            }
            i += 1
            guard i < slice.end else { return nil }
            switch bytes[i] {
            case 0x22:
                output.append(0x22)
                i += 1
            case 0x5C:
                output.append(0x5C)
                i += 1
            case 0x2F:
                output.append(0x2F)
                i += 1
            case 0x62:
                output.append(0x08)
                i += 1
            case 0x66:
                output.append(0x0C)
                i += 1
            case 0x6E:
                output.append(0x0A)
                i += 1
            case 0x72:
                output.append(0x0D)
                i += 1
            case 0x74:
                output.append(0x09)
                i += 1
            case 0x75:
                i += 1
                guard let u1 = parseHex4(at: i, limit: slice.end) else { return nil }
                i += 4
                let scalar: Unicode.Scalar
                if (0xD800...0xDBFF).contains(u1) {
                    guard i + 6 <= slice.end, bytes[i] == 0x5C, bytes[i + 1] == 0x75,
                        let u2 = parseHex4(at: i + 2, limit: slice.end),
                        (0xDC00...0xDFFF).contains(u2)
                    else { return nil }
                    i += 6
                    let cp = 0x10000 + ((UInt32(u1) - 0xD800) << 10) + (UInt32(u2) - 0xDC00)
                    guard let s = Unicode.Scalar(cp) else { return nil }
                    scalar = s
                } else if (0xDC00...0xDFFF).contains(u1) {
                    return nil
                } else {
                    guard let s = Unicode.Scalar(UInt32(u1)) else { return nil }
                    scalar = s
                }
                for unit in scalar.utf8 { output.append(unit) }
            default:
                return nil
            }
        }
        return String(decoding: output, as: UTF8.self)
    }

    // MARK: - Low-level scanners

    private mutating func skipWhitespace() {
        while index < bytes.count {
            let b = bytes[index]
            if b == 0x20 || b == 0x09 || b == 0x0A || b == 0x0D {
                index += 1
            } else {
                break
            }
        }
    }

    private mutating func skipArray() -> Bool {
        depth += 1
        guard depth <= Self.maxDepth else { return false }
        index += 1  // '['
        skipWhitespace()
        if index < bytes.count, bytes[index] == 0x5D {  // ']'
            index += 1
            depth -= 1
            return true
        }
        while true {
            guard skipValue() else { return false }
            skipWhitespace()
            guard index < bytes.count else { return false }
            let sep = bytes[index]
            if sep == 0x2C {  // ','
                index += 1
                skipWhitespace()
                continue
            }
            if sep == 0x5D {  // ']'
                index += 1
                depth -= 1
                return true
            }
            return false
        }
    }

    private mutating func consumeLiteral(_ a: UInt8, _ b: UInt8, _ c: UInt8, _ d: UInt8) -> Bool {
        guard index + 4 <= bytes.count,
            bytes[index] == a, bytes[index + 1] == b,
            bytes[index + 2] == c, bytes[index + 3] == d
        else { return false }
        index += 4
        return true
    }

    private mutating func consumeLiteral(
        _ a: UInt8, _ b: UInt8, _ c: UInt8, _ d: UInt8, _ e: UInt8
    ) -> Bool {
        guard index + 5 <= bytes.count,
            bytes[index] == a, bytes[index + 1] == b,
            bytes[index + 2] == c, bytes[index + 3] == d,
            bytes[index + 4] == e
        else { return false }
        index += 5
        return true
    }

    private mutating func scanStringSlice() -> StringSlice? {
        guard index < bytes.count, bytes[index] == 0x22 else { return nil }
        index += 1
        let start = index
        var hasEscape = false
        let count = bytes.count
        while index < count {
            let b = bytes[index]
            if b == 0x22 {  // '"'
                let end = index
                index += 1
                return StringSlice(start: start, end: end, hasEscape: hasEscape)
            }
            if b == 0x5C {  // '\\'
                hasEscape = true
                index += 1
                guard index < count else { return nil }
                let esc = bytes[index]
                switch esc {
                case 0x22, 0x5C, 0x2F, 0x62, 0x66, 0x6E, 0x72, 0x74:
                    index += 1
                case 0x75:  // 'u'
                    index += 1
                    guard let u1 = parseHex4(at: index, limit: count) else { return nil }
                    index += 4
                    if (0xD800...0xDBFF).contains(u1) {
                        guard index + 6 <= count, bytes[index] == 0x5C, bytes[index + 1] == 0x75,
                            let u2 = parseHex4(at: index + 2, limit: count),
                            (0xDC00...0xDFFF).contains(u2)
                        else { return nil }
                        index += 6
                    } else if (0xDC00...0xDFFF).contains(u1) {
                        return nil
                    }
                default:
                    return nil
                }
                continue
            }
            if b < 0x20 { return nil }
            if b < 0x80 {
                index += 1
                continue
            }
            // Validate multi-byte UTF-8 sequence.
            guard advanceUTF8() else { return nil }
        }
        return nil
    }

    private mutating func advanceUTF8() -> Bool {
        let b0 = bytes[index]
        let count = bytes.count
        if b0 >= 0xC2 && b0 <= 0xDF {
            guard index + 1 < count, (bytes[index + 1] & 0xC0) == 0x80 else { return false }
            index += 2
            return true
        }
        if b0 >= 0xE0 && b0 <= 0xEF {
            guard index + 2 < count else { return false }
            let b1 = bytes[index + 1]
            let b2 = bytes[index + 2]
            guard (b1 & 0xC0) == 0x80, (b2 & 0xC0) == 0x80 else { return false }
            if b0 == 0xE0 && b1 < 0xA0 { return false }
            if b0 == 0xED && b1 >= 0xA0 { return false }  // UTF-16 surrogates
            index += 3
            return true
        }
        if b0 >= 0xF0 && b0 <= 0xF4 {
            guard index + 3 < count else { return false }
            let b1 = bytes[index + 1]
            let b2 = bytes[index + 2]
            let b3 = bytes[index + 3]
            guard (b1 & 0xC0) == 0x80, (b2 & 0xC0) == 0x80, (b3 & 0xC0) == 0x80 else {
                return false
            }
            if b0 == 0xF0 && b1 < 0x90 { return false }
            if b0 == 0xF4 && b1 >= 0x90 { return false }
            index += 4
            return true
        }
        return false
    }

    private mutating func scanNumberRange() -> Range<Int>? {
        let start = index
        let count = bytes.count
        if index < count, bytes[index] == 0x2D { index += 1 }
        guard index < count else { return nil }
        if bytes[index] == 0x30 {
            index += 1
        } else if bytes[index] >= 0x31 && bytes[index] <= 0x39 {
            index += 1
            while index < count, bytes[index] >= 0x30 && bytes[index] <= 0x39 { index += 1 }
        } else {
            return nil
        }
        if index < count, bytes[index] == 0x2E {
            index += 1
            let fracStart = index
            while index < count, bytes[index] >= 0x30 && bytes[index] <= 0x39 { index += 1 }
            guard index > fracStart else { return nil }
        }
        if index < count, bytes[index] == 0x65 || bytes[index] == 0x45 {
            index += 1
            if index < count, bytes[index] == 0x2B || bytes[index] == 0x2D { index += 1 }
            let expStart = index
            while index < count, bytes[index] >= 0x30 && bytes[index] <= 0x39 { index += 1 }
            guard index > expStart else { return nil }
        }
        return start..<index
    }

    private func parseHex4(at start: Int, limit: Int) -> UInt16? {
        guard start + 4 <= limit else { return nil }
        var value: UInt16 = 0
        for i in start..<(start + 4) {
            let b = bytes[i]
            let digit: UInt16
            if b >= 0x30 && b <= 0x39 {
                digit = UInt16(b - 0x30)
            } else if b >= 0x41 && b <= 0x46 {
                digit = UInt16(b - 0x41 + 10)
            } else if b >= 0x61 && b <= 0x66 {
                digit = UInt16(b - 0x61 + 10)
            } else {
                return nil
            }
            value = (value << 4) | digit
        }
        return value
    }

    private func parseCountNumber(_ range: Range<Int>) -> Int64? {
        guard range.lowerBound < range.upperBound else { return nil }
        if bytes[range.lowerBound] == 0x2D { return nil }
        var value: Int64 = 0
        var hasFloat = false
        for i in range {
            let b = bytes[i]
            if b >= 0x30 && b <= 0x39 {
                let (m, mo) = value.multipliedReportingOverflow(by: 10)
                if mo { return nil }
                let (s, so) = m.addingReportingOverflow(Int64(b - 0x30))
                if so { return nil }
                value = s
            } else {
                hasFloat = true
                break
            }
        }
        if !hasFloat { return value }
        // Accept exact whole numbers such as `1.0` matching `JSONDecoder.decode(Int64.self)`.
        guard let d = parseDouble(range), d >= 0, let exact = Int64(exactly: d) else { return nil }
        return exact
    }

    private func parseCountString(_ slice: StringSlice) -> Int64? {
        if !slice.hasEscape {
            guard slice.start < slice.end else { return nil }
            var value: Int64 = 0
            for i in slice.start..<slice.end {
                let b = bytes[i]
                guard b >= 0x30 && b <= 0x39 else { return nil }
                let (m, mo) = value.multipliedReportingOverflow(by: 10)
                if mo { return nil }
                let (s, so) = m.addingReportingOverflow(Int64(b - 0x30))
                if so { return nil }
                value = s
            }
            return value
        }
        guard let text = decodeString(slice), !text.isEmpty,
            text.utf8.allSatisfy({ $0 >= 0x30 && $0 <= 0x39 })
        else { return nil }
        return Int64(text)
    }

    private func parseDouble(_ range: Range<Int>) -> Double? {
        guard let text = String(bytes: subBuffer(range), encoding: .utf8),
            let d = Double(text), d.isFinite
        else { return nil }
        return d
    }

    private func subBuffer(_ range: Range<Int>) -> UnsafeBufferPointer<UInt8> {
        guard let base = bytes.baseAddress else {
            return UnsafeBufferPointer(start: nil, count: 0)
        }
        return UnsafeBufferPointer(start: base + range.lowerBound, count: range.count)
    }
}
