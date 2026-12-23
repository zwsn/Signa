// swift-tools-version: 5.9
import PackageDescription

let package = Package(
    name: "SignaCore",
    platforms: [
        .iOS(.v17),
        .macOS(.v14),
    ],
    products: [
        .library(
            name: "SignaCore",
            targets: ["SignaCore"]
        ),
    ],
    targets: [
        .target(
            name: "SignaCore"
        ),
        .testTarget(
            name: "SignaCoreTests",
            dependencies: ["SignaCore"]
        ),
    ]
)
