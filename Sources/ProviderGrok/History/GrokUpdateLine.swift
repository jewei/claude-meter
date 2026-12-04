import Foundation
import MeterDomain
import MeterPlatform

/// The fields of one Grok Build `updates.jsonl` line that history reads. A line is a
/// JSON-RPC notification; `update` and `_meta` sit in `params` or at the top level.
struct GrokUpdateLine: Decodable {
    struct Update: Decodable {
        let isCompletedTurn: Bool
        /// Model name → usage, from `usage.modelUsage`.
        let models: [String: ModelUsage]?

        init(isCompletedTurn: Bool, models: [String: ModelUsage]?) {
            self.isCompletedTurn = isCompletedTurn
            self.models = models
        }

        init(from decoder: any Decoder) throws {
            let container = try decoder.container(keyedBy: Keys.self)
            isCompletedTurn = (container.lenient(.sessionUpdate) as String?) == "turn_completed"
            guard isCompletedTurn else {
                models = nil
                return
            }
            let usage: Usage? = container.lenient(.usage)
            models = usage?.models
        }

        private enum Keys: String, CodingKey {
            case sessionUpdate, usage
        }
    }

    struct Usage: Decodable {
        let models: [String: ModelUsage]?

        init(from decoder: any Decoder) throws {
            let container = try decoder.container(keyedBy: Keys.self)
            models = container.lenient(.modelUsage)
        }

        private enum Keys: String, CodingKey {
            case modelUsage
        }
    }

    /// Tokens of one model in one turn. Cache and reasoning counts are subsets of input and
    /// output, so they are not read. Decoding never fails; a value that is not an object has no
    /// input count.
    struct ModelUsage: Decodable {
        let input: HistoryJSON.Count?
        let output: HistoryJSON.Count?

        init(input: HistoryJSON.Count?, output: HistoryJSON.Count?) {
            self.input = input
            self.output = output
        }

        init(from decoder: any Decoder) {
            let container = try? decoder.container(keyedBy: Keys.self)
            input = container?.lenient(.input)
            output = container?.lenient(.output)
        }

        private enum Keys: String, CodingKey {
            case input = "inputTokens"
            case output = "outputTokens"
        }
    }

    struct Meta: Decodable {
        let eventID: HistoryJSON.Text?
        let agentTimestampMilliseconds: HistoryJSON.Number?

        init(eventID: HistoryJSON.Text?, agentTimestampMilliseconds: HistoryJSON.Number?) {
            self.eventID = eventID
            self.agentTimestampMilliseconds = agentTimestampMilliseconds
        }

        init(from decoder: any Decoder) throws {
            let container = try decoder.container(keyedBy: Keys.self)
            eventID = container.lenient(.eventID)
            agentTimestampMilliseconds = container.lenient(.agentTimestamp)
        }

        private enum Keys: String, CodingKey {
            case eventID = "eventId"
            case agentTimestamp = "agentTimestampMs"
        }
    }

    private struct Params: Decodable {
        let update: Update?
        let meta: Meta?

        init(from decoder: any Decoder) throws {
            let container = try decoder.container(keyedBy: Keys.self)
            update = container.lenient(.update)
            meta = container.lenient(.meta)
        }
    }

    private enum Keys: String, CodingKey {
        case params, update, timestamp
        case meta = "_meta"
    }

    let update: Update?
    let meta: Meta?
    let timestamp: HistoryJSON.Timestamp?

    init(update: Update?, meta: Meta?, timestamp: HistoryJSON.Timestamp?) {
        self.update = update
        self.meta = meta
        self.timestamp = timestamp
    }

