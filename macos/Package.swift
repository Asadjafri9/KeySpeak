// swift-tools-version: 5.9
import PackageDescription

let package = Package(
    name: "KeySpeak",
    platforms: [
        .macOS(.v14)
    ],
    products: [
        .library(
            name: "KeySpeakCore",
            targets: ["KeySpeakCore"]
        ),
        .executable(
            name: "KeySpeak",
            targets: ["KeySpeak"]
        )
    ],
    targets: [
        .target(
            name: "KeySpeakCore",
            path: "Sources/KeySpeakCore"
        ),
        .executableTarget(
            name: "KeySpeak",
            dependencies: ["KeySpeakCore"],
            path: "Sources/KeySpeak"
        ),
        .testTarget(
            name: "KeySpeakTests",
            dependencies: ["KeySpeakCore"],
            path: "Tests/KeySpeakTests"
        )
    ]
)
