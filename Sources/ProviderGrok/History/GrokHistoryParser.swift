import Foundation
import MeterPlatform

/// Keeps one record per completed turn and model from one Grok Build `updates.jsonl` file.
///
/// Only `turn_completed` updates carry final usage, so unfinished turns are absent, not
/// partial. The event ID and the model name identify a record, so a turn copied to another
/// session file counts once.
struct GrokHistoryParser: HistoryFileParser {
    /// Only `turn_completed` lines carry token counts; longer streaming lines without this
    /// marker can be skipped without marking history partial.
    static let recordMarker: Data? = Data(#""turn_completed""#.utf8)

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
        guard let entry = GrokUpdateLine.parse(line) else {
            isPartial = true
            return
        }
        // A turn without model usage used no tokens, so a missing date or ID loses nothing.
        guard let update = entry.update, update.isCompletedTurn, let models = update.models,
            !models.isEmpty
        else { return }
        guard let date = entry.date else {
            isPartial = true
            return
        }
        let eventID = entry.meta?.eventID?.value
        if eventID == nil { isPartial = true }
        for (model, usage) in models {
            // Total tokens are input plus output; cache and reasoning are inside them.
            guard
                let count = TokenRecord.sum(
                    usage.input?.value, HistoryJSON.Count.orZero(usage.output))
            else {
                isPartial = true
                continue
            }
            let key = eventID.map { "\($0.utf8.count):\($0):\(model)" }
            records.insert(TokenRecord(date: date, count: count), key: key)
        }
    }
}
