import Foundation
import MeterDomain
import Testing

/// Checks that keep the README and file names in step with the code.
@Suite struct DocsTests {
    @Test(arguments: ProviderID.allCases)
    func theReadmeNamesEveryProvider(_ provider: ProviderID) throws {
        #expect(
            try Repository.text("README.md").contains(provider.displayName),
            "README.md: name \(provider.displayName) in the first paragraph, the features, the privacy paragraph, and the affiliation line."
        )
    }

    /// On a case-insensitive disk, any file named `claude.md` loads as a `CLAUDE.md` memory file.
    @Test func noDocIsNamedLikeAMemoryFile() {
        var found: [String] = []
        for directory in ["docs", "Sources", "Tests", "App", "scripts", "Config"] {
            let files = FileManager.default.enumerator(
                atPath: Repository.root.appending(path: directory).path)
            while let file = files?.nextObject() as? String {
                let name = (file as NSString).lastPathComponent.lowercased()
                if name == "claude.md" || name == "agents.md" {
                    found.append("\(directory)/\(file)")
                }
            }
        }
        #expect(
            found.isEmpty,
            "\(found) would load as agent memory. Rename it (Claude's provider doc is claude-oauth.md)."
        )
    }
}
