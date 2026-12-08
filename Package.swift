// swift-tools-version: 6.0

import PackageDescription

let package = Package(
    name: "mac-queue",
    platforms: [.macOS(.v13)],
    targets: [
        .target(name: "MacQueueCore"),
        .executableTarget(name: "mac-queue", dependencies: ["MacQueueCore"], swiftSettings: [.swiftLanguageMode(.v5)]),
        .testTarget(name: "MacQueueCoreTests", dependencies: ["MacQueueCore"]),
    ]
)
