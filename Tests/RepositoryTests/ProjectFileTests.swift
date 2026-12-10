import Foundation
import Testing

@Suite struct ProjectFileTests {
    /// Build settings live in `Config/*.xcconfig`, where a diff shows them.
    @Test func theProjectFileSetsNoBuildSettings() throws {
        let project = try Repository.text("ClaudeMeter.xcodeproj/project.pbxproj")
        let settings = project.matches(of: /buildSettings = \{([^}]*)\};/).map(\.1)
        #expect(!settings.isEmpty)
        #expect(
            settings.allSatisfy { $0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty },
            "project.pbxproj sets a build setting. Move it to Config/Base.xcconfig (or Debug/Release.xcconfig)."
        )
    }
}
