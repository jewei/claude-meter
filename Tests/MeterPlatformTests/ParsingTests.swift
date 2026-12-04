import Foundation
import MeterPlatform
import MeterTestSupport
import Testing

@Suite struct RetryAfterTests {
    @Test func acceptsDeltaSeconds() {
        #expect(RetryAfter.delay("120", now: .reference()) == 120)
        #expect(RetryAfter.delay(" 5 ", now: .reference()) == 5)
    }

    @Test func rejectsInvalidValues() {
        for value in ["0", "-5", "0x10", "1e3", "abc", "", nil] as [String?] {
            #expect(RetryAfter.delay(value, now: .reference()) == nil)
        }
    }

    @Test func acceptsFutureHTTPDates() {
        // 2026-10-04T12:00:00Z is the reference date.
        #expect(RetryAfter.delay("Sun, 04 Oct 2026 12:01:30 GMT", now: .reference()) == 90)
        #expect(RetryAfter.delay("Sun, 04 Oct 2026 11:59:00 GMT", now: .reference()) == nil)
    }

    @Test func clampsHugeValues() {
        for value in [
            "99999999999999999999999", String(repeating: "9", count: 400),
            "Fri, 31 Dec 9999 23:59:59 GMT",
        ] {
            #expect(RetryAfter.delay(value, now: .reference()) == RetryAfter.maximum)
        }
    }
}

@Suite struct JWTTests {
    @Test func readsExpiryAndNestedClaims() throws {
        let token = JWTFixture.token(
            expiresAt: .reference(60),
            extra: ["https://api.openai.com/auth": ["chatgpt_account_id": "acct"], "sub": "user"])
        let claims = try #require(JWTClaims(token: token))
        #expect(claims.expiresAt == .reference(60))
        #expect(claims.string("https://api.openai.com/auth", "chatgpt_account_id") == "acct")
        #expect(claims.string("sub") == "user")
        #expect(claims.string("missing") == nil)
    }

    @Test func ignoresNonNumericExpiry() throws {
        let claims = try #require(JWTClaims(token: JWTFixture.token(["exp": true])))
        #expect(claims.expiresAt == nil)
        let text = try #require(JWTClaims(token: JWTFixture.token(["exp": "1791115200"])))
        #expect(text.expiresAt == nil)
    }

    @Test func rejectsMalformedTokens() {
        #expect(JWTClaims(token: "not-a-token") == nil)
        #expect(JWTClaims(token: "a.b") == nil)
        #expect(JWTClaims(token: "a.%%%.c") == nil)
        #expect(JWTClaims(token: String(repeating: "a", count: 70_000)) == nil)
    }
}

@Suite struct DateParsingTests {
    @Test func parsesISO8601Variants() {
        let expected = Date(timeIntervalSince1970: 1_791_115_200)
        #expect(DateParsing.iso8601("2026-10-04T12:00:00Z") == expected)
        #expect(DateParsing.iso8601("2026-10-04T12:00:00.000Z") == expected)
        #expect(DateParsing.iso8601("2026-10-04T14:00:00+02:00") == expected)
        let micro = DateParsing.iso8601("2026-10-04T12:00:00.123456Z")
        #expect(micro.map { abs($0.timeIntervalSince(expected) - 0.123) < 0.001 } == true)
        #expect(DateParsing.iso8601("yesterday") == nil)
    }

    @Test func parsesEpochSecondsAndMilliseconds() {
        #expect(DateParsing.epoch(1_791_115_200) == .reference())
        #expect(DateParsing.epoch(1_791_115_200_000) == .reference())
        #expect(DateParsing.epoch(0) == nil)
        #expect(DateParsing.epoch(.infinity) == nil)
        #expect(DateParsing.date(.string("1791115200")) == .reference())
        #expect(DateParsing.date(.number(1_791_115_200)) == .reference())
        #expect(DateParsing.date(.bool(true)) == nil)
    }

    @Test func rejectsDatesOutsideTheBounds() {
        #expect(DateParsing.iso8601("3001-01-01T00:00:00Z") == nil)
    }

    @Test func rejectsTimesWithoutAZone() {
        #expect(DateParsing.iso8601("2026-10-04T12:00:00") == nil)
        #expect(DateParsing.iso8601("2026-10-04T12:00:00.5") == nil)
        #expect(DateParsing.iso8601("2026-10-04T12:00:00.123456") == nil)
        #expect(DateParsing.iso8601("2026-10-04T14:00:00.5+02:00") == .reference(0.5))
    }
}

