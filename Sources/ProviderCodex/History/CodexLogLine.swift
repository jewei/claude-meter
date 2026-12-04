import Foundation
import MeterPlatform

/// The fields of one Codex rollout line that history reads. Message content and every other
/// field are skipped, so no prompt or response text is kept.
struct CodexLogLine: Decodable {
    /// The `payload` object. One type serves every line type; absent fields are nil.
    struct Payload: Decodable {
        var type: String?
        var id: String?
        var turnID: String?
        var responseID: String?
        var timestamp: HistoryJSON.Timestamp?
        /// Parent fields that are present and not null, in the order Codex has used them.
        var parents: [HistoryJSON.Text] = []
        var source: Source?
        var historyStartOrdinal: HistoryJSON.Count?
        var info: Info?
        /// The model of a `turn_context` line, such as `gpt-6-astra`.
        var model: String?

        init() {}

        init(from decoder: any Decoder) throws {
            let container = try decoder.container(keyedBy: Keys.self)
            type = container.lenient(.type)
            id = Self.text(container, .id, .sessionID)
            turnID = Self.text(container, .turnID, .turnIDCamelCase)
            responseID = Self.text(container, .responseID, .requestID)
            timestamp = container.lenient(.timestamp)
            parents = [
                .forkedFrom, .forkedFromCamelCase, .parentSession, .parentSessionCamelCase,
                .parentThread,
            ].compactMap { container.lenient($0) }
            source = container.lenient(.source)
            historyStartOrdinal = container.lenient(.historyStartOrdinal)
            info = container.lenient(.info)
            model = Self.text(container, .model)
        }

        /// The first key that holds a usable identifier.
        private static func text(
            _ container: KeyedDecodingContainer<Keys>, _ keys: Keys...
        ) -> String? {
            keys.lazy.compactMap { (container.lenient($0) as HistoryJSON.Text?)?.value }.first
        }

        private enum Keys: String, CodingKey {
            case type, id, timestamp, source, info, model
            case sessionID = "session_id"
            case turnID = "turn_id"
            case turnIDCamelCase = "turnId"
            case responseID = "response_id"
            case requestID = "request_id"
            case forkedFrom = "forked_from_id"
            case forkedFromCamelCase = "forkedFromId"
            case parentSession = "parent_session_id"
            case parentSessionCamelCase = "parentSessionId"
            case parentThread = "parent_thread_id"
            case historyStartOrdinal = "subagent_history_start_ordinal"
        }
    }

    /// `payload.source`: text such as `cli`, or an object such as `{"subagent":"review"}` or
    /// `{"subagent":{"thread_spawn":{"parent_thread_id":…}}}`. Only a spawned thread names
    /// its parent.
    struct Source: Decodable {
        let parentID: String?

        init(parentID: String?) {
            self.parentID = parentID
        }

        init(from decoder: any Decoder) throws {
            guard let container = try? decoder.container(keyedBy: Keys.self) else {
                parentID = nil
                return
            }
            let subagent = try? container.nestedContainer(keyedBy: Keys.self, forKey: .subagent)
            let spawn = try? subagent?.nestedContainer(keyedBy: Keys.self, forKey: .threadSpawn)
            parentID = (spawn?.lenient(.parentThread) as HistoryJSON.Text?)?.value
        }

        private enum Keys: String, CodingKey {
            case subagent
            case threadSpawn = "thread_spawn"
            case parentThread = "parent_thread_id"
        }
    }

    /// `token_count` info: cumulative and last usage, and the response they belong to.
    struct Info: Decodable {
        let total: Usage?
        let last: Usage?
        let responseID: String?

        init(total: Usage?, last: Usage?, responseID: String?) {
            self.total = total
            self.last = last
            self.responseID = responseID
        }

        init(from decoder: any Decoder) throws {
            let container = try decoder.container(keyedBy: Keys.self)
            total = container.lenient(.total)
            last = container.lenient(.last)
            let ids: [HistoryJSON.Text?] = [
                container.lenient(.responseID), container.lenient(.requestID),
            ]
            responseID = ids.lazy.compactMap { $0?.value }.first
        }

        private enum Keys: String, CodingKey {
            case total = "total_token_usage"
            case last = "last_token_usage"
            case responseID = "response_id"
            case requestID = "request_id"
        }
    }

