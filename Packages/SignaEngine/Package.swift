// swift-tools-version: 5.9
import PackageDescription

let package = Package(
    name: "SignaEngine",
    platforms: [
        .iOS(.v17),
        .macOS(.v14),
    ],
    products: [
        .library(
            name: "SignaEngine",
            targets: ["SignaEngine"]
        ),
    ],
    dependencies: [
        .package(path: "../SignaCore"),
        .package(url: "https://github.com/krzyzanowskim/OpenSSL.git", exact: "3.6.5000"),
    ],
    targets: [
        .target(
            name: "CMinizip",
            publicHeadersPath: "include",
            cSettings: [
                .define("MINIZIP_FOPEN_NO_64"),
            ],
            linkerSettings: [
                .linkedLibrary("z"),
            ]
        ),
        .target(
            name: "CZSign",
            dependencies: [
                "CMinizip",
                .product(name: "OpenSSL", package: "OpenSSL"),
            ],
            exclude: [
                "LICENSE.zsign.MIT",
            ],
            publicHeadersPath: "include",
            cxxSettings: [
                .headerSearchPath("zsign"),
                .headerSearchPath("zsign/common"),
                .define("ZSIGN_VERSION", to: "\"1.0.0\""),
            ],
            linkerSettings: [
                .linkedLibrary("z"),
            ]
        ),
        .target(
            name: "SignaEngine",
            dependencies: [
                "SignaCore",
                "CMinizip",
                "CZSign",
            ]
        ),
        .testTarget(
            name: "SignaEngineTests",
            dependencies: [
                "SignaEngine",
                "SignaCore",
            ]
        ),
    ],
    cxxLanguageStandard: .cxx17
)
