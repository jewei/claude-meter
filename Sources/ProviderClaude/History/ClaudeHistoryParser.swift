import Foundation
import MeterPlatform

/// Keeps one record per Claude response from the assistant lines of one session file.
///
/// Claude Code writes a line per content block, and each line repeats the cumulative usage
/// of its response. Request and message IDs identify the response, so one record is kept per
/// response: the one with the larger count, then the earlier date
/// (``TokenRecord/replaces(_:)``). Copies in other files count once by the same rule.
struct ClaudeHistoryParser: HistoryFileParser {
    /// Only an assistant line with a `usage` object adds a record. Inside a JSON string the
    /// quotes are escaped (`\"usage\"`), so a tool result that quotes the word does not match.
    /// A long prompt or tool result without it is skipped without making history partial.
    static let recordMarker: Data? = Data(#""usage""#.utf8)

    private(set) var records = TokenRecordSet()
    private(set) var isPartial = false

    init() {}

    var recordCount: Int { records.count }

    mutating func append(_ line: Data, offset: Int64, decoder: JSONDecoder) {
        line.withUnsafeBytes { raw in
            append(raw.bindMemory(to: UInt8.self), offset: offset, decoder: decoder)
        }
    }

    mutating func append(
        _ line: UnsafeBufferPointer<UInt8>, offset: Int64, decoder _: JSONDecoder
    ) {
        guard let entry = ClaudeLogLine.parse(line) else {
            isPartial = true
            return
        }
        guard entry.isAssistant, let usage = entry.message?.usage else { return }
        guard let date = entry.timestamp?.date, let count = usage.total else {
            isPartial = true
            return
        }
        // Length-prefix the request so that no pair of IDs can join into the same key.
        let request = entry.requestID ?? ""
        let key = entry.message?.id?.value.map { "\(request.utf8.count):\(request):\($0)" }
        if key == nil { isPartial = true }
        // Skip pricing when an earlier streaming block already holds a strictly better record.
        if let key, let existing = records.keyed[key],
            count < existing.count || (count == existing.count && date > existing.date)
        {
            return
        }
        let record = ClaudePrices.record(
            date: date, count: count, usage: usage, model: entry.message?.model?.value)
        records.insert(record, key: key)
    }
}
