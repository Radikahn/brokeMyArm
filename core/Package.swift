// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "BrokeMyArmCore",
    platforms: [.macOS(.v15)],
    products: [
        .library(name: "BrokeMyArmCore", targets: ["BrokeMyArmCore"]),
        .executable(name: "bma", targets: ["bma"]),
        .library(name: "BrokeMyArmMCP", targets: ["BrokeMyArmMCP"]),
        // Writes logs. It has to be next to any program that starts Windows programs.
        .executable(name: "bma-log", targets: ["bma-log"]),
        // Stand-ins for Wine and Windows programs, for this package's tests and the app's.
        .library(name: "BrokeMyArmTestSupport", targets: ["BrokeMyArmTestSupport"]),
    ],
    dependencies: [
        // Package.resolved, which is checked in, also pins the commit.
        .package(url: "https://github.com/apple/swift-argument-parser", exact: "1.8.2"),
    ],
    targets: [
        // Small and without Foundation, because one of these runs beside every game.
        .target(name: "LogWriting"),
        .executableTarget(name: "bma-log", dependencies: ["LogWriting"]),
        .target(name: "BrokeMyArmCore", dependencies: ["LogWriting"]),
        // The MCP server for assistants, which `bma mcp` runs.
        .target(name: "BrokeMyArmMCP", dependencies: ["BrokeMyArmCore"]),
        .executableTarget(
            name: "bma",
            dependencies: [
                "BrokeMyArmCore", "BrokeMyArmMCP", "bma-log",
                .product(name: "ArgumentParser", package: "swift-argument-parser"),
            ]
        ),
        .target(name: "BrokeMyArmTestSupport", dependencies: ["BrokeMyArmCore"]),
        .testTarget(name: "BrokeMyArmCoreTests", dependencies: ["BrokeMyArmCore", "BrokeMyArmTestSupport", "LogWriting", "bma-log"]),
        .testTarget(name: "BrokeMyArmMCPTests", dependencies: ["BrokeMyArmMCP", "BrokeMyArmTestSupport"]),
    ],
    swiftLanguageModes: [.v6]
)
