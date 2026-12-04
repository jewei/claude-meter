import Darwin
import Foundation

/// The read position in one append-only JSONL file and the records parsed before it.
///
/// A cursor resumes at its saved offset only when the file is the same file, did not shrink,
/// and still has the same first bytes and the same bytes before the offset. Otherwise the file
/// is parsed again from the start. This assumes that history files only grow by appends.
struct FileCursor<Parser: HistoryFileParser>: Sendable {
    /// What one read did. Bytes count against the scan budget even when the read failed.
    struct Progress: Sendable {
        enum Outcome: Sendable {
            /// The file did not change since the cursor was saved.
            case unchanged
            case read(FileCursor)
            case failed(FileReadError)
        }

        var outcome: Outcome
        var bytesRead = 0
        var parsedLines = 0
        /// The byte allowance ran out before the end of the file, so a read in the same history
        /// read can go on at once (``HistoryScanner/catchUp(_:since:)``).
        var reachedAllowance = false
    }

    /// The stamp of the file when it was last read.
    private(set) var stamp: FileStamp
    /// The end of the last complete line, or of the consumed bytes of a skipped long line.
    private(set) var offset: Int64 = 0
    private(set) var parser = Parser()
    /// A skipped long line could hold a record: it has the parser's
    /// ``HistoryFileParser/recordMarker``, or the parser has none.
    private(set) var skippedRecordLine = false
    private(set) var reachedRecordLimit = false
    private var head = Data()
    private var boundary = Data()
    private var isSkippingLine = false
    /// The last bytes of the skipped line so far, so a marker split between two reads is found.
    private var skippedTail = Data()

    init(stamp: FileStamp) {
        self.stamp = stamp
    }

    /// True when every byte of the file was parsed and no line or record was left out. An
    /// incomplete final line is read again later, so the file is not complete meanwhile. A
    /// skipped long line leaves out a record only when it could hold one.
    var isComplete: Bool {
        offset == stamp.size && !skippedRecordLine && !reachedRecordLimit && !isSkippingLine
    }

    /// Fast unchanged check via a single `lstat` syscall (no `open`/`fstat`/`close`).
    /// Returns the file's current stamp when it is a regular file so callers can estimate
    /// remaining bytes to read.
    static func probe(_ path: String, after previous: FileCursor?) -> (
        unchanged: Bool, stamp: FileStamp?
    ) {
        guard let stamp = FileStamp(lstatPath: path) else { return (false, nil) }
        if let previous, previous.stamp == stamp, previous.offset == stamp.size {
            return (true, stamp)
        }
        return (false, stamp)
    }

    /// Reads the lines that were appended to the file at `path` after `previous`.
    ///
    /// `available` is what is left of the scan byte budget. This call blocks; run it inside
    /// ``BlockingIO``. It throws only `CancellationError`.
    static func read(
        _ path: String, after previous: FileCursor?, available: Int, limits: HistoryLimits,
        cancellation: BlockingIO.Cancellation
    ) throws -> Progress {
        if let previous, let stamp = FileStamp(lstatPath: path),
            previous.stamp == stamp, previous.offset == stamp.size
        {
            return Progress(outcome: .unchanged)
        }
        let descriptor = open(path, O_RDONLY | O_NONBLOCK | O_NOFOLLOW | O_CLOEXEC)
        guard descriptor >= 0 else {
            let error: FileReadError =
                switch errno {
                case ENOENT, ENOTDIR: .missing
                case ELOOP: .notRegularFile
                default: .unreadable(errno: errno)
                }
            return Progress(outcome: .failed(error))
        }
        defer { close(descriptor) }
        var reader = CountingReader(descriptor: descriptor)
        var lines = 0
        var reachedAllowance = false
        do {
            let outcome = try advance(
                previous, reader: &reader, lines: &lines, reachedAllowance: &reachedAllowance,
                available: available, limits: limits, cancellation: cancellation)
            return Progress(
                outcome: outcome, bytesRead: reader.bytesRead, parsedLines: lines,
                reachedAllowance: reachedAllowance)
        } catch let error as FileReadError {
            return Progress(
                outcome: .failed(error), bytesRead: reader.bytesRead, parsedLines: lines)
        }
    }

