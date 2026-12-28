import Foundation
import Testing

/// Rules of the code base that a compiler does not check. Each failure says what to do.
@Suite struct SourceRulesTests {
    /// Every module except MeterPlatform and AwakeDaemon, which has no other module to use, and
    /// the app target.
    static let systemFreeDirectories = [
        "Sources/MeterDomain", "Sources/ProviderClaude", "Sources/ProviderCodex",
        "Sources/ProviderCursor", "Sources/ProviderGrok", "Sources/ProviderAntigravity",
        "Sources/MeterApp", "Sources/MeterUI", "App/Sources",
    ]

    static let allCode = ["Sources", "Tests", "App"]

    @Test func theDomainModuleDoesNoInputOrOutput() throws {
        let pattern = try Regex(
            #"\b(FileManager|FileHandle|URLSession\w*|UserDefaults|ProcessInfo|Process|SecItem\w*|sqlite3_\w*|NotificationCenter|DispatchQueue)\b|\b(Data|String)\(contentsOf:"#
        )
        let found = try Repository.lines(in: ["Sources/MeterDomain"]).filter { $0.matches(pattern) }
        #expect(
            found.isEmpty,
            "\(report(found, "MeterDomain holds values and pure rules. Do the I/O in MeterPlatform or a provider and pass the result in."))"
        )
    }

    /// The adapters in MeterPlatform put a deadline on every wait and read files that other apps
    /// own safely (`LocalFile`), so nothing else calls these APIs.
    @Test func onlyThePlatformModuleCallsTheSystem() throws {
        let pattern = try Regex(
            #"\bURLSession\b|\bFileHandle\b|\bSecItem\w*|\bsqlite3_\w*|\bProcess\(\)|\b(Data|String)\(contentsOf:"#
        )
        let found = try Repository.lines(in: Self.systemFreeDirectories).filter {
            $0.matches(pattern)
        }
        #expect(
            found.isEmpty,
            "\(report(found, "Use the MeterPlatform adapter (HTTPClient, Keychain, LocalFile, SQLiteReader, LineProcess, BlockingIO), which has a deadline."))"
        )
    }

    /// The app writes only its own files.
    @Test func onlyKnownFilesWrite() throws {
        let writers: Set = [
            // The reading archive in Application Support.
            "Sources/MeterApp/Storage/ReadingArchive.swift",
            // A temporary folder for the Antigravity CLI, removed after the run.
            "Sources/ProviderAntigravity/AntigravityCommand.swift",
        ]
        let pattern = try Regex(
            #"\.write\(to:|createFile\(|createDirectory\(|removeItem\(|moveItem\("#)
        let found = try Repository.lines(in: Self.systemFreeDirectories).filter {
            !writers.contains($0.path) && $0.matches(pattern)
        }
        #expect(
            found.isEmpty,
            "\(report(found, "The app never writes, moves, or deletes files of another app. Write only app-owned files, and add the file to `writers` with its reason."))"
        )
    }

    @Test func everyPreferenceLivesInSettings() throws {
        let pattern = try Regex(#"\bUserDefaults\b|@AppStorage|@SceneStorage"#)
        let found = try Repository.lines(in: Self.systemFreeDirectories).filter {
            $0.matches(pattern)
        }
        #expect(
            found.isEmpty,
            "\(report(found, "Add a property with a default to `Settings` (Sources/MeterApp/Settings/Settings.swift). Stored JSON without it decodes with the default."))"
        )
    }

    @Test func everyLogGoesThroughLog() throws {
        let pattern = try Regex(#"\b(print|debugPrint|dump|NSLog|os_log)\(|\bLogger\("#)
        let found = try Repository.lines(in: ["Sources", "App"]).filter {
            $0.path != "Sources/MeterPlatform/Log.swift" && $0.matches(pattern)
        }
        #expect(
            found.isEmpty,
            "\(report(found, "Log through `Log`, which redacts the text. Log faults and state changes, not routine success."))"
        )
    }

    @Test func everyUncheckedSendableNamesItsGuard() throws {
        var found: [SourceLine] = []
        for path in Repository.swiftFiles(in: Self.allCode) {
            let lines = try Repository.lines(of: path)
            for (index, line) in lines.enumerated() where line.code.contains("@unchecked Sendable")
            {
                let comment = lines[..<index].reversed().prefix { $0.isComment }
                if !comment.contains(where: { $0.text.contains("`@unchecked Sendable`:") }) {
                    found.append(line)
                }
            }
        }
        #expect(
            found.isEmpty,
            "\(report(found, "Start the comment above the declaration with `@unchecked Sendable`: and name the lock or queue that guards the state."))"
        )
    }

    @Test func namesSayWhatThingsAre() throws {
        let pattern = try Regex(
            #"\b(class|struct|enum|actor|protocol|typealias|extension)\s+\w*(Manager|Helpers?|Utils?|Utilities)\b"#
        )
        let found = try Repository.lines(in: Self.allCode).filter { $0.matches(pattern) }
        #expect(
            found.isEmpty,
            "\(report(found, "Name the type for what it is. No Manager, Helper, or Utils."))")
    }

    @Test func testsNeverTouchTheRealSystem() throws {
        let allowed: Set = [
            // Reads the real home path only to prove that the log file is elsewhere.
            "Tests/MeterPlatformTests/LogTests.swift",
            // Proves that the real Keychain fails closed in a test process.
            "Tests/MeterPlatformTests/SystemKeychainTests.swift",
        ]
        let pattern = try Regex(
            #"UserDefaults\.standard|URLSession\.shared|URLSessionHTTPClient\.shared|\bSecItem\w*|SystemKeychain\(|homeDirectoryForCurrentUser|NSHomeDirectory\(\)"#
        )
        let found = try Repository.lines(in: ["Tests"]).filter {
            !allowed.contains($0.path) && $0.matches(pattern)
        }
        #expect(
            found.isEmpty,
            "\(report(found, "Inject a fake: FakeHTTPClient, FakeKeychain, MemoryStore, or TemporaryDirectory (Tests/MeterTestSupport)."))"
        )
    }

    @Test func onlyCompositionImportsProviders() throws {
        let pattern = try Regex(#"^\s*(@testable\s+)?import\s+Provider"#)
        let found = try Repository.lines(in: ["Sources/MeterApp", "Sources/MeterUI", "App/Sources"])
            .filter { !$0.path.hasPrefix("Sources/MeterApp/Composition/") && $0.matches(pattern) }
        #expect(
            found.isEmpty,
            "\(report(found, "Only Sources/MeterApp/Composition names provider modules. Elsewhere, use ProviderUsage and the provider protocols, so wire types stay in their module."))"
        )
    }

    @Test func onlyTheInterfaceImportsUIFrameworks() throws {
        // Watches the display's sleep and wake through NSWorkspace.
        let allowed: Set = ["Sources/MeterPlatform/DisplaySleepMonitor.swift"]
        let pattern = try Regex(#"^\s*import\s+(SwiftUI|AppKit)\b"#)
        let found = try Repository.lines(in: [
            "Sources/AwakeDaemon", "Sources/MeterDomain", "Sources/MeterPlatform",
            "Sources/MeterApp", "Sources/ProviderClaude", "Sources/ProviderCodex",
            "Sources/ProviderCursor",
            "Sources/ProviderGrok", "Sources/ProviderAntigravity",
        ]).filter { !allowed.contains($0.path) && $0.matches(pattern) }
        #expect(
            found.isEmpty,
            "\(report(found, "Views belong in MeterUI. Put the decision in Sources/MeterApp/Presentation as a pure function with a test, and render it in MeterUI."))"
        )
    }

    /// Files over the limit when the rule started. Each may shrink, never grow.
    static let longFiles = [
        "Sources/MeterPlatform/History/JSONLineScanner.swift": 607,
        "Sources/MeterPlatform/History/HistoryScanner.swift": 594,
        "Sources/ProviderCodex/History/CodexLogLine.swift": 475,
        "Sources/MeterPlatform/LineProcess.swift": 358,
        "Sources/ProviderCodex/CodexProvider.swift": 337,
        "Sources/MeterPlatform/History/FileCursor.swift": 325,
        "Sources/MeterPlatform/BlockingIO.swift": 321,
        "Sources/ProviderClaude/History/ClaudeLogLine.swift": 315,
        "Sources/ProviderCursor/CursorProvider.swift": 311,
        "Sources/ProviderGrok/History/GrokUpdateLine.swift": 308,
        "Sources/ProviderCursor/CursorTokenCSV.swift": 308,
        "Sources/MeterApp/Composition/ClaudeSettingsModel.swift": 306,
        "Sources/ProviderClaude/ManualLogin.swift": 303,
    ]

    @Test func sourceFilesStayShort() throws {
        var found: [String] = []
        for path in Repository.swiftFiles(in: ["Sources", "App"]) {
            let count = try Repository.lines(of: path).count - 1
            let limit = Self.longFiles[path] ?? 300
            if count > limit {
                found.append(
                    "\(path):1: \(count) lines, limit \(limit). Split it: one main type per file, named after it."
                )
            }
        }
        #expect(found.isEmpty, "\(found.joined(separator: "\n"))")
    }
}
