import Foundation

/// Splits CSV bytes into rows of fields, with RFC 4180 quoting and bounds on every row.
///
/// - A leading UTF-8 byte order mark is skipped.
/// - `,` ends a field. LF, CR, or CR LF ends a row.
/// - A `"` opens a quoted field only at the start of the field. Inside quotes, `""` is one
///   quote, and commas and line breaks are data.
/// - Rows with one empty field (blank lines) are skipped.
/// - Text after a closing quote, a quote inside an unquoted field, an unterminated quote,
///   invalid UTF-8, a field above ``maxFieldBytes``, or a row above ``maxFields`` is malformed.
enum CSVRecords {
    struct MalformedError: Error, Equatable {}

    /// A zero-allocation view over one parsed CSV row's fields.
    struct RowView {
        enum Span {
            case input(Range<Int>)
            case scratch(Range<Int>)
        }

        fileprivate let input: UnsafeBufferPointer<UInt8>
        fileprivate let scratch: UnsafeBufferPointer<UInt8>
        fileprivate let spans: [Span]

        var count: Int { spans.count }

        func fieldBytes(at index: Int) -> UnsafeBufferPointer<UInt8> {
            switch spans[index] {
            case .input(let range):
                guard let base = input.baseAddress, !range.isEmpty else {
                    return UnsafeBufferPointer(start: nil, count: 0)
                }
                return UnsafeBufferPointer(start: base + range.lowerBound, count: range.count)
            case .scratch(let range):
                guard let base = scratch.baseAddress, !range.isEmpty else {
                    return UnsafeBufferPointer(start: nil, count: 0)
                }
                return UnsafeBufferPointer(start: base + range.lowerBound, count: range.count)
            }
        }

        func string(at index: Int) -> String {
            let bytes = fieldBytes(at: index)
            guard !bytes.isEmpty else { return "" }
            return String(decoding: bytes, as: UTF8.self)
        }
    }

    static let maxFieldBytes = 32 * 1024
    static let maxFields = 100
    /// Cancellation is checked once per this many bytes.
    static let cancellationInterval = 64 * 1024

    /// Calls `consume` for each row as `[String]` until it returns false.
    static func read(_ data: Data, _ consume: ([String]) throws -> Bool) throws {
        try readSlices(data) { row in
            var strings: [String] = []
            strings.reserveCapacity(row.count)
            for i in 0..<row.count {
                strings.append(row.string(at: i))
            }
            return try consume(strings)
        }
    }

