import Foundation

/// Turns the display off.
public enum DisplaySleep {
    private static let limit: Duration = .seconds(5)

    /// Asks macOS to turn the display off now, also while another app keeps it on. The screen
    /// then locks as set in System Settings. macOS can ignore this without an error.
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
