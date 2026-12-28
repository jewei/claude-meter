import Foundation
import MeterPlatform

/// The Claude Code sessions that run on this Mac.
///
/// Each running session keeps a small status file, `sessions/<pid>.json`, in its config dir.
/// The documented way to read them is `claude agents --json`, which costs a `claude` process
/// for every check, so this reads the same fields from the files. The `.key` files beside
/// them hold secrets and are never opened.
enum SessionRegistry {
    /// Real status files are under 1 KB.
    static let maxFileBytes = 64 * 1024

    /// How long a command that an agent left running counts as work after the agent's turn
    /// ended. Agents wait for tests and CI this way, and nearly every wait is shorter. A
    /// development server that nobody stopped runs for days.
    static let commandLimit: TimeInterval = 60 * 60

    private struct Entry: Decodable {
        let pid: Int32
        /// The documented values are `busy`, `idle`, and `waiting` (for the user). A session
        /// whose own turn ended stays busy while its agents run. The files hold more values:
        /// `shell` is a terminal session whose turn ended while a background command runs.
        /// A session without a terminal, as other apps start it, is `idle` then. Missing for a
        /// moment while the session starts.
        let status: String?
        /// Milliseconds since 1970. The file itself also changes at other times.
        let statusUpdatedAt: Double?

        enum Activity {
            case works
            /// The turn ended, and a background command may still run.
            case mayWaitForCommand
            case doesNotWork
        }

        /// An unknown status counts as work: too much work only delays sleep, and too little
        /// stops an agent.
        var activity: Activity {
            switch status {
            case nil, "waiting": .doesNotWork
            case "idle", "shell": .mayWaitForCommand
            default: .works
            }
        }
    }

    /// The process ids of the sessions in config dir `directory` that work now, or that wait
    /// for a command they left running.
    ///
    /// A session that crashed leaves its file behind, so its process must still run. The
    /// system reuses process ids: a process that started after the file last changed did not
    /// write it, so it is another one.
    static func workingProcesses(
        in directory: URL, now: Date = Date(),
        startTime: (Int32) -> Date? = RunningProcess.startTime(of:),
        runsCommand: (Int32) -> Bool = runsCommand
    ) -> Set<Int32> {
        let folder = directory.appending(path: "sessions", directoryHint: .isDirectory)
        // No folder: no session has run in this config dir. Listing by path follows a link, as
        // listing by URL does not.
        let names = (try? FileManager.default.contentsOfDirectory(atPath: folder.path)) ?? []
        let decoder = JSONDecoder()
        var working: Set<Int32> = []
        for name in names where name.hasSuffix(".json") {
            let file = folder.appending(path: name)
            guard let data = try? LocalFile.read(file, maxBytes: maxFileBytes),
                let entry = try? decoder.decode(Entry.self, from: data),
                entry.activity != .doesNotWork,
                let attributes = try? FileManager.default.attributesOfItem(atPath: file.path),
                let changed = attributes[.modificationDate] as? Date,
                let processStart = startTime(entry.pid), processStart <= changed
            else { continue }
            if entry.activity == .mayWaitForCommand {
                let ended =
                    entry.statusUpdatedAt.map { Date(timeIntervalSince1970: $0 / 1_000) }
                    ?? changed
                guard now.timeIntervalSince(ended) < commandLimit, runsCommand(entry.pid)
                else { continue }
            }
            working.insert(entry.pid)
        }
        return working
    }

    /// Whether the session `pid` has a command running. Claude Code runs each command in a
    /// shell that first loads a snapshot of the user's shell settings; its other children, such
    /// as MCP servers, do not.
    static func runsCommand(_ pid: Int32) -> Bool {
        RunningProcess.children(of: pid).contains { child in
            let arguments = RunningProcess.arguments(of: child) ?? []
            return arguments.contains { $0.contains("/shell-snapshots/") }
        }
    }
}
