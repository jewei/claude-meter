/// Strict decimal parsing for provider text. Rejects hex, exponents written as words, and
/// whitespace, which `Double(_:)` would accept in some forms.
public enum NumericText {
    public static func double(_ text: String) -> Double? {
        guard isStrictDecimal(text.utf8), let value = Double(text), value.isFinite else {
            return nil
        }
        return value
    }

    /// Parses a strict decimal number directly from UTF-8 bytes without regex overhead.
    public static func double(_ bytes: UnsafeBufferPointer<UInt8>) -> Double? {
        guard isStrictDecimal(bytes),
            let value = Double(String(decoding: bytes, as: UTF8.self)), value.isFinite
        else { return nil }
        return value
    }

    /// Matches `^-?[0-9]+(\.[0-9]+)?([eE][+-]?[0-9]+)?$` in a single linear pass.
    private static func isStrictDecimal<C: Collection>(_ bytes: C) -> Bool
    where C.Element == UInt8 {
        var index = bytes.startIndex
        let end = bytes.endIndex
        guard index < end else { return false }

        if bytes[index] == 0x2D {  // '-'
            index = bytes.index(after: index)
            guard index < end else { return false }
        }

        // Integer digits: at least one.
        let intStart = index
        while index < end, bytes[index] >= 0x30, bytes[index] <= 0x39 {
            index = bytes.index(after: index)
        }
        guard index != intStart else { return false }

        // Optional fractional part: '.' followed by at least one digit.
        if index < end, bytes[index] == 0x2E {
            index = bytes.index(after: index)
            let fracStart = index
            while index < end, bytes[index] >= 0x30, bytes[index] <= 0x39 {
                index = bytes.index(after: index)
            }
            guard index != fracStart else { return false }
        }

        // Optional exponent part: [eE][+-]?[0-9]+
        if index < end, bytes[index] == 0x65 || bytes[index] == 0x45 {
            index = bytes.index(after: index)
            if index < end, bytes[index] == 0x2B || bytes[index] == 0x2D {
                index = bytes.index(after: index)
            }
            let expStart = index
            while index < end, bytes[index] >= 0x30, bytes[index] <= 0x39 {
                index = bytes.index(after: index)
            }
            guard index != expStart else { return false }
        }

        return index == end
    }
}
