// swift-tools-version: 6.0
import PackageDescription

// Platform-neutral logic. Builds and tests on macOS without Xcode.
let package = Package(
    name: "DeskKit",
    platforms: [.iOS(.v18), .macCatalyst(.v18), .macOS(.v15)],
    products: [
        .library(name: "DeskCore", targets: ["DeskCore"]),
        .library(name: "DeskRemote", targets: ["DeskRemote"]),
    ],
    dependencies: [
        .package(url: "https://github.com/apple/swift-nio.git", from: "2.86.0"),
        .package(url: "https://github.com/apple/swift-nio-ssh.git", .upToNextMinor(from: "0.15.5")),
        .package(url: "https://github.com/apple/swift-crypto.git", "3.12.0"..<"5.0.0"),
    ],
    targets: [
        .target(name: "DeskCore"),
        .target(name: "DeskRemote", dependencies: [
            .product(name: "NIOCore", package: "swift-nio"),
            .product(name: "NIOPosix", package: "swift-nio"),
            .product(name: "NIOSSH", package: "swift-nio-ssh"),
            .product(name: "Crypto", package: "swift-crypto"),
        ], swiftSettings: [.swiftLanguageMode(.v5)]),
        .testTarget(name: "DeskCoreTests", dependencies: ["DeskCore"]),
        .testTarget(name: "DeskRemoteTests", dependencies: ["DeskRemote"], swiftSettings: [.swiftLanguageMode(.v5)]),
    ]
)
