// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "BrokeMyArmCore",
    platforms: [.macOS(.v15)],
    products: [
        .library(name: "BrokeMyArmCore", targets: ["BrokeMyArmCore"]),
        .executable(name: "bma", targets: ["bma"]),
        // Stand-ins for Wine and Windows programs, for this package's tests and the app's.
        .library(name: "BrokeMyArmTestSupport", targets: ["BrokeMyArmTestSupport"]),
    ],
    dependencies: [
        // Package.resolved, which is checked in, also pins the commit.
        .package(url: "https://github.com/apple/swift-argument-parser", exact: "1.8.2"),
    ],
    targets: [
        .target(name: "BrokeMyArmCore"),
        .executableTarget(
            name: "bma",
            dependencies: [
                "BrokeMyArmCore",
                .product(name: "ArgumentParser", package: "swift-argument-parser"),
            ]
        ),
        .target(name: "BrokeMyArmTestSupport", dependencies: ["BrokeMyArmCore"]),
        .testTarget(name: "BrokeMyArmCoreTests", dependencies: ["BrokeMyArmCore", "BrokeMyArmTestSupport"]),
    ],
    swiftLanguageModes: [.v6]
)