    private static func advance(
        _ previous: FileCursor?, reader: inout CountingReader, lines: inout Int,
        reachedAllowance: inout Bool, available: Int, limits: HistoryLimits,
        cancellation: BlockingIO.Cancellation
    ) throws -> Progress.Outcome {
        let stamp = try FileStamp(descriptor: reader.descriptor)
        // Only a saved cursor can be unchanged. A new empty file needs a cursor too, or it
        // would read as never read.
        if let previous, previous.stamp == stamp, previous.offset == stamp.size {
            return .unchanged
        }
        var cursor = previous ?? FileCursor(stamp: stamp)
        let reserve = cursor.head.count + cursor.boundary.count + HistoryLimits.reserveBytes
        guard available >= reserve else { throw FileReadError.budget }

        if try !cursor.canResume(at: stamp, reader: &reader) {
            cursor = FileCursor(stamp: stamp)
        }
        cursor.stamp = stamp
        let allowance = min(
            limits.fileBytes, max(0, available - reader.bytesRead - HistoryLimits.reserveBytes))
        (lines, reachedAllowance) = try cursor.parse(
            &reader, allowance: allowance, limits: limits, cancellation: cancellation)
        try cursor.saveSamples(&reader)

        // An active session appends while it is read; that is fine, the next scan reads the
        // new lines. A file that shrank, or changed without growing, was rewritten.
        let after = try FileStamp(descriptor: reader.descriptor)
        guard after.isSameFile(as: stamp), after.size > stamp.size || after == stamp else {
            throw FileReadError.changed
        }
        return .read(cursor)
    }

    private func canResume(at stamp: FileStamp, reader: inout CountingReader) throws -> Bool {
        guard stamp.isSameFile(as: self.stamp), stamp.size >= self.stamp.size else { return false }
        if stamp.size == self.stamp.size { return stamp == self.stamp }
        guard offset > 0 else { return true }
        let head = try reader.read(at: 0, count: self.head.count)
        let boundary = try reader.read(
            at: offset - Int64(self.boundary.count), count: self.boundary.count)
        return head == self.head && boundary == self.boundary
    }

    /// Parses lines until the end of the file, the allowance, or the record limit. Returns the
    /// parsed lines, and whether the allowance ran out before the end of the file.
    private mutating func parse(
        _ reader: inout CountingReader, allowance: Int, limits: HistoryLimits,
        cancellation: BlockingIO.Cancellation
    ) throws -> (lines: Int, reachedAllowance: Bool) {
        let decoder = JSONDecoder()
        var position = offset
        var remaining = allowance
        var line = Data()
        var lines = 0
        let bufferCapacity = min(
            HistoryLimits.chunkBytes, max(1, min(allowance, Int(stamp.size - position))))
        let rawBuffer = UnsafeMutableRawBufferPointer.allocate(
            byteCount: bufferCapacity, alignment: 1)
        defer { rawBuffer.deallocate() }
        // A buffer of at least one byte always has an address.
        guard let rawBase = rawBuffer.baseAddress else { throw FileReadError.changed }
        let byteBase = rawBase.assumingMemoryBound(to: UInt8.self)

        while position < stamp.size, remaining > 0, !reachedRecordLimit {
            if cancellation.isCancelled { throw CancellationError() }
            let wanted = min(bufferCapacity, remaining, Int(stamp.size - position))
            let sliceBuffer = UnsafeMutableRawBufferPointer(
                start: rawBuffer.baseAddress, count: wanted)
            let count = try reader.readInto(at: position, buffer: sliceBuffer)
            guard count > 0 else { throw FileReadError.changed }
            remaining -= count
            var start = 0
            while start < count, !reachedRecordLimit {
                let foundPtr = memchr(byteBase + start, 0x0A, count - start)
                guard let foundPtr else {
                    let tail = UnsafeBufferPointer(start: byteBase + start, count: count - start)
                    collect(tail, into: &line, limit: limits.lineBytes)
                    break
                }
                let newline = byteBase.distance(
                    to: foundPtr.assumingMemoryBound(to: UInt8.self))
                let segmentLen = newline - start
                if !isSkippingLine && line.isEmpty && segmentLen <= limits.lineBytes {
                    if segmentLen > 0 {
                        let segment = UnsafeBufferPointer(
                            start: byteBase + start, count: segmentLen)
                        parser.append(segment, offset: offset, decoder: decoder)
                        lines += 1
                    }
                } else {
                    let segment = UnsafeBufferPointer(start: byteBase + start, count: segmentLen)
                    collect(segment, into: &line, limit: limits.lineBytes)
                    if !isSkippingLine, !line.isEmpty {
                        line.withUnsafeBytes { raw in
                            let buf = raw.bindMemory(to: UInt8.self)
                            parser.append(buf, offset: offset, decoder: decoder)
                        }
                        lines += 1
                    }
                    line.removeAll(keepingCapacity: true)
                }
                isSkippingLine = false
                if !skippedTail.isEmpty { skippedTail.removeAll() }
                offset = position + Int64(newline) + 1
                start = newline + 1
                if parser.recordCount >= limits.fileRecords { reachedRecordLimit = true }
            }
            position += Int64(count)
            // The consumed part of a long line is never read again.
            if isSkippingLine { offset = position }
        }
        return (lines, position < stamp.size && remaining <= 0 && !reachedRecordLimit)
    }

