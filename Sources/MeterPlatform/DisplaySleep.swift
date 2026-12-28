import Foundation

/// Turns the display off.
public enum DisplaySleep {
    private static let limit: Duration = .seconds(5)

    /// Turns the display off now, whatever other apps ask for. The screen then locks as set in
    /// System Settings.
    public static func start() async {
        let tool = LineProcess(
            executable: URL(filePath: "/usr/bin/pmset"), arguments: ["displaysleepnow"],
            environment: [:])
        do {
            try tool.start()
            // The output ends when the tool does.
            try await withDeadline(limit) { for try await _ in tool.lines {} }
        } catch {
            Log(.app).error("The display did not turn off", error)
        }
        await tool.stop()
    }
}
