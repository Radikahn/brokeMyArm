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
        // Plays a game through the models with a real engine. See app/play-check.sh.
        .executableTarget(name: "play-check", dependencies: ["BrokeMyArmUI", .product(name: "BrokeMyArmCore", package: "core")]),
        .testTarget(name: "BrokeMyArmUITests", dependencies: [
            "BrokeMyArmUI", .product(name: "BrokeMyArmTestSupport", package: "core"), .product(name: "BrokeMyArmMCP", package: "core"),
        ]),
    ],
    swiftLanguageModes: [.v6]
)
