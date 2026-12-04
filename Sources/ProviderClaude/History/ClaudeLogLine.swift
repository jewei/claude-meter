import Foundation
import MeterPlatform

/// The fields of one Claude Code session line that history reads. The message content and
/// every other field are skipped, so no prompt or response text is kept.
struct ClaudeLogLine: Decodable {
    struct Message: Decodable {
        let id: HistoryJSON.Text?
        /// The API model ID, such as `claude-opus-5-5`. Prices the record.
        let model: HistoryJSON.Text?
        let usage: Usage?

        init(id: HistoryJSON.Text?, model: HistoryJSON.Text?, usage: Usage?) {
            self.id = id
            self.model = model
            self.usage = usage
        }

        init(from decoder: any Decoder) throws {
            let container = try decoder.container(keyedBy: Keys.self)
            id = container.lenient(.id)
            model = container.lenient(.model)
            usage = container.lenient(.usage)
        }

        private enum Keys: String, CodingKey {
            case id, model, usage
        }
    }

    struct Usage: Decodable {
        let input: HistoryJSON.Count?
        let output: HistoryJSON.Count?
        let cacheRead: HistoryJSON.Count?
        let cacheWrite: HistoryJSON.Count?
        let cacheWriteSplit: CacheWriteSplit?
        /// `standard` or `fast`. Fast mode multiplies the price.
        let speed: HistoryJSON.Text?

        init(
            input: HistoryJSON.Count?, output: HistoryJSON.Count?, cacheRead: HistoryJSON.Count?,
            cacheWrite: HistoryJSON.Count?, cacheWriteSplit: CacheWriteSplit?,
            speed: HistoryJSON.Text?
        ) {
            self.input = input
            self.output = output
            self.cacheRead = cacheRead
            self.cacheWrite = cacheWrite
            self.cacheWriteSplit = cacheWriteSplit
            self.speed = speed
        }

        init(from decoder: any Decoder) throws {
            let container = try decoder.container(keyedBy: Keys.self)
            input = container.lenient(.input)
            output = container.lenient(.output)
            cacheRead = container.lenient(.cacheRead)
            cacheWrite = container.lenient(.cacheWrite)
            cacheWriteSplit = container.lenient(.cacheWriteSplit)
            speed = container.lenient(.speed)
        }

        /// Cache writes by lifetime: (5 minutes, 1 hour). Without the split, every write is a
        /// 5-minute write. Nil when a count is invalid.
        var cacheWrites: (fiveMinutes: Int64, oneHour: Int64)? {
            if let split = cacheWriteSplit, split.isPresent {
                guard let five = HistoryJSON.Count.orZero(split.fiveMinutes),
                    let hour = HistoryJSON.Count.orZero(split.oneHour)
                else { return nil }
                return (five, hour)
            }
            return HistoryJSON.Count.orZero(cacheWrite).map { ($0, 0) }
        }

        /// Input, output, cache-read, and cache-write tokens, or nil when a count is invalid or
        /// the sum overflows. Input and output are required; the cache counts default to zero.
        var total: Int64? {
            let write: Int64? =
                if let split = cacheWriteSplit, split.isPresent {
                    TokenRecord.sum(
                        HistoryJSON.Count.orZero(split.fiveMinutes),
                        HistoryJSON.Count.orZero(split.oneHour))
                } else {
                    HistoryJSON.Count.orZero(cacheWrite)
                }
            return TokenRecord.sum(
                input?.value, output?.value, HistoryJSON.Count.orZero(cacheRead), write)
        }

        private enum Keys: String, CodingKey {
            case input = "input_tokens"
            case output = "output_tokens"
            case cacheRead = "cache_read_input_tokens"
            case cacheWrite = "cache_creation_input_tokens"
            case cacheWriteSplit = "cache_creation"
            case speed
        }
    }

    /// Cache writes split by lifetime. When either key is present, even as null, the split
    /// replaces `cache_creation_input_tokens`.
    struct CacheWriteSplit: Decodable {
        let fiveMinutes: HistoryJSON.Count?
        let oneHour: HistoryJSON.Count?
        let isPresent: Bool

        init(fiveMinutes: HistoryJSON.Count?, oneHour: HistoryJSON.Count?, isPresent: Bool) {
            self.fiveMinutes = fiveMinutes
            self.oneHour = oneHour
            self.isPresent = isPresent
        }

        init(from decoder: any Decoder) throws {
            let container = try decoder.container(keyedBy: Keys.self)
            fiveMinutes = container.lenient(.fiveMinutes)
            oneHour = container.lenient(.oneHour)
            isPresent = container.contains(.fiveMinutes) || container.contains(.oneHour)
        }

        private enum Keys: String, CodingKey {
            case fiveMinutes = "ephemeral_5m_input_tokens"
            case oneHour = "ephemeral_1h_input_tokens"
        }
    }

    let isAssistant: Bool
    let timestamp: HistoryJSON.Timestamp?
    /// The request that produced the message: `requestId`, then `request_id`. Copies of a
    /// response share it. The session ID is never used: a resumed session copies a response
    /// under a new session ID, and API message IDs are unique on their own.
    let requestID: String?
    let message: Message?

    init(
        isAssistant: Bool, timestamp: HistoryJSON.Timestamp?, requestID: String?, message: Message?
    ) {
        self.isAssistant = isAssistant
        self.timestamp = timestamp
        self.requestID = requestID
        self.message = message
    }

