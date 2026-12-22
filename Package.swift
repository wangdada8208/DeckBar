// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "DeckBar",
    defaultLocalization: "en",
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
            name: "DeckBarCore",
            path: "Sources/DeckBarCore",
            resources: [
                .process("Resources")
            ]
        ),
        .target(
            name: "DeckBarMacOS",
            dependencies: ["DeckBarCore"],
            path: "Sources/DeckBarMacOS",
            resources: [
                .process("Resources")
            ]
        ),
        .executableTarget(
            name: "DeckBar",
            dependencies: ["DeckBarMacOS"],
            path: "Sources/DeckBar"
        ),
        .executableTarget(
            name: "DeckBarPowerHelper",
            dependencies: ["DeckBarMacOS"],
            path: "Sources/DeckBarPowerHelper"
        ),
        .testTarget(
            name: "DeckBarCoreTests",
            dependencies: ["DeckBarCore", "DeckBarMacOS"],
            path: "Tests/DeckBarCoreTests"
        )
    ]
)
