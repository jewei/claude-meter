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
}
