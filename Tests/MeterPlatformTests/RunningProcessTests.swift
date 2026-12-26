import Darwin
import Foundation
import MeterPlatform
import Testing

@Suite struct RunningProcessTests {
    @Test func reportsWhenARunningProcessStarted() throws {
        let start = try #require(RunningProcess.startTime(of: getpid()))
        #expect(start < Date())
        #expect(RunningProcess.startTime(of: getpid()) == start)
        // launchd started first, long before this test.
        let first = try #require(RunningProcess.startTime(of: 1))
        #expect(first < start)
    }

    @Test func anEndedProcessDoesNotRun() throws {
        #expect(RunningProcess.startTime(of: .max) == nil)

        var pid: pid_t = 0
        var arguments: [UnsafeMutablePointer<CChar>?] = [strdup("/usr/bin/true"), nil]
        defer { for argument in arguments { free(argument) } }
        try #require(posix_spawn(&pid, "/usr/bin/true", nil, nil, &arguments, nil) == 0)
        // Waits for the end but leaves the process uncollected, as a parent that crashed or
        // hangs does. Its pid is still taken.
        var info = siginfo_t()
        #expect(waitid(P_PID, id_t(pid), &info, WEXITED | WNOWAIT) == 0)
        #expect(kill(pid, 0) == 0)
        #expect(RunningProcess.startTime(of: pid) == nil)

        var status: Int32 = 0
        #expect(waitpid(pid, &status, 0) == pid)
        #expect(RunningProcess.startTime(of: pid) == nil)
    }
}
