// swift-tools-version:5.9
import PackageDescription

// Platform-independent game rules. The iOS app (see project.yml) depends on this
// package, and `swift test` runs the rules' unit tests on macOS or Linux.
let package = Package(
    name: "DiamondRushCore",
    platforms: [.iOS(.v16), .macOS(.v13)],
    products: [
        .library(name: "DiamondRushCore", targets: ["DiamondRushCore"])
    ],
    targets: [
        .target(name: "DiamondRushCore", path: "Sources/DiamondRushCore"),
        .testTarget(
            name: "DiamondRushCoreTests",
            dependencies: ["DiamondRushCore"],
            path: "Tests/DiamondRushCoreTests"
        )
    ]
)
