import Darwin
import Foundation

/// Reads small files that other apps own, such as auth and settings JSON.
///
/// `Data(contentsOf:)` can block forever on a FIFO and reads files of any size. These reads
/// open without blocking, accept only regular files, and stop at a size limit. Symbolic links
/// are followed, because users link config files. Call them through ``BlockingIO``.
public enum LocalFile {
    public enum ReadError: Error, Equatable, LocalizedError, Sendable {
        case notFound
        case notRegularFile
        case tooLarge(limit: Int)
        case unreadable(errno: Int32)

        public var errorDescription: String? {
            switch self {
            case .notFound: "The file does not exist."
            case .notRegularFile: "The path is not a regular file."
            case .tooLarge(let limit): "The file is larger than \(limit) bytes."
            case .unreadable(let code):
                "The file could not be read (\(String(cString: strerror(code))))."
            }
        }
    }

    /// The full contents of a regular file of at most `maxBytes`.
    public static func read(_ url: URL, maxBytes: Int) throws(ReadError) -> Data {
        let descriptor = open(url.path, O_RDONLY | O_NONBLOCK | O_CLOEXEC)
        guard descriptor >= 0 else {
            throw errno == ENOENT || errno == ENOTDIR ? .notFound : .unreadable(errno: errno)
        }
        defer { close(descriptor) }

        var info = stat()
        guard fstat(descriptor, &info) == 0 else { throw .unreadable(errno: errno) }
        guard info.st_mode & S_IFMT == S_IFREG else { throw .notRegularFile }
        guard info.st_size <= maxBytes else { throw .tooLarge(limit: maxBytes) }

        let data = try readAll(descriptor, from: 0, maxBytes: maxBytes)
        // A file that grew after fstat must not pass the limit.
        var probe: UInt8 = 0
        if data.count == maxBytes, pread(descriptor, &probe, 1, Int64(maxBytes)) > 0 {
            throw .tooLarge(limit: maxBytes)
        }
        return data
    }

    /// Bytes `[offset, offset + count)` of an open regular file. Returns fewer bytes at the end
    /// of the file.
    public static func read(
        _ descriptor: Int32, from offset: Int64, count: Int
    ) throws(ReadError) -> Data {
        try readAll(descriptor, from: offset, maxBytes: count)
    }

    /// Reads up to `buffer.count` bytes from `[offset, offset + buffer.count)` directly into
    /// caller-owned storage without allocating. Returns the number of bytes read (0 at EOF).
    public static func readInto(
        _ descriptor: Int32, from offset: Int64, buffer: UnsafeMutableRawBufferPointer
    ) throws(ReadError) -> Int {
        guard let base = buffer.baseAddress, !buffer.isEmpty else { return 0 }
        var total = 0
        var position = offset
        while total < buffer.count {
            let count = pread(descriptor, base + total, buffer.count - total, position)
            if count < 0 {
                if errno == EINTR { continue }
                throw .unreadable(errno: errno)
            }
            if count == 0 { break }
            total += count
            position += Int64(count)
        }
        return total
    }

    private static func readAll(
        _ descriptor: Int32, from offset: Int64, maxBytes: Int
    ) throws(ReadError) -> Data {
        guard maxBytes > 0 else { return Data() }
        let chunkSize = min(64 * 1024, maxBytes)
        var data = Data(capacity: chunkSize)
        var position = offset
        let raw = UnsafeMutableRawBufferPointer.allocate(byteCount: chunkSize, alignment: 1)
        defer { raw.deallocate() }
        while data.count < maxBytes {
            let wanted = min(chunkSize, maxBytes - data.count)
            let count = pread(descriptor, raw.baseAddress, wanted, position)
            if count < 0 {
                if errno == EINTR { continue }
                throw .unreadable(errno: errno)
            }
            if count == 0 { break }
            data.append(contentsOf: UnsafeRawBufferPointer(rebasing: raw[..<count]))
            position += Int64(count)
        }
        return data
    }

    /// Whether a regular file exists at `url`, following links. Never reads the contents.
    public static func isRegularFile(_ url: URL) -> Bool {
        var info = stat()
        return stat(url.path, &info) == 0 && info.st_mode & S_IFMT == S_IFREG
    }

    /// Whether a directory exists at `url`, following links.
    public static func isDirectory(_ url: URL) -> Bool {
        var info = stat()
        return stat(url.path, &info) == 0 && info.st_mode & S_IFMT == S_IFDIR
    }
}
