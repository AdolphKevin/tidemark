// swift-tools-version:5.9
import PackageDescription

let package = Package(
    name: "Tidemark",
    platforms: [.macOS(.v13)],
    targets: [
        .target(name: "TidemarkCore"),
        .executableTarget(name: "Tidemark", dependencies: ["TidemarkCore"]),
        .testTarget(name: "TidemarkCoreTests", dependencies: ["TidemarkCore"]),
    ]
)
