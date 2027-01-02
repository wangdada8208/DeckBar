// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "DeckBar",
    platforms: [
        .macOS(.v14)
    ],
    products: [
        .library(name: "DeckBarCore", targets: ["DeckBarCore"]),
        .executable(name: "DeckBar", targets: ["DeckBar"]),
        .executable(name: "DeckBarPowerHelper", targets: ["DeckBarPowerHelper"])
    ],
    targets: [
        .target(
            name: "DeckBarPowerHelperCore",
            path: "Sources/DeckBarPowerHelperCore"
        ),
        .target(
            name: "DeckBarCore",
            dependencies: ["DeckBarPowerHelperCore"],
            path: "Sources/DeckBarCore"
        ),
        .target(
            name: "DeckBarMacOS",
            dependencies: ["DeckBarCore", "DeckBarPowerHelperCore"],
            path: "Sources/DeckBarMacOS"
        ),
        .executableTarget(
            name: "DeckBar",
            dependencies: ["DeckBarMacOS"],
            path: "Sources/DeckBar"
        ),
        .executableTarget(
            name: "DeckBarPowerHelper",
            dependencies: ["DeckBarPowerHelperCore"],
            path: "Sources/DeckBarPowerHelper"
        ),
        .testTarget(
            name: "DeckBarCoreTests",
            dependencies: ["DeckBarCore", "DeckBarMacOS", "DeckBarPowerHelperCore"],
            path: "Tests/DeckBarCoreTests"
        )
    ]
)
