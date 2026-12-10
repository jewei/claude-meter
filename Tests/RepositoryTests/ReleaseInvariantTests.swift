import Foundation
import Testing

/// Values that every installed copy depends on to identify, verify, and update the app.
/// Only the maintainer changes them, together with this test (docs/releasing.md).
@Suite struct ReleaseInvariantTests {
    static let maintainerOnly =
        "is a release invariant: installed copies depend on it. Only the maintainer changes it (docs/releasing.md)."

    @Test func theAppIdentityIsFixed() throws {
        let config = try Repository.text("Config/Base.xcconfig")
        #expect(
            config.contains("PRODUCT_BUNDLE_IDENTIFIER = com.jewei.claudemeter\n"),
            "The bundle identifier \(Self.maintainerOnly)")
        #expect(
            config.contains("DEVELOPMENT_TEAM = 4L4SS26L9J\n"),
            "The team \(Self.maintainerOnly)")
    }

    @Test func theUpdateFeedAndKeysAreFixed() throws {
        let plist = try Repository.text("App/Info.plist")
        let expected = [
            "SUFeedURL": "https://raw.githubusercontent.com/jewei/claude-meter/main/appcast.xml",
            "SUPublicEDKey": "Ns9aeDpiL/p7DCVX4TRw4OnqkmZs0y6+7afPO+i1vPM=",
            "ClaudeMeterUpdateRequirement":
                #"anchor apple generic and certificate 1[field.1.2.840.113635.100.6.2.6] and certificate leaf[field.1.2.840.113635.100.6.1.13] and certificate leaf[subject.OU] = "4L4SS26L9J""#,
        ]
        for (key, value) in expected {
            let entry =
                "<key>\(key)</key>\n\t<string>\(value.replacing("\"", with: "&quot;"))</string>"
            let plain = "<key>\(key)</key>\n\t<string>\(value)</string>"
            #expect(plist.contains(entry) || plist.contains(plain), "\(key) \(Self.maintainerOnly)")
        }
    }

    @Test func sparkleStaysPinned() throws {
        let resolved = try Repository.text(
            "ClaudeMeter.xcodeproj/project.xcworkspace/xcshareddata/swiftpm/Package.resolved")
        let project = try Repository.text("ClaudeMeter.xcodeproj/project.pbxproj")
        #expect(
            resolved.contains(#""version" : "2.9.3""#),
            "The Sparkle version in Package.resolved \(Self.maintainerOnly)")
        #expect(
            project.contains("kind = exactVersion;\n\t\t\t\tversion = 2.9.3;"),
            "The exact Sparkle version in project.pbxproj \(Self.maintainerOnly)")
    }

    /// Sparkle offers an item only when its build is greater than the installed one.
    @Test func theBuildNumberIsNeverBelowThePublishedBuilds() throws {
        let version = try Repository.text("Config/Version.xcconfig")
        let build = try #require(
            version.firstMatch(of: /CURRENT_PROJECT_VERSION = (\d+)/).flatMap { Int($0.1) })
        let published = try Self.appcastItems().map(\.build)
        let newest = try #require(published.max())
        #expect(
            build >= newest,
            "CURRENT_PROJECT_VERSION \(build) is below build \(newest) in appcast.xml. It only grows; the release commit sets it (docs/releasing.md)."
        )
    }

    /// The feed keeps every release, and 3.1.3, the bridge from 2.x. Only scripts/release.sh
    /// adds items; the maintainer's recovery procedure is the one exception.
    @Test func theFeedKeepsEveryRelease() throws {
        let changelog = try Repository.text("CHANGELOG.md")
        let released = changelog.matches(of: /\n## \[(\d+\.\d+\.\d+)\]/).map { String($0.1) }
        let items = Set(try Self.appcastItems().map(\.version))
        for version in released + ["3.1.3"] {
            #expect(
                items.contains(version),
                "appcast.xml has no item for \(version). Only scripts/release.sh edits the feed, and it keeps every item."
            )
        }
    }

    @Test func theChangelogStartsWithUnreleased() throws {
        let changelog = try Repository.text("CHANGELOG.md")
        let first = changelog.firstMatch(of: /\n## \[([^\]]+)\]/).map { String($0.1) }
        #expect(
            first == "Unreleased",
            "CHANGELOG.md must keep `## [Unreleased]` above the newest release; it becomes the next release notes."
        )
    }

    static func appcastItems() throws -> [(version: String, build: Int)] {
        let feed = try Repository.text("appcast.xml")
        return feed.matches(
            of: /<sparkle:version>(\d+)<\/sparkle:version>\s*<sparkle:shortVersionString>([^<]+)</
        ).compactMap { match in Int(match.1).map { (String(match.2), $0) } }
    }
}
