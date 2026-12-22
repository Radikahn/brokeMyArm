// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "BrokeMyArmCore",
    platforms: [.macOS(.v15)],
    products: [
        .library(name: "BrokeMyArmCore", targets: ["BrokeMyArmCore"]),
        .executable(name: "bma", targets: ["bma"]),
        .library(name: "BrokeMyArmMCP", targets: ["BrokeMyArmMCP"]),
        // Stand-ins for Wine and Windows programs, for this package's tests and the app's.
        .library(name: "BrokeMyArmTestSupport", targets: ["BrokeMyArmTestSupport"]),
    ],
    dependencies: [
        // Package.resolved, which is checked in, also pins the commit.
        .package(url: "https://github.com/apple/swift-argument-parser", exact: "1.8.2"),
    ],
    targets: [
        .target(name: "BrokeMyArmCore"),
        // The MCP server for assistants, which `bma mcp` runs.
        .target(name: "BrokeMyArmMCP", dependencies: ["BrokeMyArmCore"]),
        .executableTarget(
            name: "bma",
            dependencies: [
                "BrokeMyArmCore", "BrokeMyArmMCP",
                .product(name: "ArgumentParser", package: "swift-argument-parser"),
            ]
        ),
        .target(name: "BrokeMyArmTestSupport", dependencies: ["BrokeMyArmCore"]),
        .testTarget(name: "BrokeMyArmCoreTests", dependencies: ["BrokeMyArmCore", "BrokeMyArmTestSupport"]),
        .testTarget(name: "BrokeMyArmMCPTests", dependencies: ["BrokeMyArmMCP", "BrokeMyArmTestSupport"]),
    ],
    swiftLanguageModes: [.v6]
)
