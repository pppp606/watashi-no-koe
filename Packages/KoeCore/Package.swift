// swift-tools-version: 5.9
import PackageDescription

/// UI・通信・推論に依存しない部分（記録、集計、SSML、WAV、展開）。Mac で `swift test` できる
let package = Package(
    name: "KoeCore",
    platforms: [.iOS("18.0"), .macOS("15.0")],
    products: [.library(name: "KoeCore", targets: ["KoeCore"])],
    targets: [
        .target(name: "KoeCore"),
        .testTarget(name: "KoeCoreTests", dependencies: ["KoeCore"]),
    ]
)
