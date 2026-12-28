import AwakeDaemon
import Foundation
import Testing

/// The root daemon has its name in five files. When one differs, nothing fails to build: macOS
/// just does not start the daemon, or the app refuses it.
@Suite struct AwakeDaemonFilesTests {
    @Test(arguments: [
        ("com.jewei.claudemeter", "Release", "Debug"),
        ("com.jewei.claudemeter.debug", "Debug", "Release"),
    ])
    func eachBuildNamesItsDaemonTheSameEverywhere(
        app: String, configuration: String, other: String
    ) throws {
        let name = AwakeService.name(ofApp: app)
        let path = "App/LaunchDaemons/\(name).plist"
        let plist = try #require(
            PropertyListSerialization.propertyList(
                from: Data(Repository.text(path).utf8), format: nil) as? [String: Any])
        #expect(plist["Label"] as? String == name, "\(path): Label")
        #expect(
            plist["MachServices"] as? [String: Bool] == [name: true], "\(path): MachServices")
        #expect(
            plist["AssociatedBundleIdentifiers"] as? [String] == [app],
            "\(path): AssociatedBundleIdentifiers")

        let daemon = try Repository.text("Config/AwakeDaemon.xcconfig")
        let product = try #require(daemon.firstMatch(of: /\nPRODUCT_NAME = (\w+)\n/)?.1)
        #expect(
            plist["BundleProgram"] as? String == "Contents/MacOS/\(product)",
            "\(path): BundleProgram")
        // codesign signs the daemon with this name, and the app checks it.
        let config = "Config/AwakeDaemon-\(configuration).xcconfig"
        #expect(
            try Repository.text(config).contains("\nPRODUCT_BUNDLE_IDENTIFIER = \(name)\n"),
            "\(config): PRODUCT_BUNDLE_IDENTIFIER is not \(name)")
        let main = try Repository.text("App/AwakeDaemon/main.swift")
        #expect(main.contains("run(forApp: \"\(app)\")"), "App/AwakeDaemon/main.swift: \(app)")
        // Each app contains only its own daemon.
        #expect(
            try Repository.text("Config/\(other).xcconfig")
                .contains("\nEXCLUDED_SOURCE_FILE_NAMES = \(name).plist\n"),
            "Config/\(other).xcconfig copies \(name).plist")
    }
}
