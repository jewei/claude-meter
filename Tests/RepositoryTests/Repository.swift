import Foundation

/// The checkout that these tests read. They read tracked text files only, never write.
enum Repository {
    static let root = URL(fileURLWithPath: #filePath)
        .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()

    static func text(_ path: String) throws -> String {
        try String(contentsOf: root.appending(path: path), encoding: .utf8)
    }

    static func exists(_ path: String) -> Bool {
        FileManager.default.fileExists(atPath: root.appending(path: path).path)
    }

    /// Repository-relative paths of the Swift files under `directories`, sorted. These tests
    /// are left out: they quote the patterns that they ban.
    static func swiftFiles(in directories: [String]) -> [String] {
        let prefix = root.standardizedFileURL.path + "/"
        var paths: [String] = []
        for directory in directories {
            let url = root.appending(path: directory)
            let files = FileManager.default.enumerator(at: url, includingPropertiesForKeys: nil)
            while let file = files?.nextObject() as? URL {
                let path = String(file.standardizedFileURL.path.dropFirst(prefix.count))
                guard file.pathExtension == "swift", !path.hasPrefix("Tests/RepositoryTests/")
                else { continue }
                paths.append(path)
            }
        }
        return paths.sorted()
    }

    /// The lines of one file.
    static func lines(of path: String) throws -> [SourceLine] {
        try text(path).split(separator: "\n", omittingEmptySubsequences: false).enumerated().map {
            SourceLine(path: path, number: $0.offset + 1, text: String($0.element))
        }
    }

    /// Every line of Swift code, read once for all tests.
    private static let corpus: Result<[SourceLine], any Error> = Result {
        try swiftFiles(in: ["Sources", "Tests", "App/Sources"]).flatMap(lines(of:))
    }

    /// The lines of the Swift files under `directories`.
    static func lines(in directories: [String]) throws -> [SourceLine] {
        try corpus.get().filter { line in
            directories.contains { line.path.hasPrefix($0 + "/") }
        }
    }
}

/// One line of a Swift file.
struct SourceLine: Sendable {
    let path: String
    let number: Int
    let text: String
    /// The line without string literals and `//` comments, so a rule matches only code.
    let code: String

    init(path: String, number: Int, text: String) {
        self.path = path
        self.number = number
        self.text = text
        var code = text
        if code.contains("\"") { code = code.replacing(/"(?:[^"\\]|\\.)*"/, with: "\"\"") }
        if let comment = code.firstRange(of: "//") { code = String(code[..<comment.lowerBound]) }
        self.code = code
    }

    var location: String { "\(path):\(number)" }

    var isComment: Bool { text.trimmingCharacters(in: .whitespaces).hasPrefix("//") }

    /// Uses simple word boundaries: Unicode boundaries see `FileManager.default` as one word.
    func matches(_ pattern: Regex<AnyRegexOutput>) -> Bool {
        code.contains(pattern.wordBoundaryKind(.simple))
    }
}

/// A finding in the form `path:line: message`, so a failure reads like a compiler error.
func report(_ lines: [SourceLine], _ message: String) -> String {
    lines.map { "\($0.location): \(message)" }.joined(separator: "\n")
}
