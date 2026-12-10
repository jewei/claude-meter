import Foundation
import MeterDomain
import Testing

/// Checks that keep the README, links, and file names in step with the code.
@Suite struct DocsTests {
    /// The Markdown files at the root and under `docs`, and the other text files that cite
    /// docs by path.
    private static func textFiles() -> [String] {
        let manager = FileManager.default
        let root = (try? manager.contentsOfDirectory(atPath: Repository.root.path)) ?? []
        let docs = manager.enumerator(atPath: Repository.root.appending(path: "docs").path)
        var paths = root.filter { $0.hasSuffix(".md") }
        while let file = docs?.nextObject() as? String {
            if file.hasSuffix(".md") { paths.append("docs/\(file)") }
        }
        return paths + ["Makefile", "scripts/release.sh", ".github/workflows/ci.yml"]
    }

    /// A doc named by path exists, so deleting a doc leaves no citation of it behind.
    @Test func everyNamedDocExists() throws {
        let docPath = /docs\/[A-Za-z0-9_\/.-]+\.(?:md|png)/
        var cited = try Repository.lines(in: ["Sources", "Tests", "App/Sources"]).map {
            (place: "\($0.path):\($0.number)", text: $0.text)
        }
        for path in Self.textFiles() {
            cited.append((place: path, text: try Repository.text(path)))
        }
        var missing: [String] = []
        for (place, text) in cited {
            for match in text.matches(of: docPath) where !Repository.exists(String(match.0)) {
                missing.append("\(place): \(match.0)")
            }
        }
        #expect(missing.isEmpty, "Cite a doc that exists, or drop the citation: \(missing)")
    }

    /// A relative Markdown link leads to a file.
    @Test func everyMarkdownLinkLeadsToAFile() throws {
        let link = /\]\(([^)\s#:]+)(?:#[^)]*)?\)/
        var broken: [String] = []
        for path in Self.textFiles() where path.hasSuffix(".md") {
            let folder = (path as NSString).deletingLastPathComponent
            for match in try Repository.text(path).matches(of: link) {
                let target = folder.isEmpty ? String(match.1) : "\(folder)/\(match.1)"
                if !Repository.exists(target) { broken.append("\(path): \(match.1)") }
            }
        }
        #expect(broken.isEmpty, "Fix or remove these links: \(broken)")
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
            "\(found) would load as agent memory. Rename it."
        )
    }
}