@Suite struct JSONValueTests {
    @Test func decodesEveryKind() throws {
        let json = #"{"a":null,"b":true,"c":1.5,"d":"x","e":[1,"2"],"f":{"g":false}}"#
        let value = try JSONDecoder().decode(JSONValue.self, from: Data(json.utf8))
        #expect(
            value
                == .object([
                    "a": .null, "b": .bool(true), "c": .number(1.5), "d": .string("x"),
                    "e": .array([.number(1), .string("2")]), "f": .object(["g": .bool(false)]),
                ]))
        #expect(value["f"]?["g"]?.boolValue == false)
        #expect(value["d"]?.stringValue == "x")
        #expect(value["missing"] == nil)
        #expect(JSONValue.string("x")["key"] == nil)
    }

    @Test func readsNumbersFromNumbersAndDecimalText() {
        #expect(JSONValue.number(2.5).doubleValue == 2.5)
        #expect(JSONValue.string("9007199254740992").doubleValue == 9_007_199_254_740_992)
        #expect(JSONValue.string("0x10").doubleValue == nil)
        #expect(JSONValue.bool(true).doubleValue == nil)
        #expect(JSONValue.null.doubleValue == nil)
    }

    @Test func readsShapesTextAndWholeNumbers() {
        #expect(JSONValue.parse(Data("[1]".utf8))?.arrayValue == [.number(1)])
        #expect(JSONValue.parse(Data("not json".utf8)) == nil)
        #expect(JSONValue.object([:]).objectValue == [:])
        #expect(JSONValue.array([]).objectValue == nil)
        #expect(JSONValue.string("  plus \n").text == "plus")
        #expect(JSONValue.string("   ").text == nil)
        #expect(JSONValue.string("42").integerValue == 42)
        #expect(JSONValue.number(4.5).integerValue == nil)
    }

    /// Amounts stay exact: `112.4` is not `112.40000000000001`.
    @Test func readsExactAmountsAndCents() {
        #expect(JSONValue.number(112.4).decimalValue == Decimal(string: "112.4"))
        #expect(JSONValue.string("7.5").decimalValue == Decimal(string: "7.5"))
        #expect(JSONValue.string("1e2").decimalValue == 100)
        #expect(JSONValue.string("12 USD").decimalValue == nil)
        #expect(JSONValue.number(.infinity).decimalValue == nil)
        #expect(JSONValue.number(1240).dollarsFromCents == Decimal(string: "12.4"))
        #expect(JSONValue.string("1999").dollarsFromCents == Decimal(string: "19.99"))
        #expect(JSONValue.bool(true).dollarsFromCents == nil)
    }
}

@Suite struct Base64URLTests {
    @Test func decodesWithAndWithoutPadding() {
        #expect(Base64URL.decode("YQ") == Data("a".utf8))
        #expect(Base64URL.decode("YQ==") == Data("a".utf8))
        #expect(Base64URL.decode("YWI") == Data("ab".utf8))
        #expect(Base64URL.decode("YWI=") == Data("ab".utf8))
        // `-` and `_` replace `+` and `/`.
        #expect(Base64URL.decode("-_8") == Data([0xFB, 0xFF]))
    }

    @Test func rejectsInvalidText() {
        #expect(Base64URL.decode("Y") == nil)
        #expect(Base64URL.decode("Y$Q=") == nil)
    }
}

@Suite struct NumericTextTests {
    @Test func acceptsDecimalText() {
        #expect(NumericText.double("12") == 12)
        #expect(NumericText.double("-1.5") == -1.5)
        #expect(NumericText.double("1e3") == 1000)
    }

    @Test func rejectsOtherForms() {
        for text in ["0x10", " 1", "1 ", "inf", "nan", "", "1."] {
            #expect(NumericText.double(text) == nil)
        }
    }
}

@Suite struct DigestTests {
    @Test func hashesText() {
        #expect(
            Digest.sha256("abc")
                == "ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad")
    }

    @Test func separatesParts() {
        #expect(Digest.sha256(parts: ["ab", "c"]) != Digest.sha256(parts: ["a", "bc"]))
    }
}

@Suite struct KeyValueStoreTests {
    @Test func roundTripsCodableValues() {
        let store = MemoryStore()
        store.setValue(["a": 1], forKey: "numbers")
        #expect(store.value([String: Int].self, forKey: "numbers") == ["a": 1])
        store.setValue(nil as [String: Int]?, forKey: "numbers")
        #expect(store.data(forKey: "numbers") == nil)
    }

    @Test func invalidDataReadsAsMissing() {
        let store = MemoryStore(["bad": Data("{".utf8)])
        #expect(store.value([String: Int].self, forKey: "bad") == nil)
    }
}

@Suite struct JSONLineScannerTests {
    @Test func extractsStringsCountsNumbersTimestampsAndSkipsNestedValues() {
        let line =
            #"{"skip":[1,{"x":"a\"b\u0020\ud83d\ude00"},true,null,-3.5e+2],"name":"hi\n\t\\","count":42.0,"floatCount":1.5,"num":12.5,"ts":"2026-10-04T12:00:00Z"}"#
        var name: HistoryJSON.Text?
        var count: HistoryJSON.Count?
        var floatCount: HistoryJSON.Count?
        var number: HistoryJSON.Number?
        var timestamp: HistoryJSON.Timestamp?
        var copy = line
        let ok = copy.withUTF8 { bytes in
            var scanner = JSONLineScanner(bytes)
            return scanner.parseRootObject { key, scanner in
                if key.equals("name", in: scanner) {
                    return scanner.readLenientText(&name)
                }
                if key.equals("count", in: scanner) {
                    return scanner.readLenientCount(&count)
                }
                if key.equals("floatCount", in: scanner) {
                    return scanner.readLenientCount(&floatCount)
                }
                if key.equals("num", in: scanner) {
                    return scanner.readLenientNumber(&number)
                }
                if key.equals("ts", in: scanner) {
                    return scanner.readLenientTimestamp(&timestamp)
                }
                return scanner.skipValue()
            }
        }
        #expect(ok)
        #expect(name?.value == "hi\n\t\\")
        #expect(count?.value == 42)
        #expect(floatCount?.value == nil)
        #expect(number?.value == 12.5)
        #expect(timestamp?.date == .reference())
    }

    @Test func rejectsMalformedJSONAndTrailingGarbage() {
        for bad in [
            #"{"a":1} trailing"#,
            #"{"a":01}"#,
            #"{"a":1,}"#,
            #"{"a":"unterminated}"#,
            #"{"a":"\uD83D"}"#,
            #"[1,2,3]"#,
            "",
        ] {
            var copy = bad
            let ok = copy.withUTF8 { bytes in
                var scanner = JSONLineScanner(bytes)
                return scanner.parseRootObject { _, scanner in scanner.skipValue() }
            }
            #expect(!ok, "\(bad)")
        }
    }
}
