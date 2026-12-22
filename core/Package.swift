// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "BrokeMyArmCore",
    platforms: [.macOS(.v15)],
    products: [
        .library(name: "BrokeMyArmCore", targets: ["BrokeMyArmCore"]),
        .executable(name: "bma", targets: ["bma"]),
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
        .testTarget(name: "BrokeMyArmCoreTests", dependencies: ["BrokeMyArmCore"]),
    ],
    swiftLanguageModes: [.v6]
)
