// swift-tools-version: 6.4
import PackageDescription

// Layers, lowest first. A module imports only modules above it in this list.
//   AwakeDaemon   the root daemon that keeps the Mac awake, and the requests it takes
//   MeterDomain   values and pure rules
//   MeterPlatform operating-system adapters (HTTP, Keychain, files, processes, logs)
//   Provider*     one module per usage source
//   MeterApp      settings, refresh lifecycle, presentation models
//   MeterUI       SwiftUI views, status item, windows
// The Xcode app target in App/ links MeterUI and Sparkle. Its daemon target links only
// AwakeDaemon, so no other code of the app runs as root.

let strictSettings: [SwiftSetting] = [
    .enableUpcomingFeature("ExistentialAny"),
    .enableUpcomingFeature("MemberImportVisibility"),
]

let providers = [
    "ProviderClaude", "ProviderCodex", "ProviderCursor", "ProviderGrok", "ProviderAntigravity",
]

let package = Package(
    name: "ClaudeMeter",
    platforms: [.macOS(.v14)],
    products: [
        .library(name: "MeterUI", targets: ["MeterUI"]),
        .library(name: "AwakeDaemon", targets: ["AwakeDaemon"]),
    ],
    targets: [
        .target(name: "AwakeDaemon", swiftSettings: strictSettings),
        .target(name: "MeterDomain", swiftSettings: strictSettings),
        .target(
            name: "MeterPlatform",
            dependencies: ["AwakeDaemon", "MeterDomain"],
            swiftSettings: strictSettings,
            linkerSettings: [.linkedLibrary("sqlite3")]
        ),
        .target(
            name: "ProviderClaude",
            dependencies: ["MeterDomain", "MeterPlatform"],
            swiftSettings: strictSettings
        ),
        .target(
            name: "ProviderCodex",
            dependencies: ["MeterDomain", "MeterPlatform"],
            swiftSettings: strictSettings
        ),
        .target(
            name: "ProviderCursor",
            dependencies: ["MeterDomain", "MeterPlatform"],
            swiftSettings: strictSettings
        ),
        .target(
            name: "ProviderGrok",
            dependencies: ["MeterDomain", "MeterPlatform"],
            swiftSettings: strictSettings
        ),
        .target(
            name: "ProviderAntigravity",
            dependencies: ["MeterDomain", "MeterPlatform"],
            swiftSettings: strictSettings
        ),
        .target(
            name: "MeterApp",
            dependencies: ["MeterDomain", "MeterPlatform"] + providers.map { .target(name: $0) },
            swiftSettings: strictSettings
        ),
        .target(
            name: "MeterUI",
            dependencies: ["MeterDomain", "MeterApp"],
            resources: [.copy("Resources/Fonts"), .process("Resources/Images")],
            swiftSettings: strictSettings
        ),

        // Fakes and fixtures shared by test targets. Never linked into the app.
        .target(
            name: "MeterTestSupport",
            dependencies: ["MeterDomain", "MeterPlatform"],
            path: "Tests/MeterTestSupport",
            swiftSettings: strictSettings
        ),
        .testTarget(
            name: "AwakeDaemonTests",
            dependencies: ["AwakeDaemon"],
            swiftSettings: strictSettings
        ),
        .testTarget(
            name: "MeterDomainTests",
            dependencies: ["MeterDomain", "MeterTestSupport"],
            swiftSettings: strictSettings
        ),
        .testTarget(
            name: "MeterPlatformTests",
            dependencies: ["AwakeDaemon", "MeterPlatform", "MeterTestSupport"],
            swiftSettings: strictSettings
        ),
        .testTarget(
            name: "ProviderClaudeTests",
            dependencies: ["ProviderClaude", "MeterTestSupport"],
            swiftSettings: strictSettings
        ),
        .testTarget(
            name: "ProviderCodexTests",
            dependencies: ["ProviderCodex", "MeterTestSupport"],
            swiftSettings: strictSettings
        ),
        .testTarget(
            name: "ProviderCursorTests",
            dependencies: ["ProviderCursor", "MeterTestSupport"],
            swiftSettings: strictSettings
        ),
        .testTarget(
            name: "ProviderGrokTests",
            dependencies: ["ProviderGrok", "MeterTestSupport"],
            swiftSettings: strictSettings
        ),
        .testTarget(
            name: "ProviderAntigravityTests",
            dependencies: ["ProviderAntigravity", "MeterTestSupport"],
            swiftSettings: strictSettings
        ),
        .testTarget(
            name: "MeterAppTests",
            dependencies: ["MeterApp", "MeterTestSupport"],
            swiftSettings: strictSettings
        ),
        .testTarget(
            name: "MeterUITests",
            dependencies: ["MeterUI", "MeterTestSupport"],
            swiftSettings: strictSettings
        ),
        // Rules of the repository that the compiler does not check: module boundaries,
        // release invariants, and provider registration. It reads files; it links no app code
        // beyond MeterDomain and the names in AwakeDaemon.
        .testTarget(
            name: "RepositoryTests",
            dependencies: ["AwakeDaemon", "MeterDomain"],
            swiftSettings: strictSettings
        ),
    ]
)
