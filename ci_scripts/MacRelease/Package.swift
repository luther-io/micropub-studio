// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "MacRelease",
    platforms: [.macOS(.v15)],
    targets: [
        .executableTarget(name: "MacRelease"),
        .testTarget(name: "MacReleaseTests", dependencies: ["MacRelease"]),
    ]
)
