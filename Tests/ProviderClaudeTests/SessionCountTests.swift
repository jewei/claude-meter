import Darwin
import Foundation
import MeterDomain
import MeterPlatform
import MeterTestSupport
import Testing

@testable import ProviderClaude

extension ClaudeTests {
    /// The count of sessions that work now, from the status files in `sessions/`.
    @Suite struct SessionCountTests {
        /// A status file, shaped like a recorded one.
        private func status(
            _ pid: Int32, _ status: String?, since updated: Date? = .reference()
        ) -> String {
            var field = status.map { #""status": "\#($0)", "# } ?? ""
            if let updated {
                field += #""statusUpdatedAt": \#(Int(updated.timeIntervalSince1970 * 1_000)), "#
            }
            return #"""
                {"pid": \#(pid), "sessionId": "5f0c", "cwd": "/Users/me/app",
                 "startedAt": 1791115200000, "procStart": "Sun Oct  4 12:00:00 2026",
                 "version": "2.1.358", "kind": "interactive", "entrypoint": "cli",
                 \#(field)"updatedAt": 1791115200000}
                """#
        }

        /// Every process runs, and started before its file was written.
        private let running: (Int32) -> Date? = { _ in .distantPast }

        @Test func countsOnlySessionsThatWork() throws {
            let home = try TemporaryDirectory()
            defer { home.remove() }
            for (pid, state) in [
                (11, "busy"), (12, "idle"), (13, "waiting"), (14, nil), (15, "shell"),
                (16, "a status of a later version"),
            ] as [(Int32, String?)] {
                try home.write(status(pid, state), to: "sessions/\(pid).json")
            }
            func working(runsCommand: Bool) -> Set<Int32> {
                SessionRegistry.workingProcesses(
                    in: home.url, now: .reference(60), startTime: running,
                    runsCommand: { _ in runsCommand })
            }
            #expect(working(runsCommand: false) == [11, 16])
            // An agent that waits for tests or CI works too. One that waits for you does not.
            #expect(working(runsCommand: true) == [11, 12, 15, 16])
        }

        /// A development server that an agent started and nobody stopped runs for days.
        @Test func aCommandCountsForAnHour() throws {
            let home = try TemporaryDirectory()
            defer { home.remove() }
            for (pid, updated) in [(11, .reference()), (12, nil)] as [(Int32, Date?)] {
                let file = try home.write(
                    status(pid, "idle", since: updated), to: "sessions/\(pid).json")
                // Without its own time, the status is as old as the file.
                try FileManager.default.setAttributes(
                    [.modificationDate: Date.reference(updated == nil ? 0 : .hours(5))],
                    ofItemAtPath: file.path)
            }
            func working(at now: Date) -> Set<Int32> {
                SessionRegistry.workingProcesses(
                    in: home.url, now: now, startTime: running, runsCommand: { _ in true })
            }
            #expect(working(at: .reference(3_599)) == [11, 12])
            #expect(working(at: .reference(3_600)) == [])
        }

        /// Uses a real child process, started as Claude Code starts a command.
        @Test func findsTheShellOfACommand() async throws {
            let pid = getpid()
            // Each child waits until its own input ends. A process closes its end of a pipe
            // when a child starts, so two children cannot share one.
            func start(_ script: String) throws -> (Process, Pipe) {
                let (child, input) = (Process(), Pipe())
                child.executableURL = URL(filePath: "/bin/zsh")
                child.arguments = ["-c", script]
                child.standardInput = input
                try child.run()
                return (child, input)
            }
            func finish(_ child: (Process, Pipe)) throws {
                try child.1.fileHandleForWriting.close()
                child.0.waitUntilExit()
            }
            // An MCP server also runs in a shell.
            let server = try start("read line")
            #expect(!SessionRegistry.runsCommand(pid))
            let command = try start(
                "source /Users/me/.claude/shell-snapshots/snapshot-zsh-1.sh 2>/dev/null; read line")
            #expect(await waitUntil { SessionRegistry.runsCommand(pid) })
            try finish(command)
            #expect(!SessionRegistry.runsCommand(pid))
            try finish(server)
        }

        /// A crashed session leaves its file behind, still `busy`.
        @Test func aFileWithoutItsProcessDoesNotCount() throws {
            let home = try TemporaryDirectory()
            defer { home.remove() }
            for pid in [11, 12, 13] as [Int32] {
                let file = try home.write(status(pid, "busy"), to: "sessions/\(pid).json")
                try FileManager.default.setAttributes(
                    [.modificationDate: Date.reference()], ofItemAtPath: file.path)
            }
            let starts: [Int32: Date] = [
                11: .reference(-2),
                // Another process has the pid now: it started after the file last changed.
                12: .reference(2),
            ]
            #expect(SessionRegistry.workingProcesses(in: home.url) { starts[$0] } == [11])
        }

        @Test func otherFilesNeitherCountNorHideASession() throws {
            let home = try TemporaryDirectory()
            defer { home.remove() }
            #expect(SessionRegistry.workingProcesses(in: home.url, startTime: running).isEmpty)
            // Key files hold secrets. A pipe would block a plain read forever.
            try home.write(status(11, "busy"), to: "sessions/11.key")
            try home.write("{broken", to: "sessions/12.json")
            try home.write(
                status(13, "busy") + String(repeating: " ", count: SessionRegistry.maxFileBytes),
                to: "sessions/13.json")
            #expect(mkfifo(home.path("sessions/14.json").path, 0o600) == 0)
            try home.write(status(15, "busy"), to: "sessions/15.json")
            #expect(SessionRegistry.workingProcesses(in: home.url, startTime: running) == [15])
        }

        /// Uses the real process list: this test process works, and so does launchd.
        @Test func countsTheChosenFoldersAndEachSessionOnce() async throws {
            let harness = try ClaudeHarness()
            let main = try harness.directory(".claude")
            let work = try harness.directory(".claude-work")
            try harness.directory(".claude-old")
            try harness.home.write(
                status(getpid(), "busy"), to: ".claude/sessions/\(getpid()).json")
            try harness.home.write(status(1, "busy"), to: ".claude-old/sessions/1.json")
            // Users link folders between config dirs.
            try FileManager.default.createSymbolicLink(
                at: work.appending(path: "sessions"),
                withDestinationURL: main.appending(path: "sessions"))
            let provider = harness.provider(FakeHTTPClient { _ in .json(500, "{}") })

            func count(_ ids: Set<AccountID>) async -> Int? {
                await provider.workingSessionCount(for: harness.configuration) { accounts in
                    accounts.filter { ids.contains($0.id) }.map(\.directory)
                }
            }
            #expect(await count([]) == 0)
            #expect(await count(["claude"]) == 1)
            #expect(await count(["claude-work"]) == 1)
            #expect(await count(["claude", "claude-work"]) == 1)
            #expect(await count(["claude", "claude-work", "claude-old"]) == 2)
        }

        /// The folders hang, as on a stuck network volume, until the test releases them.
        @Test func aStuckFolderGivesNoCountAndHoldsOneThread() async throws {
            let harness = try ClaudeHarness()
            let http = FakeHTTPClient { _ in .json(500, "{}") }
            let release = Signal()
            defer { release.raise() }
            var limits = ClaudeLimits()
            limits.discovery = .milliseconds(100)
            let stuck = harness.provider(
                http, limits: limits,
                scan: { _, _ in
                    release.block()
                    return []
                })
            #expect(await stuck.workingSessionCount(for: harness.configuration) { _ in [] } == nil)

            // The next checks return at once, without one more thread on the folder.
            let scans = Locked(0)
            let next = harness.provider(
                http,
                scan: { _, _ in
                    scans.withLock { $0 += 1 }
                    return []
                })
            #expect(await next.workingSessionCount(for: harness.configuration) { _ in [] } == nil)
            #expect(scans.value == 0)

            release.raise()
            #expect(await waitUntil { !isStuck(harness) })
            #expect(await next.workingSessionCount(for: harness.configuration) { _ in [] } == 0)
        }

        private func isStuck(_ harness: ClaudeHarness) -> Bool {
            BlockingIO.history.isStuck("claude-sessions/\(harness.home.url.path)")
        }
    }
}
