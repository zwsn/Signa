// swift-tools-version: 5.9
import PackageDescription

let package = Package(
    name: "SignaInstall",
    platforms: [
        .iOS(.v17),
        .macOS(.v14),
    ],
    products: [
        .library(
            name: "SignaInstall",
            targets: ["SignaInstall"]
        ),
    ],
    targets: [
        .target(
            name: "SignaInstall"
        ),
        .testTarget(
            name: "SignaInstallTests",
            dependencies: ["SignaInstall"]
        ),
    ]
)
