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

    private struct Entry: Decodable {
        let pid: Int32
        /// The documented values are `busy`, `idle`, and `waiting` (for the user). A session
        /// whose own turn ended stays busy while its agents run. The files hold more values:
        /// `shell` is a terminal session whose turn ended while a background command runs,
        /// which `claude agents --json` reports as `busy`. Missing for a moment while the
        /// session starts.
        let status: String?

        /// An unknown status counts as work: a number that is too high is noticed, and one
        /// that is too low hides a running agent.
        var isWorking: Bool {
            switch status {
            case nil, "idle", "waiting": false
            default: true
            }
        }
    }

    /// The process ids of the sessions in config dir `directory` that work now.
    ///
    /// A session that crashed leaves its file behind, so its process must still run. The
    /// system reuses process ids: a process that started after the file last changed did not
    /// write it, so it is another one.
    static func workingProcesses(
        in directory: URL, startTime: (Int32) -> Date? = RunningProcess.startTime(of:)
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
                let entry = try? decoder.decode(Entry.self, from: data), entry.isWorking,
                let attributes = try? FileManager.default.attributesOfItem(atPath: file.path),
                let changed = attributes[.modificationDate] as? Date,
                let processStart = startTime(entry.pid), processStart <= changed
            else { continue }
            working.insert(entry.pid)
        }
        return working
    }
}
