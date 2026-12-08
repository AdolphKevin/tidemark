// swift-tools-version:5.9
import Foundation
import PackageDescription

let coreSources = [
    "alerts/Alerts.swift",
    "app/Format.swift",
    "quotes/Tdx.swift",
    "quotes/Tencent.swift",
    "watchlist/Models.swift",
]

let appSources = [
    "alerts/Notifier.swift",
    "app/AppDelegate.swift",
    "app/GlobalHotKey.swift",
    "app/Palette.swift",
    "app/Settings.swift",
    "app/StatusController.swift",
    "app/main.swift",
    "quotes/QuoteService.swift",
    "quotes/TdxClient.swift",
    "watchlist/WatchlistWindow.swift",
]

let testSources = [
    "alerts/tests/AlertTests.swift",
    "quotes/tests/TdxTests.swift",
    "quotes/tests/TidemarkCoreTests.swift",
]

// Files inside domain directories that are not Swift sources of any target.
let nonSourceFiles = [
    "app/Info.plist",
]

// All three targets share the package root. Keep unrelated root entries out of their scans.
let domainDirectories: Set<String> = ["alerts", "app", "quotes", "watchlist"]
let packageDirectory = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
let nonTargetPaths = try FileManager.default.contentsOfDirectory(atPath: packageDirectory.path)
    .filter { !$0.hasPrefix(".") && !domainDirectories.contains($0) }
    .sorted()

let package = Package(
    name: "Tidemark",
    platforms: [.macOS(.v13)],
    targets: [
        .target(
            name: "TidemarkCore",
            path: ".",
            exclude: nonTargetPaths + nonSourceFiles + appSources + testSources,
            sources: coreSources
        ),
        .executableTarget(
            name: "Tidemark",
            dependencies: ["TidemarkCore"],
            path: ".",
            exclude: nonTargetPaths + nonSourceFiles + coreSources + testSources,
            sources: appSources
        ),
        .testTarget(
            name: "TidemarkCoreTests",
            dependencies: ["TidemarkCore"],
            path: ".",
            exclude: nonTargetPaths + nonSourceFiles + coreSources + appSources,
            sources: testSources
        ),
    ]
)