    /// Calls `consume` for each row with zero-copy byte slices until it returns false.
    /// Throws ``MalformedError`` or `CancellationError`, or what `consume` throws.
    static func readSlices(_ data: Data, _ consume: (RowView) throws -> Bool) throws {
        try data.withUnsafeBytes { raw in
            let bytes = raw.bindMemory(to: UInt8.self)
            let count = bytes.count
            var index =
                count >= 3 && bytes[0] == 0xEF && bytes[1] == 0xBB && bytes[2] == 0xBF ? 3 : 0
            var nextCheck = index + cancellationInterval
            var spans: [RowView.Span] = []
            spans.reserveCapacity(16)
            var scratch: [UInt8] = []

            let quote = UInt8(ascii: "\"")
            let comma = UInt8(ascii: ",")
            let lf = UInt8(ascii: "\n")
            let cr = UInt8(ascii: "\r")

            func emitRow() throws -> Bool {
                defer {
                    spans.removeAll(keepingCapacity: true)
                    if !scratch.isEmpty { scratch.removeAll(keepingCapacity: true) }
                }
                if spans.count == 1 {
                    let isEmpty: Bool =
                        switch spans[0] {
                        case .input(let r): r.isEmpty
                        case .scratch(let r): r.isEmpty
                        }
                    if isEmpty { return true }
                }
                return try scratch.withUnsafeBufferPointer { scratchBuf in
                    try consume(RowView(input: bytes, scratch: scratchBuf, spans: spans))
                }
            }

            while index < count {
                if index >= nextCheck {
                    try Task.checkCancellation()
                    nextCheck = index + cancellationInterval
                }
                var fieldClosedByComma = false
                // Parse one field
                if bytes[index] == quote {
                    index += 1
                    let contentStart = index
                    var hasEscapedQuote = false
                    var nonASCII = false
                    var scratchStart = 0
                    var fieldLen = 0
                    var terminated = false
                    while index < count {
                        if index >= nextCheck {
                            try Task.checkCancellation()
                            nextCheck = index + cancellationInterval
                        }
                        let b = bytes[index]
                        if b == quote {
                            if index + 1 < count && bytes[index + 1] == quote {
                                if !hasEscapedQuote {
                                    hasEscapedQuote = true
                                    scratchStart = scratch.count
                                    if index > contentStart {
                                        scratch.append(
                                            contentsOf: UnsafeBufferPointer(
                                                rebasing: bytes[contentStart..<index]))
                                    }
                                }
                                fieldLen += 1
                                guard fieldLen <= maxFieldBytes else { throw MalformedError() }
                                scratch.append(quote)
                                index += 2
                                continue
                            }
                            index += 1
                            terminated = true
                            break
                        }
                        fieldLen += 1
                        guard fieldLen <= maxFieldBytes else { throw MalformedError() }
                        if b >= 0x80 { nonASCII = true }
                        if hasEscapedQuote { scratch.append(b) }
                        index += 1
                    }
                    guard terminated else { throw MalformedError() }
                    let span: RowView.Span
                    if hasEscapedQuote {
                        let range = scratchStart..<scratch.count
                        if nonASCII {
                            let valid = scratch.withUnsafeBufferPointer { buf in
                                isValidUTF8(
                                    UnsafeBufferPointer(rebasing: buf[range]))
                            }
                            guard valid else { throw MalformedError() }
                        }
                        span = .scratch(range)
                    } else {
                        let range = contentStart..<(index - 1)
                        if nonASCII {
                            guard
                                isValidUTF8(
                                    UnsafeBufferPointer(rebasing: bytes[range]))
                            else { throw MalformedError() }
                        }
                        span = .input(range)
                    }
                    spans.append(span)
                    guard spans.count <= maxFields else { throw MalformedError() }

                    // Must be followed by comma, CR, LF, or EOF.
                    if index < count {
                        let next = bytes[index]
                        if next == comma {
                            index += 1
                            fieldClosedByComma = true
                        } else if next == lf {
                            index += 1
                            guard try emitRow() else { return }
                        } else if next == cr {
                            index += 1
                            if index < count && bytes[index] == lf { index += 1 }
                            guard try emitRow() else { return }
                        } else {
                            throw MalformedError()
                        }
                    } else {
                        guard try emitRow() else { return }
                    }
                } else {
                    // Unquoted field fast path.
                    let fieldStart = index
                    var nonASCII = false
                    while index < count {
                        let b = bytes[index]
                        if b == comma || b == lf || b == cr { break }
                        if b == quote { throw MalformedError() }
                        if b >= 0x80 { nonASCII = true }
                        index += 1
                        guard index - fieldStart <= maxFieldBytes else { throw MalformedError() }
                    }
                    let range = fieldStart..<index
                    if nonASCII {
                        guard
                            isValidUTF8(
                                UnsafeBufferPointer(rebasing: bytes[range]))
                        else { throw MalformedError() }
                    }
                    spans.append(.input(range))
                    guard spans.count <= maxFields else { throw MalformedError() }

                    if index < count {
                        let delim = bytes[index]
                        if delim == comma {
                            index += 1
                            fieldClosedByComma = true
                        } else if delim == lf {
                            index += 1
                            guard try emitRow() else { return }
                        } else {
                            // CR
                            index += 1
                            if index < count && bytes[index] == lf { index += 1 }
                            guard try emitRow() else { return }
                        }
                    } else {
                        guard try emitRow() else { return }
                    }
                }
                if fieldClosedByComma && index == count {
                    // Trailing comma at EOF produces a final empty field in this row.
                    spans.append(.input(count..<count))
                    guard spans.count <= maxFields else { throw MalformedError() }
                    _ = try emitRow()
                }
            }
        }
    }

    private static func isValidUTF8(_ bytes: UnsafeBufferPointer<UInt8>) -> Bool {
        var i = 0
        let n = bytes.count
        while i < n {
            let b0 = bytes[i]
            if b0 < 0x80 {
                i += 1
            } else if b0 >= 0xC2 && b0 <= 0xDF {
                guard i + 1 < n, (bytes[i + 1] & 0xC0) == 0x80 else { return false }
                i += 2
            } else if b0 >= 0xE0 && b0 <= 0xEF {
                guard i + 2 < n else { return false }
                let b1 = bytes[i + 1]
                let b2 = bytes[i + 2]
                guard (b1 & 0xC0) == 0x80, (b2 & 0xC0) == 0x80 else { return false }
                if b0 == 0xE0 && b1 < 0xA0 { return false }
                if b0 == 0xED && b1 >= 0xA0 { return false }
                i += 3
            } else if b0 >= 0xF0 && b0 <= 0xF4 {
                guard i + 3 < n else { return false }
                let b1 = bytes[i + 1]
                let b2 = bytes[i + 2]
                let b3 = bytes[i + 3]
                guard (b1 & 0xC0) == 0x80, (b2 & 0xC0) == 0x80, (b3 & 0xC0) == 0x80 else {
                    return false
                }
                if b0 == 0xF0 && b1 < 0x90 { return false }
                if b0 == 0xF4 && b1 >= 0x90 { return false }
                i += 4
            } else {
                return false
            }
        }
        return true
    }
}
