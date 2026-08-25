// swift-tools-version: 5.9
import PackageDescription

let package = Package(
    name: "ArcherryCore",
    platforms: [
        .iOS(.v16),
        .macOS(.v13)
    ],
    products: [
        .library(name: "ArcherryCore", targets: ["ArcherryCore"])
    ],
    targets: [
        .target(name: "ArcherryCore"),
        .testTarget(name: "ArcherryCoreTests", dependencies: ["ArcherryCore"])
    ]
)
