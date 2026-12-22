// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "BrokeMyArm",
    platforms: [.macOS(.v15)],
    dependencies: [.package(path: "../core")],
    targets: [
        // Models and views. A library, so that tests and `pictures` can use them.
        .target(name: "BrokeMyArmUI", dependencies: [.product(name: "BrokeMyArmCore", package: "core")]),
        .executableTarget(name: "BrokeMyArm", dependencies: ["BrokeMyArmUI"]),
        // Draws the windows with invented games into PNG files. See app/README.md.
        .executableTarget(name: "pictures", dependencies: ["BrokeMyArmUI", .product(name: "BrokeMyArmTestSupport", package: "core")]),
        .testTarget(name: "BrokeMyArmUITests", dependencies: ["BrokeMyArmUI", .product(name: "BrokeMyArmTestSupport", package: "core")]),
    ],
    swiftLanguageModes: [.v6]
)
