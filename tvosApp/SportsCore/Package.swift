// swift-tools-version: 6.1

import PackageDescription

// The rules of the Sports tab, without UI, network or clock, so they can be compiled and tested
// on their own (scripts/sports-core-test.sh on Linux, `swift test` on a Mac).
let package = Package(
    name: "SportsCore",
    platforms: [
        .tvOS(.v18),
        .macOS(.v14),
    ],
    products: [
        .library(
            name: "SportsCore",
            targets: ["SportsCore"]
        ),
    ],
    targets: [
        .target(name: "SportsCore"),
        .testTarget(
            name: "SportsCoreTests",
            dependencies: ["SportsCore"],
            resources: [.copy("Fixtures")]
        ),
    ],
    swiftLanguageModes: [.v5]
)