    /// A usage object. Decoding never fails: `counts` is nil when the value is not an object
    /// with valid `input_tokens` and `output_tokens`. `cache` is nil when a cache count is
    /// invalid; absent cache counts are zero.
    struct Usage: Decodable {
        let counts: CodexTokenCounts?
        let cache: CodexCacheParts?

        init(
            input: HistoryJSON.Count?, output: HistoryJSON.Count?,
            cachedInput: HistoryJSON.Count?, cacheWrite: HistoryJSON.Count?
        ) {
            if let input = input?.value, let output = output?.value,
                TokenRecord.sum(input, output) != nil
            {
                counts = CodexTokenCounts(input: input, output: output)
            } else {
                counts = nil
            }
            if let cached = HistoryJSON.Count.orZero(cachedInput),
                let write = HistoryJSON.Count.orZero(cacheWrite)
            {
                cache = CodexCacheParts(cachedInput: cached, cacheWrite: write)
            } else {
                cache = nil
            }
        }

        init(from decoder: any Decoder) {
            let container = try? decoder.container(keyedBy: Keys.self)
            self.init(
                input: container?.lenient(.input),
                output: container?.lenient(.output),
                cachedInput: container?.lenient(.cachedInput),
                cacheWrite: container?.lenient(.cacheWrite))
        }

        private enum Keys: String, CodingKey {
            case input = "input_tokens"
            case output = "output_tokens"
            case cachedInput = "cached_input_tokens"
            case cacheWrite = "cache_write_input_tokens"
        }
    }

    let type: String?
    let timestamp: HistoryJSON.Timestamp?
    let ordinal: HistoryJSON.Count?
    let payload: Payload

    init(
        type: String?, timestamp: HistoryJSON.Timestamp?, ordinal: HistoryJSON.Count?,
        payload: Payload
    ) {
        self.type = type
        self.timestamp = timestamp
        self.ordinal = ordinal
        self.payload = payload
    }

