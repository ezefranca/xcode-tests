// swift-tools-version: 5.10

import PackageDescription

let package = Package(
    name: "xcode-tests",
    platforms: [
        .macOS(.v13)
    ],
    products: [
        .executable(name: "xcode-tests", targets: ["xcode-tests"]),
        .library(name: "XcodeTestsCore", targets: ["XcodeTestsCore"]),
    ],
    dependencies: [
        .package(url: "https://github.com/apple/swift-argument-parser.git", from: "1.5.0")
    ],
    targets: [
        .target(name: "XcodeTestsCore"),
        .executableTarget(
            name: "xcode-tests",
            dependencies: [
                "XcodeTestsCore",
                .product(name: "ArgumentParser", package: "swift-argument-parser"),
            ]
        ),
        .testTarget(name: "XcodeTestsCoreTests", dependencies: ["XcodeTestsCore"]),
        .testTarget(name: "CommandTests", dependencies: ["xcode-tests"]),
    ]
)