    init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: Keys.self)
        let params: Params? = container.lenient(.params)
        update = params?.update ?? container.lenient(.update)
        guard update?.isCompletedTurn == true, update?.models?.isEmpty == false else {
            meta = nil
            timestamp = nil
            return
        }
        meta = params?.meta ?? container.lenient(.meta)
        timestamp = container.lenient(.timestamp)
    }

    /// The event time: `_meta.agentTimestampMs`, else the top-level `timestamp`.
    var date: Date? {
        if let milliseconds = meta?.agentTimestampMilliseconds?.value,
            let date = DateBounds.date(secondsSince1970: milliseconds / 1000)
        {
            return date
        }
        return timestamp?.date
    }

    /// Single-pass streaming UTF-8 parser. Validates every byte as RFC 8259 JSON without
    /// allocating for non-completed streaming chunks.
    static func parse(_ bytes: UnsafeBufferPointer<UInt8>) -> GrokUpdateLine? {
        var scanner = JSONLineScanner(bytes)
        var paramsUpdate: Update?
        var paramsMeta: Meta?
        var topUpdate: Update?
        var topMeta: Meta?
        var timestamp: HistoryJSON.Timestamp?

        let ok = scanner.parseRootObject { key, s in
            if key.equals("params", in: s) {
                if s.consumeNull() { return true }
                guard s.isNextObject else { return s.skipValue() }
                return s.readObject { pKey, s in
                    if pKey.equals("update", in: s) {
                        return parseUpdate(&s, into: &paramsUpdate)
                    }
                    if pKey.equals("_meta", in: s) {
                        if let u = paramsUpdate, !u.isCompletedTurn {
                            return s.skipValue()
                        }
                        return parseMeta(&s, into: &paramsMeta)
                    }
                    return s.skipValue()
                }
            }
            if key.equals("update", in: s) {
                return parseUpdate(&s, into: &topUpdate)
            }
            if key.equals("_meta", in: s) {
                if let u = paramsUpdate ?? topUpdate, !u.isCompletedTurn {
                    return s.skipValue()
                }
                return parseMeta(&s, into: &topMeta)
            }
            if key.equals("timestamp", in: s) {
                if let u = paramsUpdate ?? topUpdate, !u.isCompletedTurn {
                    return s.skipValue()
                }
                return s.readLenientTimestamp(&timestamp)
            }
            return s.skipValue()
        }
        guard ok else { return nil }
        let update = paramsUpdate ?? topUpdate
        guard update?.isCompletedTurn == true, update?.models?.isEmpty == false else {
            return GrokUpdateLine(update: update, meta: nil, timestamp: nil)
        }
        return GrokUpdateLine(
            update: update, meta: paramsMeta ?? topMeta, timestamp: timestamp)
    }

    private static func parseUpdate(
        _ s: inout JSONLineScanner, into out: inout Update?
    ) -> Bool {
        if s.consumeNull() {
            out = nil
            return true
        }
        guard s.isNextObject else {
            out = nil
            return s.skipValue()
        }
        var typeSeen = false
        var isCompletedTurn = false
        var models: [String: ModelUsage]?
        let ok = s.readObject { key, s in
            if key.equals("sessionUpdate", in: s) {
                var slice: JSONLineScanner.StringSlice?
                guard s.readLenientStringSlice(&slice) else { return false }
                typeSeen = true
                isCompletedTurn = slice?.equals("turn_completed", in: s) ?? false
                return true
            }
            if typeSeen && !isCompletedTurn {
                return s.skipValue()
            }
            if key.equals("usage", in: s) {
                return parseUsage(&s, into: &models)
            }
            return s.skipValue()
        }
        guard ok else { return false }
        out = Update(isCompletedTurn: isCompletedTurn, models: isCompletedTurn ? models : nil)
        return true
    }

    private static func parseUsage(
        _ s: inout JSONLineScanner, into out: inout [String: ModelUsage]?
    ) -> Bool {
        if s.consumeNull() {
            out = nil
            return true
        }
        guard s.isNextObject else {
            out = nil
            return s.skipValue()
        }
        var models: [String: ModelUsage]?
        let ok = s.readObject { key, s in
            if key.equals("modelUsage", in: s) {
                if s.consumeNull() {
                    models = nil
                    return true
                }
                guard s.isNextObject else {
                    models = nil
                    return s.skipValue()
                }
                var dict: [String: ModelUsage] = [:]
                let mapOK = s.readObject { modelKey, s in
                    guard let modelName = s.decodeString(modelKey) else { return false }
                    var usage = ModelUsage(input: nil, output: nil)
                    if s.isNextObject {
                        var input: HistoryJSON.Count?
                        var output: HistoryJSON.Count?
                        let uOK = s.readObject { uKey, s in
                            if uKey.equals("inputTokens", in: s) {
                                return s.readLenientCount(&input)
                            }
                            if uKey.equals("outputTokens", in: s) {
                                return s.readLenientCount(&output)
                            }
                            return s.skipValue()
                        }
                        guard uOK else { return false }
                        usage = ModelUsage(input: input, output: output)
                    } else {
                        guard s.skipValue() else { return false }
                    }
                    dict[modelName] = usage
                    return true
                }
                guard mapOK else { return false }
                models = dict
                return true
            }
            return s.skipValue()
        }
        guard ok else { return false }
        out = models
        return true
    }

    private static func parseMeta(
        _ s: inout JSONLineScanner, into out: inout Meta?
    ) -> Bool {
        if s.consumeNull() {
            out = nil
            return true
        }
        guard s.isNextObject else {
            out = nil
            return s.skipValue()
        }
        var eventID: HistoryJSON.Text?
        var tsMs: HistoryJSON.Number?
        let ok = s.readObject { key, s in
            if key.equals("eventId", in: s) { return s.readLenientText(&eventID) }
            if key.equals("agentTimestampMs", in: s) { return s.readLenientNumber(&tsMs) }
            return s.skipValue()
        }
        guard ok else { return false }
        out = Meta(eventID: eventID, agentTimestampMilliseconds: tsMs)
        return true
    }
}