    init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: Keys.self)
        isAssistant = (container.lenient(.type) as String?) == "assistant"
        guard isAssistant else {
            timestamp = nil
            requestID = nil
            message = nil
            return
        }
        timestamp = container.lenient(.timestamp)
        requestID =
            (container.lenient(.requestID) as HistoryJSON.Text?)?.value
            ?? (container.lenient(.requestIDSnakeCase) as HistoryJSON.Text?)?.value
        message = container.lenient(.message)
    }

    private enum Keys: String, CodingKey {
        case type, timestamp, message
        case requestID = "requestId"
        case requestIDSnakeCase = "request_id"
    }

    /// Single-pass streaming UTF-8 parser. Validates every byte as RFC 8259 JSON without
    /// allocating for non-assistant lines or skipped fields (such as `message.content`).
    static func parse(_ bytes: UnsafeBufferPointer<UInt8>) -> ClaudeLogLine? {
        var scanner = JSONLineScanner(bytes)
        var typeSeen = false
        var isAssistant = false
        var timestamp: HistoryJSON.Timestamp?
        var requestID: HistoryJSON.Text?
        var requestIDSnake: HistoryJSON.Text?
        var message: Message?

        let ok = scanner.parseRootObject { key, s in
            if key.equals("type", in: s) {
                var slice: JSONLineScanner.StringSlice?
                guard s.readLenientStringSlice(&slice) else { return false }
                typeSeen = true
                isAssistant = slice?.equals("assistant", in: s) ?? false
                return true
            }
            if typeSeen && !isAssistant {
                return s.skipValue()
            }
            if key.equals("timestamp", in: s) {
                return s.readLenientTimestamp(&timestamp)
            }
            if key.equals("requestId", in: s) {
                return s.readLenientText(&requestID)
            }
            if key.equals("request_id", in: s) {
                return s.readLenientText(&requestIDSnake)
            }
            if key.equals("message", in: s) {
                return parseMessage(&s, into: &message)
            }
            return s.skipValue()
        }
        guard ok else { return nil }
        guard isAssistant else {
            return ClaudeLogLine(isAssistant: false, timestamp: nil, requestID: nil, message: nil)
        }
        return ClaudeLogLine(
            isAssistant: true, timestamp: timestamp,
            requestID: requestID?.value ?? requestIDSnake?.value, message: message)
    }

    private static func parseMessage(
        _ s: inout JSONLineScanner, into out: inout Message?
    ) -> Bool {
        if s.consumeNull() {
            out = nil
            return true
        }
        guard s.isNextObject else {
            out = nil
            return s.skipValue()
        }
        var id: HistoryJSON.Text?
        var model: HistoryJSON.Text?
        var usage: Usage?
        let ok = s.readObject { key, s in
            if key.equals("id", in: s) {
                return s.readLenientText(&id)
            }
            if key.equals("model", in: s) {
                return s.readLenientText(&model)
            }
            if key.equals("usage", in: s) {
                return parseUsage(&s, into: &usage)
            }
            return s.skipValue()
        }
        guard ok else { return false }
        out = Message(id: id, model: model, usage: usage)
        return true
    }

    private static func parseUsage(
        _ s: inout JSONLineScanner, into out: inout Usage?
    ) -> Bool {
        if s.consumeNull() {
            out = nil
            return true
        }
        guard s.isNextObject else {
            out = nil
            return s.skipValue()
        }
        var input: HistoryJSON.Count?
        var output: HistoryJSON.Count?
        var cacheRead: HistoryJSON.Count?
        var cacheWrite: HistoryJSON.Count?
        var cacheWriteSplit: CacheWriteSplit?
        var speed: HistoryJSON.Text?
        let ok = s.readObject { key, s in
            if key.equals("input_tokens", in: s) {
                return s.readLenientCount(&input)
            }
            if key.equals("output_tokens", in: s) {
                return s.readLenientCount(&output)
            }
            if key.equals("cache_read_input_tokens", in: s) {
                return s.readLenientCount(&cacheRead)
            }
            if key.equals("cache_creation_input_tokens", in: s) {
                return s.readLenientCount(&cacheWrite)
            }
            if key.equals("cache_creation", in: s) {
                return parseCacheWriteSplit(&s, into: &cacheWriteSplit)
            }
            if key.equals("speed", in: s) {
                return s.readLenientText(&speed)
            }
            return s.skipValue()
        }
        guard ok else { return false }
        out = Usage(
            input: input, output: output, cacheRead: cacheRead, cacheWrite: cacheWrite,
            cacheWriteSplit: cacheWriteSplit, speed: speed)
        return true
    }

    private static func parseCacheWriteSplit(
        _ s: inout JSONLineScanner, into out: inout CacheWriteSplit?
    ) -> Bool {
        if s.consumeNull() {
            out = nil
            return true
        }
        guard s.isNextObject else {
            out = nil
            return s.skipValue()
        }
        var fiveMinutes: HistoryJSON.Count?
        var oneHour: HistoryJSON.Count?
        var isPresent = false
        let ok = s.readObject { key, s in
            if key.equals("ephemeral_5m_input_tokens", in: s) {
                isPresent = true
                return s.readLenientCount(&fiveMinutes)
            }
            if key.equals("ephemeral_1h_input_tokens", in: s) {
                isPresent = true
                return s.readLenientCount(&oneHour)
            }
            return s.skipValue()
        }
        guard ok else { return false }
        out = CacheWriteSplit(fiveMinutes: fiveMinutes, oneHour: oneHour, isPresent: isPresent)
        return true
    }
}