    init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: Keys.self)
        type = container.lenient(.type)
        guard type == "session_meta" || type == "turn_context" || type == "event_msg" else {
            timestamp = nil
            ordinal = nil
            payload = Payload()
            return
        }
        timestamp = container.lenient(.timestamp)
        ordinal = container.lenient(.ordinal)
        payload = container.lenient(.payload) ?? Payload()
    }

    private enum Keys: String, CodingKey {
        case type, timestamp, ordinal, payload
    }

    private enum LineKind {
        case unknown
        case ignored
        case sessionMeta
        case turnContext
        case eventMsg
    }

    /// Single-pass streaming UTF-8 parser. Validates every byte as RFC 8259 JSON without
    /// allocating for ignored lines (such as `response_item`) or skipped fields.
    static func parse(_ bytes: UnsafeBufferPointer<UInt8>) -> CodexLogLine? {
        var scanner = JSONLineScanner(bytes)
        var kind: LineKind = .unknown
        var timestamp: HistoryJSON.Timestamp?
        var ordinal: HistoryJSON.Count?
        var payload = Payload()

        let ok = scanner.parseRootObject { key, s in
            if key.equals("type", in: s) {
                var slice: JSONLineScanner.StringSlice?
                guard s.readLenientStringSlice(&slice) else { return false }
                if let slice {
                    if slice.equals("event_msg", in: s) {
                        kind = .eventMsg
                    } else if slice.equals("turn_context", in: s) {
                        kind = .turnContext
                    } else if slice.equals("session_meta", in: s) {
                        kind = .sessionMeta
                    } else {
                        kind = .ignored
                    }
                } else {
                    kind = .ignored
                }
                return true
            }
            if kind == .ignored {
                return s.skipValue()
            }
            if key.equals("timestamp", in: s) {
                return s.readLenientTimestamp(&timestamp)
            }
            if key.equals("ordinal", in: s) {
                return s.readLenientCount(&ordinal)
            }
            if key.equals("payload", in: s) {
                return parsePayload(&s, kind: kind, into: &payload)
            }
            return s.skipValue()
        }
        guard ok else { return nil }
        switch kind {
        case .sessionMeta:
            return CodexLogLine(
                type: "session_meta", timestamp: timestamp, ordinal: ordinal, payload: payload)
        case .turnContext:
            return CodexLogLine(
                type: "turn_context", timestamp: timestamp, ordinal: ordinal, payload: payload)
        case .eventMsg:
            return CodexLogLine(
                type: "event_msg", timestamp: timestamp, ordinal: ordinal, payload: payload)
        case .unknown, .ignored:
            return CodexLogLine(type: nil, timestamp: nil, ordinal: nil, payload: Payload())
        }
    }

    private static func parsePayload(
        _ s: inout JSONLineScanner, kind: LineKind, into out: inout Payload
    ) -> Bool {
        if s.consumeNull() {
            out = Payload()
            return true
        }
        guard s.isNextObject else {
            out = Payload()
            return s.skipValue()
        }
        var payload = Payload()
        var id: HistoryJSON.Text?
        var sessionID: HistoryJSON.Text?
        var turnID: HistoryJSON.Text?
        var turnIDCamel: HistoryJSON.Text?
        var responseID: HistoryJSON.Text?
        var requestID: HistoryJSON.Text?
        var model: HistoryJSON.Text?
        var forkedFrom: HistoryJSON.Text?
        var forkedFromCamel: HistoryJSON.Text?
        var parentSession: HistoryJSON.Text?
        var parentSessionCamel: HistoryJSON.Text?
        var parentThread: HistoryJSON.Text?
        var eventSubTypeKnown = false
        var eventSubTypeRelevant = true

        let ok = s.readObject { key, s in
            if kind == .eventMsg {
                if key.equals("type", in: s) {
                    var slice: JSONLineScanner.StringSlice?
                    guard s.readLenientStringSlice(&slice) else { return false }
                    eventSubTypeKnown = true
                    if let slice {
                        if slice.equals("token_count", in: s) {
                            payload.type = "token_count"
                            eventSubTypeRelevant = true
                        } else if slice.equals("task_started", in: s) {
                            payload.type = "task_started"
                            eventSubTypeRelevant = true
                        } else {
                            payload.type = nil
                            eventSubTypeRelevant = false
                        }
                    } else {
                        payload.type = nil
                        eventSubTypeRelevant = false
                    }
                    return true
                }
                if eventSubTypeKnown && !eventSubTypeRelevant {
                    return s.skipValue()
                }
                if key.equals("turn_id", in: s) { return s.readLenientText(&turnID) }
                if key.equals("turnId", in: s) { return s.readLenientText(&turnIDCamel) }
                if key.equals("response_id", in: s) { return s.readLenientText(&responseID) }
                if key.equals("request_id", in: s) { return s.readLenientText(&requestID) }
                if key.equals("info", in: s) { return parseInfo(&s, into: &payload.info) }
                return s.skipValue()
            }
            if kind == .turnContext {
                if key.equals("turn_id", in: s) { return s.readLenientText(&turnID) }
                if key.equals("turnId", in: s) { return s.readLenientText(&turnIDCamel) }
                if key.equals("model", in: s) { return s.readLenientText(&model) }
                return s.skipValue()
            }
            // `.sessionMeta` or `.unknown` (when `"payload"` appeared before `"type"`).
            if key.equals("type", in: s) { return s.readLenientString(&payload.type) }
            if key.equals("id", in: s) { return s.readLenientText(&id) }
            if key.equals("session_id", in: s) { return s.readLenientText(&sessionID) }
            if key.equals("turn_id", in: s) { return s.readLenientText(&turnID) }
            if key.equals("turnId", in: s) { return s.readLenientText(&turnIDCamel) }
            if key.equals("response_id", in: s) { return s.readLenientText(&responseID) }
            if key.equals("request_id", in: s) { return s.readLenientText(&requestID) }
            if key.equals("timestamp", in: s) { return s.readLenientTimestamp(&payload.timestamp) }
            if key.equals("forked_from_id", in: s) { return s.readLenientText(&forkedFrom) }
            if key.equals("forkedFromId", in: s) { return s.readLenientText(&forkedFromCamel) }
            if key.equals("parent_session_id", in: s) { return s.readLenientText(&parentSession) }
            if key.equals("parentSessionId", in: s) {
                return s.readLenientText(&parentSessionCamel)
            }
            if key.equals("parent_thread_id", in: s) { return s.readLenientText(&parentThread) }
            if key.equals("source", in: s) { return parseSource(&s, into: &payload.source) }
            if key.equals("subagent_history_start_ordinal", in: s) {
                return s.readLenientCount(&payload.historyStartOrdinal)
            }
            if key.equals("info", in: s) { return parseInfo(&s, into: &payload.info) }
            if key.equals("model", in: s) { return s.readLenientText(&model) }
            return s.skipValue()
        }
        guard ok else { return false }

        payload.id = id?.value ?? sessionID?.value
        payload.turnID = turnID?.value ?? turnIDCamel?.value
        payload.responseID = responseID?.value ?? requestID?.value
        payload.model = model?.value
        if forkedFrom != nil || forkedFromCamel != nil || parentSession != nil
            || parentSessionCamel != nil || parentThread != nil
        {
            var parents: [HistoryJSON.Text] = []
            if let v = forkedFrom { parents.append(v) }
            if let v = forkedFromCamel { parents.append(v) }
            if let v = parentSession { parents.append(v) }
            if let v = parentSessionCamel { parents.append(v) }
            if let v = parentThread { parents.append(v) }
            payload.parents = parents
        }
        out = payload
        return true
    }

    private static func parseSource(
        _ s: inout JSONLineScanner, into out: inout Source?
    ) -> Bool {
        if s.consumeNull() {
            out = nil
            return true
        }
        guard s.isNextObject else {
            out = Source(parentID: nil)
            return s.skipValue()
        }
        var parentID: String?
        let ok = s.readObject { key, s in
            if key.equals("subagent", in: s), s.isNextObject {
                return s.readObject { subKey, s in
                    if subKey.equals("thread_spawn", in: s), s.isNextObject {
                        return s.readObject { spawnKey, s in
                            if spawnKey.equals("parent_thread_id", in: s) {
                                var text: HistoryJSON.Text?
                                guard s.readLenientText(&text) else { return false }
                                parentID = text?.value
                                return true
                            }
                            return s.skipValue()
                        }
                    }
                    return s.skipValue()
                }
            }
            return s.skipValue()
        }
        guard ok else { return false }
        out = Source(parentID: parentID)
        return true
    }

    private static func parseInfo(
        _ s: inout JSONLineScanner, into out: inout Info?
    ) -> Bool {
        if s.consumeNull() {
            out = nil
            return true
        }
        guard s.isNextObject else {
            out = nil
            return s.skipValue()
        }
        var total: Usage?
        var last: Usage?
        var responseID: HistoryJSON.Text?
        var requestID: HistoryJSON.Text?
        let ok = s.readObject { key, s in
            if key.equals("total_token_usage", in: s) {
                return parseUsage(&s, into: &total)
            }
            if key.equals("last_token_usage", in: s) {
                return parseUsage(&s, into: &last)
            }
            if key.equals("response_id", in: s) {
                return s.readLenientText(&responseID)
            }
            if key.equals("request_id", in: s) {
                return s.readLenientText(&requestID)
            }
            return s.skipValue()
        }
        guard ok else { return false }
        out = Info(total: total, last: last, responseID: responseID?.value ?? requestID?.value)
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
            // Match `Usage.init(from:)` which never fails on non-object values: `counts = nil, cache = .zero`.
            out = Usage(input: nil, output: nil, cachedInput: nil, cacheWrite: nil)
            return s.skipValue()
        }
        var input: HistoryJSON.Count?
        var output: HistoryJSON.Count?
        var cachedInput: HistoryJSON.Count?
        var cacheWrite: HistoryJSON.Count?
        let ok = s.readObject { key, s in
            if key.equals("input_tokens", in: s) { return s.readLenientCount(&input) }
            if key.equals("output_tokens", in: s) { return s.readLenientCount(&output) }
            if key.equals("cached_input_tokens", in: s) { return s.readLenientCount(&cachedInput) }
            if key.equals("cache_write_input_tokens", in: s) {
                return s.readLenientCount(&cacheWrite)
            }
            return s.skipValue()
        }
        guard ok else { return false }
        out = Usage(input: input, output: output, cachedInput: cachedInput, cacheWrite: cacheWrite)
        return true
    }
}
