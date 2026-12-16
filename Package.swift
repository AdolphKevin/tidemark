// swift-tools-version:5.9
import Foundation
import PackageDescription

let coreSources = [
    "alerts/Alerts.swift",
    "app/Format.swift",
    "app/Shortcut.swift",
    "quotes/Market.swift",
    "quotes/Tdx.swift",
    "quotes/TdxClient.swift",
    "quotes/Tencent.swift",
    "watchlist/Models.swift",
]

let appSources = [
    "alerts/AlertBadge.swift",
    "alerts/Notifier.swift",
    "app/AppDelegate.swift",
    "app/DockPresence.swift",
    "app/GlobalHotKey.swift",
    "app/MenuBarIcon.swift",
    "app/MenuChip.swift",
    "app/Palette.swift",
    "app/Settings.swift",
    "app/SettingsWindow.swift",
    "app/StatusController.swift",
    "app/main.swift",
    "chart/StructureCenter.swift",
    "chart/StructureWindow.swift",
    "quotes/QuoteService.swift",
    "quotes/ThreeDayLows.swift",
    "watchlist/BoardBadge.swift",
    "watchlist/WatchlistWindow.swift",
]

let testSources = [
    "alerts/tests/AlertTests.swift",
    "app/tests/ShortcutTests.swift",
    "bars/tests/BarHistoryTests.swift",
    "bars/tests/ThreeDayLowTests.swift",
    "quotes/tests/MarketTests.swift",
    "quotes/tests/TdxTests.swift",
    "quotes/tests/TidemarkCoreTests.swift",
]

// Files inside domain directories that are not Swift sources of any target.
let nonSourceFiles = [
    "app/Info.plist",
    "app/icon",  // 图标和生成它的脚本，由 build.sh 拷进应用
]

let structureSources = [
    "bars/DailyHistory.swift",
    "bars/LiveMinutes.swift",
    "bars/MarketData.swift",
    "bars/MarketHTTP.swift",
    "bars/SinaRights.swift",
    "bars/StructureCache.swift",
    "bars/StructureService.swift",
    "bars/TdxBars.swift",
    "bars/TdxDaily.swift",
    "bars/TencentBars.swift",
    "bars/ThreeDayLow.swift",
    "structure/view/RustStructure.swift",
]

let cliSources = ["cli/main.swift"]
let structureNonSources = ["chart/web", "bars/Cargo.toml", "bars/src", "structure/czsc-core", "structure/replay",
                           "structure/view/Cargo.toml", "structure/view/include", "structure/view/src"]

// File lists keep the package organized by domain.
let domainDirectories: Set<String> = ["alerts", "app", "bars", "chart", "cli", "quotes", "structure", "watchlist"]
let packageDirectory = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
let nonTargetPaths = try FileManager.default.contentsOfDirectory(atPath: packageDirectory.path)
    .filter { !$0.hasPrefix(".") && !domainDirectories.contains($0) }
    .sorted()

let rustArchive = packageDirectory.appendingPathComponent("target/release/libtidemark_structure.a").path

let swiftSources = coreSources + appSources + testSources + structureSources + cliSources
let sharedExclusions = nonTargetPaths + nonSourceFiles + structureNonSources

func excludingOtherSources(_ sources: [String]) -> [String] {
    let selected = Set(sources)
    return sharedExclusions + swiftSources.filter { !selected.contains($0) }
}

let package = Package(
    name: "Tidemark",
    platforms: [.macOS(.v13)],
    products: [
        .executable(name: "tidemark-cli", targets: ["tidemark-cli"]),
    ],
    targets: [
        .systemLibrary(name: "CTidemarkStructure", path: "structure/view/include"),
        .executableTarget(
            name: "tidemark-cli",
            dependencies: ["TidemarkCore"],
            path: "cli",
            sources: ["main.swift"]
        ),
        .target(
            name: "TidemarkCore",
            dependencies: ["CTidemarkStructure"],
            path: ".",
            exclude: excludingOtherSources(coreSources + structureSources),
            sources: coreSources + structureSources,
            linkerSettings: [.unsafeFlags([rustArchive])]
        ),
        .executableTarget(
            name: "Tidemark",
            dependencies: ["TidemarkCore"],
            path: ".",
            exclude: excludingOtherSources(appSources),
            sources: appSources
        ),
        .testTarget(
            name: "TidemarkCoreTests",
            dependencies: ["TidemarkCore"],
            path: ".",
            exclude: excludingOtherSources(testSources),
            sources: testSources
        ),
    ]
)
