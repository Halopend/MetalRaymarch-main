// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "VerifiedEngine",
    platforms: [.macOS(.v15), .iOS(.v18), .visionOS(.v2)],
    products: [.library(name: "VerifiedEngine", targets: ["VerifiedEngine"])],
    targets: [
        .target(name: "VerifiedEngine"),
        .executableTarget(name: "engine-demo", dependencies: ["VerifiedEngine"]),
        .executableTarget(name: "engine-viewer", dependencies: ["VerifiedEngine"], exclude: ["Vision"]),
        .testTarget(name: "VerifiedEngineTests", dependencies: ["VerifiedEngine"]),
    ]
)
