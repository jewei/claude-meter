import Darwin
import Foundation
import MeterTestSupport
import Testing

@testable import MeterPlatform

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

    @Test func readsTheCommandLinesOfChildren() async throws {
        let child = Process()
        child.executableURL = URL(filePath: "/bin/sh")
        // An empty argument keeps its place. The shell waits for its input to end.
        child.arguments = ["-c", "read line; exit 0", "", "/tmp/shell-snapshots/a.sh"]
        child.environment = ["SECRET": "/never/read/this"]
        let input = Pipe()
        child.standardInput = input
        try child.run()
        let pid = child.processIdentifier
        defer {
            try? input.fileHandleForWriting.close()
            child.waitUntilExit()
        }
        #expect(RunningProcess.children(of: getpid()).contains(pid))
        #expect(RunningProcess.children(of: pid).isEmpty)
        // For a moment after the start, the child still has the command line of this process.
        #expect(await waitUntil { RunningProcess.arguments(of: pid)?.count == 5 })
        let arguments = try #require(RunningProcess.arguments(of: pid))
        #expect(arguments == ["/bin/sh"] + (child.arguments ?? []))
    }

    @Test func aProcessThatDoesNotRunHasNoCommandLine() {
        #expect(RunningProcess.arguments(of: .max) == nil)
        #expect(RunningProcess.children(of: .max).isEmpty)
    }

    @Test func aBrokenCommandLineGivesNoMoreThanItHolds() {
        func read(_ count: Int32, _ text: String) -> [String]? {
            let bytes = withUnsafeBytes(of: count) { Array($0) } + Array(text.utf8)
            return RunningProcess.arguments(in: bytes[...])
        }
        #expect(read(2, "/bin/ls\0\0\0ls\0-l\0SECRET=1\0") == ["ls", "-l"])
        #expect(read(9, "/bin/ls\0ls\0-l") == ["ls"])
        #expect(read(-1, "/bin/ls\0ls\0") == [])
        #expect(read(1, "/bin/ls") == [])
        #expect(RunningProcess.arguments(in: [1, 0]) == nil)
    }
}
