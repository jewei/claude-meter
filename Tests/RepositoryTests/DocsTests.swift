import Foundation
import MeterDomain
import Testing

/// Checks that keep the docs in step with the code. Remove a check with the doc it covers.
@Suite struct DocsTests {
    @Test(arguments: ProviderID.allCases)
    func everyProviderHasAContractDoc(_ provider: ProviderID) throws {
        let docs = try FileManager.default.contentsOfDirectory(
            atPath: Repository.root.appending(path: "docs/providers").path)
        #expect(
            docs.contains { $0.hasPrefix(provider.rawValue) && $0.hasSuffix(".md") },
            "Add docs/providers/\(provider.rawValue).md with the provider's external contracts and rules."
        )
    }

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