    /// Adds bytes to the current line, or starts skipping it when it grows past `limit`.
    private mutating func collect(
        _ bytes: UnsafeBufferPointer<UInt8>, into line: inout Data, limit: Int
    ) {
        if isSkippingLine {
            noteSkipped(bytes)
        } else if line.count + bytes.count <= limit {
            if let base = bytes.baseAddress, !bytes.isEmpty {
                line.append(base, count: bytes.count)
            }
        } else {
            isSkippingLine = true
            if !line.isEmpty {
                line.withUnsafeBytes { raw in
                    noteSkipped(raw.bindMemory(to: UInt8.self))
                }
            }
            noteSkipped(bytes)
            line.removeAll()
        }
    }

    /// Looks for the parser's record marker in the skipped bytes without copying the whole
    /// chunk. Only the short overlap between ``skippedTail`` and the start of `bytes` is joined,
    /// so a marker split between two reads is still found.
    private mutating func noteSkipped(_ bytes: UnsafeBufferPointer<UInt8>) {
        guard !skippedRecordLine else { return }
        guard let marker = Parser.recordMarker, !marker.isEmpty else {
            skippedRecordLine = true
            return
        }
        let overlap = marker.count - 1
        if !skippedTail.isEmpty, overlap > 0 {
            var bridge = skippedTail
            let prefixCount = min(overlap, bytes.count)
            if let base = bytes.baseAddress, prefixCount > 0 {
                bridge.append(base, count: prefixCount)
            }
            if bridge.range(of: marker) != nil {
                skippedRecordLine = true
                return
            }
        }
        if Self.contains(marker, in: bytes) {
            skippedRecordLine = true
            return
        }
        guard overlap > 0, let base = bytes.baseAddress, !bytes.isEmpty else { return }
        if bytes.count >= overlap {
            skippedTail = Data(bytes: base + (bytes.count - overlap), count: overlap)
        } else {
            skippedTail.append(base, count: bytes.count)
            if skippedTail.count > overlap {
                skippedTail = Data(skippedTail.suffix(overlap))
            }
        }
    }

    private static func contains(_ marker: Data, in haystack: UnsafeBufferPointer<UInt8>) -> Bool {
        guard !marker.isEmpty, haystack.count >= marker.count, let hayBase = haystack.baseAddress
        else { return false }
        return marker.withUnsafeBytes { raw in
            guard let needleBase = raw.baseAddress else { return false }
            return memmem(hayBase, haystack.count, needleBase, raw.count) != nil
        }
    }

    private mutating func saveSamples(_ reader: inout CountingReader) throws {
        let count = Int(min(Int64(HistoryLimits.sampleBytes), offset))
        head = try reader.read(at: 0, count: count)
        boundary = try reader.read(at: offset - Int64(count), count: count)
    }
}

/// Reads byte ranges of an open file and counts every byte against the scan budget.
private struct CountingReader {
    let descriptor: Int32
    var bytesRead = 0

    mutating func read(at offset: Int64, count: Int) throws(FileReadError) -> Data {
        guard count > 0 else { return Data() }
        do {
            let data = try LocalFile.read(descriptor, from: offset, count: count)
            bytesRead += data.count
            return data
        } catch {
            if case .unreadable(let code) = error { throw .unreadable(errno: code) }
            throw .unreadable(errno: EIO)
        }
    }

    mutating func readInto(
        at offset: Int64, buffer: UnsafeMutableRawBufferPointer
    ) throws(FileReadError) -> Int {
        guard !buffer.isEmpty else { return 0 }
        do {
            let count = try LocalFile.readInto(descriptor, from: offset, buffer: buffer)
            bytesRead += count
            return count
        } catch {
            if case .unreadable(let code) = error { throw .unreadable(errno: code) }
            throw .unreadable(errno: EIO)
        }
    }
}
