import Darwin
import Foundation

/// Facts about the processes that run on this Mac.
public enum RunningProcess {
    /// When the process `pid` started, or nil when none runs. A process that ended but that its
    /// parent has not collected yet does not run.
    public static func startTime(of pid: Int32) -> Date? {
        var query = [CTL_KERN, KERN_PROC, KERN_PROC_PID, pid]
        var info = kinfo_proc()
        var size = MemoryLayout<kinfo_proc>.stride
        // For an unknown pid, the call succeeds and returns no bytes.
        guard sysctl(&query, UInt32(query.count), &info, &size, nil, 0) == 0, size > 0,
            Int32(info.kp_proc.p_stat) != SZOMB
        else { return nil }
        let start = info.kp_proc.p_un.__p_starttime
        return Date(
            timeIntervalSince1970: TimeInterval(start.tv_sec)
                + TimeInterval(start.tv_usec) / 1_000_000)
    }

    /// The process ids of the direct children of `pid`, at most 1,024.
    public static func children(of pid: Int32) -> [Int32] {
        var pids = [Int32](repeating: 0, count: 1_024)
        let bytes = Int32(pids.count * MemoryLayout<Int32>.stride)
        let count = proc_listchildpids(pid, &pids, bytes)
        return count > 0 ? Array(pids.prefix(Int(count))) : []
    }

    /// The command line of `pid`, or nil when it cannot be read, such as for a process of
    /// another user.
    public static func arguments(of pid: Int32) -> [String]? {
        var query = [CTL_KERN, KERN_PROCARGS2, pid]
        var size = 0
        guard sysctl(&query, UInt32(query.count), nil, &size, nil, 0) == 0, size > 0 else {
            return nil
        }
        var bytes = [UInt8](repeating: 0, count: size)
        guard sysctl(&query, UInt32(query.count), &bytes, &size, nil, 0) == 0 else { return nil }
        return arguments(in: bytes.prefix(size))
    }

    /// Reads the layout of `KERN_PROCARGS2`: the number of arguments, the path of the
    /// executable, zero bytes, and each argument with a zero byte at its end. The environment
    /// follows. It can hold secrets, so it is never read.
    static func arguments(in bytes: ArraySlice<UInt8>) -> [String]? {
        let countSize = MemoryLayout<Int32>.size
        guard bytes.count > countSize else { return nil }
        let count = bytes.prefix(countSize).withUnsafeBytes { $0.loadUnaligned(as: Int32.self) }
        var rest = bytes.dropFirst(countSize)
        rest = rest.drop { $0 != 0 }.drop { $0 == 0 }
        var arguments: [String] = []
        while arguments.count < Int(count), let end = rest.firstIndex(of: 0) {
            arguments.append(String(decoding: rest[..<end], as: UTF8.self))
            rest = rest[rest.index(after: end)...]
        }
        return arguments
    }
}
