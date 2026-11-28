// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "DeckBar",
    platforms: [
        .macOS(.v14)
    ],
    products: [
        .library(name: "DeckBarCore", targets: ["DeckBarCore"]),
        .executable(name: "DeckBar", targets: ["DeckBar"])
    ],
    targets: [
        .target(
            name: "DeckBarCore",
            path: "Sources/DeckBarCore"
        ),
        .target(
            name: "DeckBarMacOS",
            dependencies: ["DeckBarCore"],
            path: "Sources/DeckBarMacOS"
        ),
        .executableTarget(
            name: "DeckBar",
            dependencies: ["DeckBarMacOS"],
            path: "Sources/DeckBar"
        ),
        .testTarget(
            name: "DeckBarCoreTests",
            dependencies: ["DeckBarCore"],
            path: "Tests/DeckBarCoreTests"
        )
    ]
)
