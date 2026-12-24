// swift-tools-version: 6.2
import PackageDescription

// Builds the UIKit app for Mac Catalyst with only Command Line Tools (see scripts/catalyst.sh).
// The iPhone build uses project.yml and the same sources.
let package = Package(
    name: "DeskPhoneApp",
    platforms: [.iOS(.v18), .macCatalyst(.v18)],
    dependencies: [
        .package(name: "DeskKit", path: ".."),
        .package(url: "https://github.com/migueldeicaza/SwiftTerm.git", exact: "1.99.6"),
        .package(url: "https://github.com/royalapplications/royalvnc.git", revision: "92d4427c73817d8f849bb289ff190aa4b40c44ea"),
    ],
    targets: [
        .executableTarget(name: "DeskPhone", dependencies: [
            .product(name: "DeskCore", package: "DeskKit"),
            .product(name: "DeskRemote", package: "DeskKit"),
            "SwiftTerm",
            .product(name: "RoyalVNCKit", package: "royalvnc"),
        ], path: "Sources", swiftSettings: [.defaultIsolation(MainActor.self)]),
    ]
)
