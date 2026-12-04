import Foundation
import MeterPlatform

/// The sessions of one account, with each session counted once.
///
/// Codex can keep a session in `sessions` and a copy in `archived_sessions`. A copy that
/// continues the other, with the same ownership, replaces it. Copies that disagree make the
/// history partial, and the copy with more events is kept; with equal counts the copy that
/// was inserted first stays, so the result follows the root and path order.
struct CodexSessionSet {
    private enum Key: Hashable {
        case id(String)
        case path(String)
    }

    private var sessions: [Key: CodexSessionLog] = [:]
    private(set) var isPartial = false

    init(minimumCapacity: Int = 0) {
        if minimumCapacity > 0 {
            sessions.reserveCapacity(minimumCapacity)
        }
    }

    /// Adds the session of the file at `path`. A file without a session ID is its own session.
    mutating func insert(_ session: CodexSessionLog, path: String) {
        let key: Key = session.sessionID.map(Key.id) ?? .path(path)
        guard let existing = sessions[key] else {
            sessions[key] = session
            return
        }
        let sameOwnership = session.hasSameOwnership(as: existing)
        if sameOwnership, session.events.starts(with: existing.events) {
            sessions[key] = session
        } else if !sameOwnership || !existing.events.starts(with: session.events) {
            isPartial = true
            if session.events.count > existing.events.count { sessions[key] = session }
        }
    }

    /// Streams owned records directly into `consume`, avoiding intermediate array copies.
    /// Returns true when any session or copy disagreement made history partial.
    func forEachOwnedRecord(_ consume: (TokenRecord) -> Void) -> Bool {
        var isPartial = self.isPartial
        for session in sessions.values {
            let parent = session.parentID.flatMap { sessions[.id($0)] }
            if session.forEachOwnedRecord(parent: parent, consume) {
                isPartial = true
            }
        }
        return isPartial
    }

    /// The records that each session owns. A fork finds its parent only in this set.
    func ownedRecords() -> (records: [TokenRecord], isPartial: Bool) {
        var records: [TokenRecord] = []
        let partial = forEachOwnedRecord { records.append($0) }
        return (records, partial)
    }
}
